-- Đối soát COD: hết lỗi quá giờ (timeout). Kết quả giữ nguyên, chỉ đổi cách đọc.
--   * orders_cod_recon: chỉ mục có sẵn các cột cần đối soát, khỏi phải mở từng đơn (đơn hàng chứa nhiều dữ liệu nên đọc rất nặng).
--   * cod_recon_fast: đọc đơn gửi trong kỳ một lần; mã J&T nào đã thấy trong lượt đó thì không tra lại đơn nữa.
--   * cod_recon_sum / cod_recon_rows / cod_recon_page dùng cách đọc mới; tên khách chỉ lấy cho các dòng đang hiện.
-- Cần chạy sau 20261223160000_doi_soat_cod.sql (không cần chạy 20261229030000 trước). Chạy lại nhiều lần không lỗi.
set statement_timeout = '110s';
begin;
create index if not exists orders_cod_recon on public.orders (shipped_at)
  include (tracking, status, cod, shop_id, pos_order_id, market_id, project_id, team_id, staff_id)
  where shipped_at is not null and tracking is not null;

create or replace function public.cod_recon_fast(p_from date, p_to date, p_file text)
returns table (kind text, tracking text, shop_id text, order_id text, ship_day date, status int, customer text,
               order_cod numeric, jt_cod numeric, paid_on date, file text)
language plpgsql stable security definer set search_path = public set jit = off set work_mem = '32MB' set plan_cache_mode = force_custom_plan as $$
#variable_conflict use_column
declare v_scope text; v_proj text[]; v_team text; v_staff text;
begin
  -- Phạm vi được xem: hỏi một lần cho cả lượt.
  select z.scope, z.project_ids, z.team_id, z.staff_id into v_scope, v_proj, v_team, v_staff from public.my_scope() z;
  if p_file is null then
    -- Theo kỳ: đơn gửi trong kỳ + mã J&T trả trong kỳ mà web không có đơn.
    return query
    with o as materialized (
      select upper(btrim(o.tracking)) as tk, o.shop_id, o.pos_order_id, o.status, o.cod,
             (o.shipped_at at time zone coalesce(m.timezone, 'Asia/Ho_Chi_Minh'))::date as d,
             coalesce(case v_scope when 'all' then true when 'project' then o.project_id = any(v_proj)
                                   when 'team' then o.team_id = v_team when 'self' then o.staff_id = v_staff else false end, false) as thay
      from public.orders o left join public.markets m on m.id = o.market_id
      where o.shipped_at is not null and o.tracking is not null
        and o.shipped_at >= (p_from - 1)::timestamp at time zone 'UTC' and o.shipped_at < (p_to + 2)::timestamp at time zone 'UTC'
        and coalesce(o.status, 0) in (2, 3, 4, 5, 15, 16) and btrim(o.tracking) <> ''
    ), con as materialized (
      select r.* from public.cod_receipts r
      where r.paid_on between p_from and p_to and not exists (select 1 from o where o.tk = r.tracking)
    )
    select case when r.tracking is null then 'chua_tra' when o.status in (4, 5, 6) then 'sai_tt'
                when abs(r.cod - coalesce(o.cod, 0)) >= 1 then 'lech' else 'khop' end,
           o.tk, o.shop_id, o.pos_order_id, o.d, o.status, null::text, o.cod, r.cod, r.paid_on, r.file
    from o left join public.cod_receipts r on r.tracking = o.tk
    where o.thay and o.d between p_from and p_to
      and (r.tracking is not null or (o.status in (3, 16) and coalesce(o.cod, 0) > 0))
    union all
    select 'khong_don', c.tracking, null, null, null, null, null, null, c.cod, c.paid_on, c.file
    from con c
    where not exists (select 1 from public.orders x where upper(btrim(x.tracking)) = c.tracking and x.tracking is not null);
  else
    -- Theo file: mỗi mã của file tra đơn một lần (đơn gửi lúc nào cũng được).
    return query
    select case when o.tk is null then 'khong_don' when o.status in (4, 5, 6) then 'sai_tt'
                when abs(r.cod - coalesce(o.cod, 0)) >= 1 then 'lech' else 'khop' end,
           r.tracking, o.shop_id, o.pos_order_id, (o.shipped_at at time zone coalesce(m.timezone, 'Asia/Ho_Chi_Minh'))::date, o.status,
           null::text, o.cod, r.cod, r.paid_on, r.file
    from public.cod_receipts r
    left join lateral (select x.tracking as tk, x.shop_id, x.pos_order_id, x.shipped_at, x.status, x.cod, x.market_id, x.project_id, x.team_id, x.staff_id
                       from public.orders x where upper(btrim(x.tracking)) = r.tracking and x.tracking is not null
                       order by x.inserted_at + interval '0 s' desc limit 1) o on true
    left join public.markets m on m.id = o.market_id
    where coalesce(r.file, '') = p_file
      and (o.tk is null or coalesce(case v_scope when 'all' then true when 'project' then o.project_id = any(v_proj)
                                                 when 'team' then o.team_id = v_team when 'self' then o.staff_id = v_staff else false end, false));
  end if;
end $$;
revoke all on function public.cod_recon_fast(date, date, text) from public, anon, authenticated;

create or replace function public.cod_recon_sum(p_from date, p_to date, p_file text default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not (select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien')) then raise exception 'Không có quyền xem đối soát'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'n', n, 'order_cod', oc, 'jt_cod', jc)), '[]'::jsonb)
          from (select c.kind, count(*) as n, coalesce(sum(c.order_cod), 0) as oc, coalesce(sum(c.jt_cod), 0) as jc
                from public.cod_recon_fast(p_from, p_to, p_file) c group by 1) g);
end $$;

create or replace function public.cod_recon_rows(p_from date, p_to date, p_file text default null, p_kind text default null,
  p_limit int default 50, p_offset int default 0)
returns table (kind text, tracking text, shop_id text, order_id text, ship_day date, status int, customer text,
               order_cod numeric, jt_cod numeric, paid_on date, file text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  if not (select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien')) then raise exception 'Không có quyền xem đối soát'; end if;
  return query
    with c as materialized (
      select c.*, row_number() over (order by array_position(array['lech', 'sai_tt', 'chua_tra', 'khong_don', 'khop'], c.kind), c.ship_day nulls last,
                                     c.paid_on, c.tracking, c.shop_id, c.order_id) as stt
      from public.cod_recon_fast(p_from, p_to, p_file) c where p_kind is null or c.kind = p_kind
      order by stt limit least(greatest(coalesce(p_limit, 50), 1), 5000) offset greatest(coalesce(p_offset, 0), 0)
    )
    select c.kind, c.tracking, c.shop_id, c.order_id, c.ship_day, c.status,
           (select o.bill_full_name from public.orders o where o.shop_id = c.shop_id and o.pos_order_id = c.order_id),
           c.order_cod, c.jt_cod, c.paid_on, c.file
    from c order by c.stt;
end $$;

-- Tổng theo nhóm + trang đầu của bảng chi tiết trong một lần ghép: {sum: [...], rows: [...]}
create or replace function public.cod_recon_page(p_from date, p_to date, p_file text default null, p_kind text default null, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not (select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien')) then raise exception 'Không có quyền xem đối soát'; end if;
  return (
    with c as materialized (select * from public.cod_recon_fast(p_from, p_to, p_file)),
    r as materialized (
      select c.*, row_number() over (order by array_position(array['lech', 'sai_tt', 'chua_tra', 'khong_don', 'khop'], c.kind), c.ship_day nulls last,
                                     c.paid_on, c.tracking, c.shop_id, c.order_id) as stt
      from c where p_kind is null or c.kind = p_kind
      order by stt limit least(greatest(coalesce(p_limit, 50), 1), 5000)
    )
    select jsonb_build_object(
      'sum', (select coalesce(jsonb_agg(jsonb_build_object('kind', g.kind, 'n', g.n, 'order_cod', g.oc, 'jt_cod', g.jc)), '[]'::jsonb)
              from (select c.kind, count(*) as n, coalesce(sum(c.order_cod), 0) as oc, coalesce(sum(c.jt_cod), 0) as jc from c group by 1) g),
      'rows', (select coalesce(jsonb_agg(to_jsonb(r) - 'stt' || jsonb_build_object('customer',
                 (select o.bill_full_name from public.orders o where o.shop_id = r.shop_id and o.pos_order_id = r.order_id)) order by r.stt), '[]'::jsonb) from r)));
end $$;
revoke all on function public.cod_recon_page(date, date, text, text, int) from public, anon;
grant execute on function public.cod_recon_page(date, date, text, text, int) to authenticated;
commit;
analyze public.cod_receipts;
notify pgrst, 'reload schema';

-- KẾT QUẢ: thời gian đối soát tháng này (giây) và số dòng từng nhóm.
do $$ declare t timestamptz := clock_timestamp(); n int; uid uuid; begin
  select p.id into uid from public.profiles p where p.role = 'admin' limit 1;
  perform set_config('request.jwt.claim.sub', uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true);
  select count(*) into n from public.cod_recon_fast(date_trunc('month', current_date)::date, current_date, null);
  perform set_config('ds.kq', round(extract(epoch from clock_timestamp() - t)::numeric, 2) || ' giây, ' || n || ' dòng', false);
end $$;
select current_setting('ds.kq') as doi_soat_thang_nay, (select count(*) from public.cod_receipts) as so_ma_jt,
       (select reltuples::bigint from pg_class where oid = 'public.orders'::regclass) as so_don_tren_web,
       pg_size_pretty(pg_relation_size('public.orders_cod_recon')) as dung_luong_chi_muc,
       coalesce((select set_config from (select array_to_string(proconfig, ', ') as set_config from pg_proc where oid = 'public.cod_recon_fast(date,date,text)'::regprocedure) x), '') as cau_hinh;
