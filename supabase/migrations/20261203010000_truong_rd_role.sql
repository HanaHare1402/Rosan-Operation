-- Vai trò "Trưởng team R&D" (truong_rd): nghiên cứu sản phẩm, chọn ngách hàng.
--   Xem: Sản phẩm (cả giá vốn, LNG, % LNG, % Net), KPI R&D, Tồn kho, Cảnh báo. Sửa: Quản trị → Nhóm sản phẩm
--   (nhóm khó / dễ đẩy, người R&D phụ trách, tên tiếng Việt). Không xem Kết quả kinh doanh, đơn hàng, chi phí chung.
--   Ở đây: thêm giá trị vai trò, cho đọc số chi phí (giá vốn), đọc tồn kho, sửa nhóm sản phẩm / tên tiếng Việt.
-- Lệnh "commit" ngay sau khi thêm vai trò là bắt buộc: Postgres chỉ cho dùng giá trị mới sau khi đã chốt.
-- Chạy lại nhiều lần không lỗi (dòng cảnh báo "there is no transaction in progress" là bình thường).

alter type public.app_role add value if not exists 'truong_rd';
commit;

begin;

-- Xem giá vốn / chi phí sản phẩm (màn Sản phẩm, KPI).
create or replace function public.sees_cost() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role::text from public.profiles where id = auth.uid()) in ('admin','quan_ly','ke_toan','lanh_dao','truong_rd'), false)
$$;
revoke all on function public.sees_cost() from public, anon;
grant execute on function public.sees_cost() to authenticated;

-- Tồn kho: chỉ đọc.
do $$ declare t text; begin
  foreach t in array array['stock_counts', 'stock_moves'] loop
    execute format('drop policy if exists %I on public.%I', t || '_read', t);
    execute format('create policy %I on public.%I for select to authenticated using ((select public.has_role(''admin'',''lanh_dao'',''quan_ly'',''ke_toan'',''kho'',''truong_team'',''marketing'',''truong_rd'')))', t || '_read', t);
  end loop;
end $$;
drop policy if exists stock_kits_read on public.stock_kits;
create policy stock_kits_read on public.stock_kits for select to authenticated
  using ((select public.has_role('admin','lanh_dao','quan_ly','ke_toan','kho','truong_team','marketing','truong_rd')));

create or replace function public.stock_report()
returns table (wh_id text, product_key text, code text, name text, as_of date, base numeric, nhap numeric, chuyen numeric,
               dieu_chinh numeric, ban numeric, hoan numeric, on_hand numeric, sold_30d numeric, last_sale date, unit_cost numeric,
               cho_gui numeric)
language sql stable security definer set search_path = public as $$
  with w as (
    select w.id, (select max(c.as_of) from public.stock_counts c where c.wh_id = w.id) as as_of,
           array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
    from public.warehouses w where w.active
  ),
  since as (select least(coalesce(min(as_of), current_date), current_date - 31) - 1 as d from w),
  c as (
    select c.wh_id, c.product_key, max(c.code) as code, max(c.name) as name, sum(c.qty) as qty
    from public.stock_counts c join w on w.id = c.wh_id and c.as_of = w.as_of group by 1, 2
  ),
  m as (
    select m.wh_id, m.product_key, max(m.code) as code, max(m.name) as name,
           sum(m.qty) filter (where m.kind = 'nhap') as nhap,
           sum(m.qty) filter (where m.kind in ('chuyen_di', 'chuyen_den')) as chuyen,
           sum(m.qty) filter (where m.kind = 'dieu_chinh') as dc
    from public.stock_moves m join w on w.id = m.wh_id and m.day >= w.as_of group by 1, 2
  ),
  li as (
    select w.id as wid, w.as_of, lower(btrim(p.code)) as pk, p.code as code,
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
    where o.shipped_at >= (select d from since) and o.status in (2,3,4,5,15,16) and coalesce(btrim(i->>'code'), '') <> ''
  ),
  s as (
    select wid as wh_id, pk as product_key, max(code) as code, max(name) as name,
           sum(q) filter (where sd >= as_of) as ban,
           sum(rq) filter (where rd >= as_of) as hoan,
           sum(q) filter (where sd >= current_date - 30) as sold_30d,
           max(sd) as last_sale
    from li group by 1, 2
  ),
  -- Chờ gửi: hàng của đơn đã lên nhưng chưa rời kho (mới, đã xác nhận, đóng gói, chờ lấy…), không tính đơn huỷ / xoá.
  pe as (
    select w.id as wh_id, lower(btrim(p.code)) as product_key, max(p.code) as code,
           max(case when lower(btrim(p.code)) = lower(btrim(i->>'code')) then i->>'name' end) as name,
           sum(coalesce((i->>'quantity')::numeric, 1) * p.qty) as q
    from public.orders o
    join w on lower(btrim(o.warehouse)) = any(w.names)
    cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
    cross join lateral public.stock_parts(i->>'code') p
    where o.inserted_at >= now() - interval '60 days' and coalesce(o.status, 0) not in (2,3,4,5,15,16,6,7)
      and coalesce(btrim(i->>'code'), '') <> ''
    group by 1, 2
  ),
  k as (select wh_id, product_key from c union select wh_id, product_key from m union select wh_id, product_key from s
        union select wh_id, product_key from pe)
  select k.wh_id, k.product_key, coalesce(c.code, m.code, s.code, pe.code), coalesce(c.name, m.name, s.name, pe.name), w.as_of,
         coalesce(c.qty, 0), coalesce(m.nhap, 0), coalesce(m.chuyen, 0), coalesce(m.dc, 0), coalesce(s.ban, 0), coalesce(s.hoan, 0),
         case when w.as_of is not null then coalesce(c.qty, 0) + coalesce(m.nhap, 0) + coalesce(m.chuyen, 0) + coalesce(m.dc, 0) - coalesce(s.ban, 0) + coalesce(s.hoan, 0) end,
         coalesce(s.sold_30d, 0), s.last_sale,
         case when (select public.sees_cost()) then public.cost_at(coalesce(c.code, m.code, s.code, pe.code), coalesce(c.name, m.name, s.name, pe.name), current_date) end,
         coalesce(pe.q, 0)
  from k join w on w.id = k.wh_id
  left join c on c.wh_id = k.wh_id and c.product_key = k.product_key
  left join m on m.wh_id = k.wh_id and m.product_key = k.product_key
  left join s on s.wh_id = k.wh_id and s.product_key = k.product_key
  left join pe on pe.wh_id = k.wh_id and pe.product_key = k.product_key
  where (select public.has_role('admin','lanh_dao','quan_ly','ke_toan','kho','truong_team','marketing','truong_rd'))
$$;

create or replace function public.stock_pos_warehouses()
returns table (pos_name text, orders bigint, wh_id text)
language sql stable security definer set search_path = public as $$
  select o.warehouse, count(*),
         (select w.id from public.warehouses w where lower(btrim(o.warehouse)) = any(array(select lower(btrim(x)) from unnest(w.pos_names) x)) order by w.sort limit 1)
  from public.orders o
  where o.inserted_at >= now() - interval '60 days' and coalesce(o.warehouse, '') <> ''
    and (select public.has_role('admin','lanh_dao','quan_ly','ke_toan','kho','truong_team','marketing','truong_rd'))
  group by o.warehouse order by 2 desc
$$;

create or replace function public.stock_known_products()
returns table (code text, name text)
language sql stable security definer set search_path = public as $$
  select distinct on (lower(btrim(p.code))) btrim(p.code), case when lower(btrim(p.code)) = lower(btrim(i->>'code')) then i->>'name' else btrim(p.code) end
  from public.orders o cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
  cross join lateral public.stock_parts(i->>'code') p
  where o.inserted_at >= now() - interval '45 days' and coalesce(btrim(i->>'code'), '') <> ''
    and (select public.has_role('admin','lanh_dao','quan_ly','ke_toan','kho','truong_team','marketing','truong_rd'))
  order by lower(btrim(p.code)), (lower(btrim(p.code)) = lower(btrim(i->>'code'))) desc, o.inserted_at desc
$$;

create or replace function public.stock_kit_list_all() returns jsonb
language sql stable security definer set search_path = public as $$
  with c as (
    select btrim(i->>'code') as code, count(distinct o.pos_order_id) as orders
    from public.orders o cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
    where o.inserted_at >= now() - interval '45 days' and coalesce(btrim(i->>'code'), '') <> ''
      and (select public.has_role('admin','lanh_dao','quan_ly','ke_toan','kho','truong_team','marketing','truong_rd'))
    group by 1
  ),
  allc as (
    select code, orders from c
    union all
    select k.kit_code, 0 from public.stock_kits k where not exists (select 1 from c where lower(c.code) = k.kit_key)
      and (select public.has_role('admin','lanh_dao','quan_ly','ke_toan','kho','truong_team','marketing','truong_rd'))
  ),
  x as (
    select a.code, a.orders, exists (select 1 from public.stock_kits k where k.kit_key = lower(a.code)) as manual,
           (select jsonb_agg(jsonb_build_object('code', p.code, 'qty', p.qty)) from public.stock_parts(a.code) p) as parts,
           (select count(*) from public.stock_parts(a.code) p) as n,
           (select sum(p.qty) from public.stock_parts(a.code) p) as q,
           (select bool_and(lower(p.code) = lower(a.code)) from public.stock_parts(a.code) p) as self
    from allc a
  )
  select coalesce(jsonb_agg(jsonb_build_object('code', code, 'orders', orders, 'manual', manual, 'parts', parts) order by orders desc, code), '[]'::jsonb)
  from x where manual or not (n = 1 and q = 1 and self)
$$;

-- Nhóm sản phẩm (nhóm, R&D phụ trách) và tên tiếng Việt: trưởng R&D sửa được.
drop policy if exists product_groups_write on public.product_groups;
create policy product_groups_write on public.product_groups for all to authenticated
  using ((select public.has_role('admin','quan_ly','ke_toan','truong_rd'))) with check ((select public.has_role('admin','quan_ly','ke_toan','truong_rd')));
do $$ begin
  if to_regclass('public.product_names') is not null then
    drop policy if exists product_names_write on public.product_names;
    create policy product_names_write on public.product_names for all to authenticated
      using ((select public.has_role('admin','quan_ly','ke_toan','truong_rd'))) with check ((select public.has_role('admin','quan_ly','ke_toan','truong_rd')));
  end if;
end $$;

commit;
