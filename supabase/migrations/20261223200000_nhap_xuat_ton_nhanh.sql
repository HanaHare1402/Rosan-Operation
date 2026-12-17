-- Báo cáo nhập xuất tồn tải nhanh hơn: phần xuất bán / nhập hoàn đọc bảng tổng hợp sẵn (stock_ship_daily, có từ 20261223190000).
--
-- Vì sao chậm: với mỗi kho, mỗi tháng trong kỳ, stock_flow đọc lại TỪNG ĐƠN đã gửi / hoàn trong tháng đó.
-- Cách làm: đọc bảng tổng hợp sẵn; (ngày, cửa hàng) có đơn vừa đổi vẫn tính thẳng từ đơn (như Tồn kho), nên số luôn đúng ngay.
-- Chừng nào bảng tổng hợp còn ngày chưa làm xong, báo cáo vẫn dùng nguyên cách cũ (stock_flow_old).
-- Tự kiểm tra: so cách mới với cách cũ cho mọi kho, tháng trước: từng mã, từng cột số (nhập, chuyển, điều chỉnh, xuất bán, nhập hoàn);
-- lệch dù 1 số thì huỷ cả file.
-- Không so: dòng toàn số 0 và chữ mã / tên. Cách cũ đọc rộng thêm 1 ngày hai đầu kỳ nên trả thêm dòng toàn 0 cho mã chỉ bán sát kỳ
-- (trang đã bỏ qua các dòng này, mã / tên trên trang lấy theo danh mục kho) — không ảnh hưởng số báo cáo.
-- Kiểm tra kỹ hơn (3 tháng + phần sau kỳ, chỉ đọc): supabase/checks/kiem_tra_nhap_xuat_ton.sql
-- Chạy sau 20261223190000_ton_kho_nhanh.sql. Chạy lại nhiều lần không lỗi.

begin;
set local statement_timeout = '3min';

create index if not exists stock_ship_daily_sd on public.stock_ship_daily (sd);
create index if not exists stock_ship_daily_rd on public.stock_ship_daily (rd);

-- Hàng gửi trong [p_from, p_to) hoặc hoàn trong [p_from, p_to) (ngày theo giờ thị trường; p_to null = tới nay).
create or replace function public.stock_ship_range(p_from date, p_to date)
returns setof public.stock_ship_daily
language sql stable as $$
  select r.* from public.stock_ship_daily r
  where ((r.sd >= p_from and (p_to is null or r.sd < p_to)) or (r.rd >= p_from and (p_to is null or r.rd < p_to)))
    and not exists (select 1 from public.order_daily_dirty d where d.day = r.day and d.shop_id = r.shop_id)
  union all
  select a.* from public.order_daily_dirty d
  cross join lateral public.stock_ship_agg(d.day, d.day + 1, d.shop_id) a
  where (a.sd >= p_from and (p_to is null or a.sd < p_to)) or (a.rd >= p_from and (p_to is null or a.rd < p_to))
$$;
revoke all on function public.stock_ship_range(date, date) from public, anon, authenticated;

-- Cách cũ - giữ nguyên, dùng khi bảng tổng hợp chưa làm xong.
create or replace function public.stock_flow_old(p_wh text, p_from date, p_to date default null) returns jsonb
language sql stable security definer set search_path = public as $$
  with w as (
    select w.id, w.ret_from, array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
    from public.warehouses w where w.id = p_wh
      and (select public.my_role())::text in ('admin', 'lanh_dao', 'quan_ly', 'ke_toan')
  ),
  m as (
    select m.product_key as pk, max(m.code) as code, max(m.name) as name,
           coalesce(sum(m.qty) filter (where m.kind = 'nhap'), 0) as nhap,
           coalesce(sum(m.qty) filter (where m.kind = 'chuyen_den'), 0) as chuyen_den,
           coalesce(-sum(m.qty) filter (where m.kind = 'chuyen_di'), 0) as chuyen_di,
           coalesce(sum(m.qty) filter (where m.kind = 'dieu_chinh' and m.qty > 0), 0) as dc_cong,
           coalesce(-sum(m.qty) filter (where m.kind = 'dieu_chinh' and m.qty < 0), 0) as dc_tru
    from public.stock_moves m join w on w.id = m.wh_id
    where m.day >= p_from and (p_to is null or m.day < p_to) group by 1
  ),
  li as (
    select lower(btrim(p.code)) as pk, p.code as code,
           case when lower(btrim(p.code)) = lower(btrim(i->>'code')) then i->>'name' end as name,
           coalesce((i->>'quantity')::numeric, 1) * p.qty as q,
           p.qty * case when o.status = 5 then coalesce(nullif((i->>'ret')::numeric, 0), coalesce((i->>'quantity')::numeric, 1))
                when o.status = 15 then coalesce((i->>'ret')::numeric, 0) else 0 end as rq,
           (o.shipped_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date as sd,
           (o.returned_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date as rd
    from public.orders o
    join w on lower(btrim(o.warehouse)) = any(w.names)
    left join public.markets mk on mk.id = o.market_id
    cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
    cross join lateral public.stock_parts(i->>'code') p
    where ((o.shipped_at >= p_from::timestamp - interval '1 day' and (p_to is null or o.shipped_at < p_to::timestamp + interval '1 day'))
        or (o.returned_at >= p_from::timestamp - interval '1 day' and (p_to is null or o.returned_at < p_to::timestamp + interval '1 day')))
      and o.status in (2,3,4,5,15,16) and coalesce(btrim(i->>'code'), '') <> ''
  ),
  s as (
    select pk, max(code) as code, max(name) as name,
           coalesce(sum(q) filter (where sd >= p_from and (p_to is null or sd < p_to)), 0) as ban,
           coalesce(sum(rq) filter (where rd >= greatest(p_from, coalesce((select ret_from from w), p_from)) and (p_to is null or rd < p_to)), 0) as hoan
    from li group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object('product_key', coalesce(m.pk, s.pk), 'code', coalesce(m.code, s.code), 'name', coalesce(m.name, s.name),
           'nhap', coalesce(m.nhap, 0), 'chuyen_den', coalesce(m.chuyen_den, 0), 'chuyen_di', coalesce(m.chuyen_di, 0),
           'dc_cong', coalesce(m.dc_cong, 0), 'dc_tru', coalesce(m.dc_tru, 0), 'ban', coalesce(s.ban, 0), 'hoan', coalesce(s.hoan, 0))), '[]'::jsonb)
  from m full join s on s.pk = m.pk
$$;
revoke all on function public.stock_flow_old(text, date, date) from public, anon, authenticated;

create or replace function public.stock_flow_new(p_wh text, p_from date, p_to date default null) returns jsonb
language sql stable security definer set search_path = public set jit = off as $$

  with w as (
    select w.id, w.ret_from, array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
    from public.warehouses w where w.id = p_wh
      and (select public.my_role())::text in ('admin', 'lanh_dao', 'quan_ly', 'ke_toan')
  ),
  m as (
    select m.product_key as pk, max(m.code) as code, max(m.name) as name,
           coalesce(sum(m.qty) filter (where m.kind = 'nhap'), 0) as nhap,
           coalesce(sum(m.qty) filter (where m.kind = 'chuyen_den'), 0) as chuyen_den,
           coalesce(-sum(m.qty) filter (where m.kind = 'chuyen_di'), 0) as chuyen_di,
           coalesce(sum(m.qty) filter (where m.kind = 'dieu_chinh' and m.qty > 0), 0) as dc_cong,
           coalesce(-sum(m.qty) filter (where m.kind = 'dieu_chinh' and m.qty < 0), 0) as dc_tru
    from public.stock_moves m join w on w.id = m.wh_id
    where m.day >= p_from and (p_to is null or m.day < p_to) group by 1
  ),
  -- Hàng gửi / hoàn trong kỳ: đọc bảng tổng hợp sẵn (stock_ship_daily) thay vì đọc lại từng đơn; ngày vừa đổi vẫn tính thẳng từ đơn.
  li as (
    select lower(btrim(p.code)) as pk, p.code as code,
           case when lower(btrim(p.code)) = lower(btrim(f.code)) then f.name end as name,
           f.q * p.qty as q,
           f.rq * p.qty as rq,
           f.sd, f.rd
    from public.stock_ship_range(p_from, p_to) f
    join w on f.wh = any(w.names)
    cross join lateral public.stock_parts(f.code) p
  ),
  s as (
    select pk, max(code) as code, max(name) as name,
           coalesce(sum(q) filter (where sd >= p_from and (p_to is null or sd < p_to)), 0) as ban,
           coalesce(sum(rq) filter (where rd >= greatest(p_from, coalesce((select ret_from from w), p_from)) and (p_to is null or rd < p_to)), 0) as hoan
    from li group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object('product_key', coalesce(m.pk, s.pk), 'code', coalesce(m.code, s.code), 'name', coalesce(m.name, s.name),
           'nhap', coalesce(m.nhap, 0), 'chuyen_den', coalesce(m.chuyen_den, 0), 'chuyen_di', coalesce(m.chuyen_di, 0),
           'dc_cong', coalesce(m.dc_cong, 0), 'dc_tru', coalesce(m.dc_tru, 0), 'ban', coalesce(s.ban, 0), 'hoan', coalesce(s.hoan, 0))), '[]'::jsonb)
  from m full join s on s.pk = m.pk
$$;
revoke all on function public.stock_flow_new(text, date, date) from public, anon, authenticated;

-- Bảng tổng hợp làm xong hết → cách mới; còn ngày chưa làm → cách cũ. Quyền xem giữ nguyên (trong từng hàm).
create or replace function public.stock_flow(p_wh text, p_from date, p_to date default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if exists (select 1 from public.stock_ship_dirty) then return public.stock_flow_old(p_wh, p_from, p_to); end if;
  return public.stock_flow_new(p_wh, p_from, p_to);
end $$;
revoke all on function public.stock_flow(text, date, date) from public, anon;
grant execute on function public.stock_flow(text, date, date) to authenticated;

-- ---------- Tự kiểm tra (nhẹ: tháng trước, mọi kho) ----------
do $$
declare uid uuid; w record; bad bigint; tot bigint := 0;
        a date := (date_trunc('month', current_date) - interval '1 month')::date; b date := date_trunc('month', current_date)::date;
begin
  select p.id into uid from public.profiles p where p.role = 'admin' limit 1;
  if uid is null then raise notice 'Không có tài khoản admin để tự kiểm tra, bỏ qua.'; return; end if;
  perform set_config('request.jwt.claim.sub', uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true);
  perform set_config('t.uid', uid::text, true);
  for w in select id from public.warehouses where active loop
    with o as materialized (select e - 'code' - 'name' as e from jsonb_array_elements(public.stock_flow_old(w.id, a, b)) e where exists (select 1 from jsonb_each(e) k where k.key not in ('product_key', 'code', 'name') and (k.value)::numeric <> 0)),
         n as materialized (select e - 'code' - 'name' as e from jsonb_array_elements(public.stock_flow_new(w.id, a, b)) e where exists (select 1 from jsonb_each(e) k where k.key not in ('product_key', 'code', 'name') and (k.value)::numeric <> 0))
    select (select count(*) from (select e from o except all select e from n) x) + (select count(*) from (select e from n except all select e from o) y),
           (select count(*) from n)
      into bad, tot;
    if bad > 0 then
      raise exception 'Tự kiểm tra nhập xuất tồn: kho % tháng % lệch % dòng so với cách cũ - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.', w.id, to_char(a, 'mm/yyyy'), bad;
    end if;
  end loop;
  raise notice 'Tự kiểm tra nhập xuất tồn: khớp.';
end $$;

commit;
