-- Tránh cộng trùng hàng hoàn sau khi kiểm kho.
-- Vì sao: web cộng "hoàn về" theo ngày kho bấm "đã hoàn" trên POS. Hàng hoàn đã nằm trong kho lúc đếm (đã đếm vào số
-- kiểm kho) nhưng mấy hôm sau mới bấm trên POS thì bị cộng thêm lần nữa → tồn dư, marketing bán quá số hàng.
--   * warehouses.ret_from: chỉ cộng hàng hoàn bấm trên POS từ ngày này (nếu muộn hơn mốc kiểm kho của kho).
--     Người kiểm kho khai: "hàng hoàn bấm tới hết ngày D đã nằm trong số đếm" → ret_from = D + 1.
--   * stock_set_ret_from(kho, ngày): kho / kế toán / quản lý / admin đặt hoặc bỏ (null).
--   * stock_report(), stock_since(): dùng mốc này khi cộng hàng hoàn. Gửi đi, phiếu kho không đổi.
-- Chạy sau 20261209020000_stock_since.sql. Chạy lại nhiều lần không lỗi.

alter table public.warehouses add column if not exists ret_from date;

create or replace function public.stock_set_ret_from(p_wh text, p_from date) returns void
language plpgsql security definer set search_path = public as $$
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'quan_ly', 'ke_toan', 'kho') then
    raise exception 'Chỉ admin, quản lý, kế toán hoặc kho được đặt mốc hàng hoàn';
  end if;
  update public.warehouses set ret_from = p_from where id = p_wh;
end $$;
revoke all on function public.stock_set_ret_from(text, date) from public, anon;
grant execute on function public.stock_set_ret_from(text, date) to authenticated;

create or replace function public.stock_report()
returns table (wh_id text, product_key text, code text, name text, as_of date, base numeric, nhap numeric, chuyen numeric,
               dieu_chinh numeric, ban numeric, hoan numeric, on_hand numeric, sold_30d numeric, last_sale date, unit_cost numeric,
               cho_gui numeric)
language sql stable security definer set search_path = public as $$
  with w as (
    select w.id, w.ret_from, (select max(c.as_of) from public.stock_counts c where c.wh_id = w.id) as as_of,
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
    select w.id as wid, w.as_of, greatest(w.as_of, coalesce(w.ret_from, w.as_of)) as rfrom, lower(btrim(p.code)) as pk, p.code as code,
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
           sum(rq) filter (where rd >= rfrom) as hoan,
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

create or replace function public.stock_since(p_wh text, p_from date) returns jsonb
language sql stable security definer set search_path = public as $$
  with w as (
    select w.id, w.ret_from, array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
    from public.warehouses w where w.id = p_wh
      and (select public.my_role())::text in ('admin','lanh_dao','quan_ly','ke_toan','kho','truong_team','marketing','truong_rd')
  ),
  m as (
    select m.product_key as pk, sum(m.qty) as moves
    from public.stock_moves m join w on w.id = m.wh_id where m.day >= p_from group by 1
  ),
  li as (
    select lower(btrim(p.code)) as pk,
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
    where (o.shipped_at >= p_from::timestamp - interval '1 day' or o.returned_at >= p_from::timestamp - interval '1 day')
      and o.status in (2,3,4,5,15,16) and coalesce(btrim(i->>'code'), '') <> ''
  ),
  s as (
    select pk, coalesce(sum(q) filter (where sd >= p_from), 0) as ban, coalesce(sum(rq) filter (where rd >= greatest(p_from, coalesce((select ret_from from w), p_from))), 0) as hoan
    from li group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object('product_key', coalesce(m.pk, s.pk), 'moves', coalesce(m.moves, 0),
                                               'ban', coalesce(s.ban, 0), 'hoan', coalesce(s.hoan, 0))), '[]'::jsonb)
  from m full join s on s.pk = m.pk
$$;
revoke all on function public.stock_since(text, date) from public, anon;
grant execute on function public.stock_since(text, date) to authenticated;
