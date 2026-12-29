-- Đối soát COD: đọc từ BẢNG GỌN thay vì bảng đơn hàng.
--   Đo trên web thật: mỗi lần đối soát máy chủ phải mở lại khoảng 73.000 đơn trong bảng đơn hàng (rất nặng), mất 4,5–9,5 giây.
--   * cod_orders: mỗi đơn có mã vận đơn một dòng, chỉ gồm các cột cần đối soát. Đơn đổi thì dòng tương ứng tự đổi theo ngay.
--   * cod_recon_fast đọc bảng này. Cách chia nhóm và kết quả giữ nguyên.
--   * Bỏ chỉ mục orders_cod_recon (không còn cần, bớt việc ghi cho máy chủ).
-- Cần chạy sau 20261229040000_doi_soat_cod_nhanh_2.sql. Chạy lại nhiều lần không lỗi.
set statement_timeout = '110s';

begin;
do $$ begin
  if to_regprocedure('public.cod_recon_page(date,date,text,text,int)') is null or to_regprocedure('public.cod_recon_fast(date,date,text)') is null then
    raise exception 'Chạy file 20261229040000_doi_soat_cod_nhanh_2.sql trước.'; end if;
end $$;
create table if not exists public.cod_orders (
  shop_id text not null,
  pos_order_id text not null,
  tk text not null,              -- mã vận đơn, viết hoa, bỏ khoảng trắng
  shipped_at timestamptz,
  inserted_at timestamptz,
  status int,
  cod numeric,
  market_id text, project_id text, team_id text, staff_id text,
  primary key (shop_id, pos_order_id)
) with (fillfactor = 85);
alter table public.cod_orders enable row level security;   -- không cấp quyền đọc trực tiếp: chỉ các hàm đối soát đọc
revoke all on public.cod_orders from public, anon, authenticated;

create or replace function public.cod_orders_sync() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' or (tg_op = 'UPDATE' and (old.shop_id, old.pos_order_id) is distinct from (new.shop_id, new.pos_order_id)) then
    delete from public.cod_orders where shop_id = old.shop_id and pos_order_id = old.pos_order_id;
    if tg_op = 'DELETE' then return null; end if;
  end if;
  if coalesce(btrim(new.tracking), '') = '' then
    if tg_op = 'UPDATE' then delete from public.cod_orders where shop_id = new.shop_id and pos_order_id = new.pos_order_id; end if;
    return null;
  end if;
  insert into public.cod_orders (shop_id, pos_order_id, tk, shipped_at, inserted_at, status, cod, market_id, project_id, team_id, staff_id)
  values (new.shop_id, new.pos_order_id, upper(btrim(new.tracking)), new.shipped_at, new.inserted_at, new.status, new.cod, new.market_id, new.project_id, new.team_id, new.staff_id)
  on conflict (shop_id, pos_order_id) do update
    set tk = excluded.tk, shipped_at = excluded.shipped_at, inserted_at = excluded.inserted_at, status = excluded.status, cod = excluded.cod,
        market_id = excluded.market_id, project_id = excluded.project_id, team_id = excluded.team_id, staff_id = excluded.staff_id;
  return null;
end $$;
revoke all on function public.cod_orders_sync() from public, anon, authenticated;
drop trigger if exists orders_cod_ins on public.orders;
create trigger orders_cod_ins after insert on public.orders for each row when (new.tracking is not null) execute function public.cod_orders_sync();
drop trigger if exists orders_cod_upd on public.orders;
create trigger orders_cod_upd after update on public.orders for each row
  when ((new.shop_id, new.pos_order_id, new.tracking, new.shipped_at, new.inserted_at, new.status, new.cod, new.market_id, new.project_id, new.team_id, new.staff_id)
        is distinct from (old.shop_id, old.pos_order_id, old.tracking, old.shipped_at, old.inserted_at, old.status, old.cod, old.market_id, old.project_id, old.team_id, old.staff_id))
  execute function public.cod_orders_sync();
drop trigger if exists orders_cod_del on public.orders;
create trigger orders_cod_del after delete on public.orders for each row execute function public.cod_orders_sync();
commit;

-- Nạp các đơn đã có (một lần). Đơn vừa đổi trong lúc nạp thì giữ dòng mới do phần trên ghi.
do $$ begin
  if coalesce(obj_description('public.cod_orders'::regclass), '') <> 'đã nạp đủ' then
    insert into public.cod_orders (shop_id, pos_order_id, tk, shipped_at, inserted_at, status, cod, market_id, project_id, team_id, staff_id)
    select shop_id, pos_order_id, upper(btrim(tracking)), shipped_at, inserted_at, status, cod, market_id, project_id, team_id, staff_id
    from public.orders where coalesce(btrim(tracking), '') <> ''
    on conflict (shop_id, pos_order_id) do nothing;
    comment on table public.cod_orders is 'đã nạp đủ';
  end if;
end $$;
create index if not exists cod_orders_shipped on public.cod_orders (shipped_at);
create index if not exists cod_orders_tk on public.cod_orders (tk);
analyze public.cod_orders;

begin;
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
      select o.tk, o.shop_id, o.pos_order_id, o.status, o.cod,
             (o.shipped_at at time zone coalesce(m.timezone, 'Asia/Ho_Chi_Minh'))::date as d,
             coalesce(case v_scope when 'all' then true when 'project' then o.project_id = any(v_proj)
                                   when 'team' then o.team_id = v_team when 'self' then o.staff_id = v_staff else false end, false) as thay
      from public.cod_orders o left join public.markets m on m.id = o.market_id
      where o.shipped_at >= (p_from - 1)::timestamp at time zone 'UTC' and o.shipped_at < (p_to + 2)::timestamp at time zone 'UTC'
        and coalesce(o.status, 0) in (2, 3, 4, 5, 15, 16)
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
    where not exists (select 1 from public.cod_orders x where x.tk = c.tracking);
  else
    -- Theo file: mỗi mã của file tra đơn một lần (đơn gửi lúc nào cũng được).
    return query
    select case when o.tk is null then 'khong_don' when o.status in (4, 5, 6) then 'sai_tt'
                when abs(r.cod - coalesce(o.cod, 0)) >= 1 then 'lech' else 'khop' end,
           r.tracking, o.shop_id, o.pos_order_id, (o.shipped_at at time zone coalesce(m.timezone, 'Asia/Ho_Chi_Minh'))::date, o.status,
           null::text, o.cod, r.cod, r.paid_on, r.file
    from public.cod_receipts r
    left join lateral (select x.tk, x.shop_id, x.pos_order_id, x.shipped_at, x.status, x.cod, x.market_id, x.project_id, x.team_id, x.staff_id
                       from public.cod_orders x where x.tk = r.tracking
                       order by x.inserted_at desc limit 1) o on true
    left join public.markets m on m.id = o.market_id
    where coalesce(r.file, '') = p_file
      and (o.tk is null or coalesce(case v_scope when 'all' then true when 'project' then o.project_id = any(v_proj)
                                                 when 'team' then o.team_id = v_team when 'self' then o.staff_id = v_staff else false end, false));
  end if;
end $$;
revoke all on function public.cod_recon_fast(date, date, text) from public, anon, authenticated;

drop index if exists public.orders_cod_recon;
commit;
notify pgrst, 'reload schema';

-- KẾT QUẢ: thời gian đối soát tháng này (giây) và số dòng từng nhóm.
do $$ declare t timestamptz := clock_timestamp(); n int; uid uuid; begin
  select p.id into uid from public.profiles p where p.role = 'admin' limit 1;
  perform set_config('request.jwt.claim.sub', uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true);
  select count(*) into n from public.cod_recon_fast(date_trunc('month', current_date)::date, current_date, null);
  perform set_config('ds.kq', round(extract(epoch from clock_timestamp() - t)::numeric, 2) || ' giây, ' || n || ' dòng', false);
end $$;
select current_setting('ds.kq') as doi_soat_thang_nay, (select count(*) from public.cod_orders) as so_don_trong_bang_gon,
       pg_size_pretty(pg_total_relation_size('public.cod_orders')) as dung_luong;
