-- Tìm chỗ lệch giữa bảng tổng hợp hàng gửi / hoàn (stock_ship_daily) và đơn hàng thật. CHỈ ĐỌC, không sửa gì.
-- Mặc định: kho giadung, tháng 11/2026 (đổi ở 3 dòng dưới nếu cần).
with p as (select 'giadung'::text as kho, date '2026-11-01' as a, date '2026-12-01' as b),
w as (
  select array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
  from public.warehouses w, p where w.id = p.kho
),
-- Cách cũ: đọc thẳng từng đơn.
cu as (
  select o.local_day as day, o.shop_id, lower(btrim(o.warehouse)) as wh, o.status,
         (o.shipped_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date as sd,
         (o.returned_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date as rd,
         i->>'code' as code,
         sum(coalesce((i->>'quantity')::numeric, 1)) as q,
         sum(case when o.status = 5 then coalesce(nullif((i->>'ret')::numeric, 0), coalesce((i->>'quantity')::numeric, 1))
                  when o.status = 15 then coalesce((i->>'ret')::numeric, 0) else 0 end) as rq,
         string_agg(distinct o.pos_order_id::text, ', ') as don
  from public.orders o
  join w on lower(btrim(o.warehouse)) = any(w.names)
  left join public.markets mk on mk.id = o.market_id
  cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i, p
  where ((o.shipped_at >= p.a::timestamp - interval '1 day' and o.shipped_at < p.b::timestamp + interval '1 day')
      or (o.returned_at >= p.a::timestamp - interval '1 day' and o.returned_at < p.b::timestamp + interval '1 day'))
    and o.status in (2,3,4,5,15,16) and coalesce(btrim(i->>'code'), '') <> ''
  group by 1, 2, 3, 4, 5, 6, 7
),
-- Cách mới: bảng tổng hợp (ngày vừa đổi thì tính thẳng từ đơn).
moi as (
  select r.day, r.shop_id, r.wh, r.status, r.sd, r.rd, r.code, sum(r.q) as q, sum(r.rq) as rq
  from (
    select r.* from public.stock_ship_daily r
    where not exists (select 1 from public.order_daily_dirty d where d.day = r.day and d.shop_id = r.shop_id)
    union all
    select a.* from public.order_daily_dirty d cross join lateral public.stock_ship_agg(d.day, d.day + 1, d.shop_id) a
  ) r, w, p
  where r.wh = any(w.names)
    and ((r.sd >= p.a - 1 and r.sd < p.b + 1) or (r.rd >= p.a - 1 and r.rd < p.b + 1))
  group by 1, 2, 3, 4, 5, 6, 7
)
select coalesce(cu.code, moi.code) as ma, coalesce(cu.day, moi.day) as ngay_don, coalesce(cu.shop_id, moi.shop_id)::text as cua_hang,
       coalesce(cu.status, moi.status) as trang_thai, coalesce(cu.sd, moi.sd) as ngay_gui, coalesce(cu.rd, moi.rd) as ngay_hoan,
       cu.q as sl_cu, moi.q as sl_moi, cu.rq as hoan_cu, moi.rq as hoan_moi, cu.don as ma_don,
       (select count(*) from public.stock_ship_dirty) as con_cho_tong_hop
from cu full join moi
  on moi.day is not distinct from cu.day and moi.shop_id is not distinct from cu.shop_id and moi.wh = cu.wh and moi.status = cu.status
 and moi.sd is not distinct from cu.sd and moi.rd is not distinct from cu.rd and moi.code = cu.code
where (cu.q is distinct from moi.q or cu.rq is distinct from moi.rq)
  -- chỉ những dòng thực sự rơi vào kỳ (ngày gửi hoặc ngày hoàn trong tháng)
  and ((coalesce(cu.sd, moi.sd) >= (select a from p) and coalesce(cu.sd, moi.sd) < (select b from p))
    or (coalesce(cu.rd, moi.rd) >= (select a from p) and coalesce(cu.rd, moi.rd) < (select b from p)))
order by 1, 2
limit 200;
