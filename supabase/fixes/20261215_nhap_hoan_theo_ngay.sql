-- ĐỐI CHIẾU "NHẬP HOÀN" VỚI POS THEO TỪNG NGÀY (chỉ đọc, không sửa dữ liệu).
-- Mỗi dòng: một ngày bấm hoàn (trong tháng cần kiểm) hoặc một tháng (trước đó),
-- số đơn "Đã hoàn" + số lượng web thấy, và web có cộng vào Nhập hoàn hay không (kèm lý do).
-- Đổi 3 giá trị ở khối "tham_so" nếu muốn kiểm mã / kho / tháng khác.

with tham_so as (
  select '3d animal puzzle'::text as ma_hang,      -- tên mã hàng (không phân biệt hoa thường, khớp phần đầu)
         'gia dụng'::text         as kho,          -- một phần tên kho trên POS
         date '2026-12-01'        as thang         -- tháng cần kiểm (ngày 1 của tháng)
),
w as (
  select w.id, w.ret_from,
         (select max(c.as_of) from public.stock_counts c where c.wh_id = w.id) as kiem_kho,
         array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
  from public.warehouses w, tham_so t
  where exists (select 1 from unnest(w.pos_names) x where lower(x) like '%' || lower(t.kho) || '%')
),
d as (
  select o.pos_order_id, o.status,
         (o.returned_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date as ngay_hoan,
         (select w.id from w where lower(btrim(o.warehouse)) = any(w.names) limit 1) as wh_id,
         (select w.ret_from from w where lower(btrim(o.warehouse)) = any(w.names) limit 1) as ret_from,
         (select w.kiem_kho from w where lower(btrim(o.warehouse)) = any(w.names) limit 1) as kiem_kho,
         p.qty * case when o.status = 5 then coalesce(nullif((i->>'ret')::numeric, 0), coalesce((i->>'quantity')::numeric, 1))
                      when o.status = 15 then coalesce((i->>'ret')::numeric, 0)
                      else coalesce((i->>'quantity')::numeric, 1) end as sl
  from public.orders o
  cross join tham_so t
  left join public.markets mk on mk.id = o.market_id
  cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
  cross join lateral public.stock_parts(i->>'code') p
  where o.status in (5, 15)
    and lower(p.code) like lower(t.ma_hang) || '%'
    and lower(coalesce(o.warehouse, '')) like '%' || lower(t.kho) || '%'
),
n as (
  select d.*,
    case when d.ngay_hoan >= t.thang then to_char(d.ngay_hoan, 'DD/MM/YYYY')
         else 'Tháng ' || to_char(d.ngay_hoan, 'MM/YYYY') end as moc,
    case when d.ngay_hoan >= t.thang then d.ngay_hoan else date_trunc('month', d.ngay_hoan)::date end as sx,
    case when d.wh_id is null then 'Không – tên kho trên đơn chưa khai trong Kho hàng'
         when d.ngay_hoan < t.thang then 'Không – bấm hoàn trước tháng đang xem'
         when d.ngay_hoan >= (t.thang + interval '1 month')::date then 'Không – bấm hoàn sau tháng đang xem'
         when d.kiem_kho is null then 'Không – kho chưa kiểm kho'
         when d.ngay_hoan < greatest(d.kiem_kho, coalesce(d.ret_from, d.kiem_kho)) then 'Không – trước ngày kiểm kho (hàng đã nằm trong số đếm)'
         else 'Có' end as web_cong
  from d, tham_so t
)
select "Ngày bấm hoàn", "Số đơn", "Số lượng hoàn", "Web cộng vào Nhập hoàn?" from (
  select 0 as k, sx, moc as "Ngày bấm hoàn", count(distinct pos_order_id) as "Số đơn",
         sum(sl) as "Số lượng hoàn", web_cong as "Web cộng vào Nhập hoàn?"
  from n group by sx, moc, web_cong
  union all
  select 1, null, 'TỔNG CỘNG', count(distinct pos_order_id), sum(sl),
         'Web cộng: ' || coalesce(sum(sl) filter (where web_cong = 'Có'), 0)
         || ' · Mốc kiểm kho: ' || coalesce((select to_char(max(kiem_kho), 'DD/MM/YYYY') from w), 'chưa có')
         || ' · Mốc hàng hoàn: ' || coalesce((select to_char(max(ret_from), 'DD/MM/YYYY') from w), 'chưa có')
  from n
) x order by k, sx;
