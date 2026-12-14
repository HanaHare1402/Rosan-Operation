-- KIỂM TRA SỐ "NHẬP HOÀN" CỦA MỘT MÃ HÀNG (chỉ đọc, không sửa dữ liệu).
-- Đối chiếu với danh sách "Đã hoàn" trên POS: tách xem số hoàn trên web đang bị thiếu ở bước nào.
-- Đổi 3 giá trị ở khối "tham_so" nếu muốn kiểm mã / kho / tháng khác.

with tham_so as (
  select '3d animal puzzle'::text as ma_hang,      -- tên mã hàng (không phân biệt hoa thường, khớp phần đầu)
         'gia dụng'::text         as kho,          -- một phần tên kho trên POS
         date '2026-12-01'        as thang         -- tháng cần kiểm (ngày 1 của tháng)
),
w as (
  select w.id, w.name, w.ret_from,
         array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
  from public.warehouses w, tham_so t
  where exists (select 1 from unnest(w.pos_names) x where lower(x) like '%' || lower(t.kho) || '%')
),
d as (
  select o.pos_order_id, o.status, o.warehouse,
         (o.returned_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date as ngay_hoan,
         (select w.id from w where lower(btrim(o.warehouse)) = any(w.names) limit 1) as wh_id,
         (select w.ret_from from w where lower(btrim(o.warehouse)) = any(w.names) limit 1) as ret_from,
         p.qty * case when o.status = 5 then coalesce(nullif((i->>'ret')::numeric, 0), coalesce((i->>'quantity')::numeric, 1))
                      when o.status = 15 then coalesce((i->>'ret')::numeric, 0)
                      else coalesce((i->>'quantity')::numeric, 1) end as sl
  from public.orders o
  cross join tham_so t
  left join public.markets mk on mk.id = o.market_id
  cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
  cross join lateral public.stock_parts(i->>'code') p
  where o.status in (4, 5, 15)
    and lower(p.code) like lower(t.ma_hang) || '%'
    and lower(coalesce(o.warehouse, '')) like '%' || lower(t.kho) || '%'
),
nhom as (
  select d.*, case
    when d.status = 4 then '5. Đang hoàn (chưa về kho) – web chưa cộng'
    when d.wh_id is null then '6. Tên kho trên đơn chưa khai trong Kho hàng – web không cộng'
    when d.ngay_hoan < (select thang from tham_so) then '3. Bấm hoàn trước tháng này – tính vào tháng trước'
    when d.ngay_hoan >= ((select thang from tham_so) + interval '1 month')::date then '4. Bấm hoàn sau tháng này'
    when d.ret_from is not null and d.ngay_hoan < d.ret_from then '2. Trong tháng nhưng trước mốc kiểm kho – web không cộng (đã nằm trong số đếm)'
    else '1. Web đang cộng vào Nhập hoàn tháng này' end as nhom
  from d
)
select nhom as "Nhóm",
       count(distinct pos_order_id) as "Số đơn",
       sum(sl) as "Số lượng",
       to_char(min(ngay_hoan), 'DD/MM/YYYY') || ' – ' || to_char(max(ngay_hoan), 'DD/MM/YYYY') as "Ngày bấm hoàn",
       (select to_char(max(ret_from), 'DD/MM/YYYY') from w) as "Mốc hàng hoàn của kho"
from nhom group by nhom
union all
select 'Tổng (để so với POS)', count(distinct pos_order_id), sum(sl), null, null from nhom where status in (5, 15)
order by 1;
