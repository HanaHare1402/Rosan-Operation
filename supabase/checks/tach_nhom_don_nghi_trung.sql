-- CHỈ ĐỌC. Tách nhóm các đơn nghi trùng (cùng quy tắc với 20261226000000_don_nghi_trung.sql) để biết vì sao nhiều. Không có thông tin khách.
with b as materialized (
  select shop_id, pos_order_id, status, market_id, inserted_at, staff_id, nullif(btrim(tracking), '') as vd, coalesce(local_day, (inserted_at at time zone 'Asia/Ho_Chi_Minh')::date) as d,
         ltrim(regexp_replace(coalesce(bill_phone_number, ''), '\D', '', 'g'), '0') as s, case when coalesce(status, 0) not in (3, 16, 4, 5, 15, 6, 7) then items end as items
  from public.orders where status in (0, 1, 2, 8, 9, 10, 11, 12, 13, 14, 17, 18, 19, 20) or status is null
), n as materialized (
  select *, ltrim(case when s ~ '^63\d{10,11}$' or s ~ '^(66|84)0?\d{9}$' then substr(s, 3) else s end, '0') as pk from b
), o as materialized (
  select n.*, (select string_agg(distinct k, ' | ' order by k) from (
      select lower(btrim(regexp_replace(coalesce(nullif(btrim(i->>'name'), ''), i->>'code', ''), '\s+', ' ', 'g'))) as k
      from jsonb_array_elements(case when jsonb_typeof(n.items) = 'array' then n.items else '[]'::jsonb end) i
      where not coalesce((i->>'bonus')::boolean, false)) z where k <> '') as ik
  from n where coalesce(status, 0) not in (3, 16, 4, 5, 15) and length(pk) between 8 and 11 and pk !~ '^(\d)\1+$'
), p as materialized (   -- mỗi đơn tạo sau, ghép với đơn trước gần nhất
  select distinct on (y.shop_id, y.pos_order_id) y.shop_id, y.pos_order_id, y.pk, y.inserted_at, y.d, coalesce(y.status, 0) as st, coalesce(x.status, 0) as st0,
         extract(epoch from y.inserted_at - x.inserted_at) / 60 as phut, y.d - x.d as ngay, x.shop_id = y.shop_id as cung_shop,
         x.staff_id is not distinct from y.staff_id as cung_ns, x.vd is not null and x.vd = y.vd as cung_vd
  from o y join o x on x.pk = y.pk and x.ik = y.ik and x.market_id is not distinct from y.market_id
   and y.d - x.d between 0 and 2 and (x.inserted_at, x.shop_id, x.pos_order_id) < (y.inserted_at, y.shop_id, y.pos_order_id)
  order by y.shop_id, y.pos_order_id, x.inserted_at desc
), t as (select count(*)::numeric as n from p),
g(stt, nhom, muc, n) as (
  select 0, 'Tổng', 'Đơn nghi trùng', count(*) from p
  union all select 1, 'Đơn sau còn chặn được không', case when st = 2 then 'Đã gửi đi rồi (không chặn được)' else 'Chưa gửi (còn chặn được)' end, count(*) from p group by 3
  union all select 2, 'Đơn trước đang ở', case when st0 = 2 then 'Đã gửi đi' else 'Chưa gửi' end, count(*) from p group by 3
  union all select 3, 'Hai đơn cách nhau', case when phut < 10 then 'a. dưới 10 phút' when phut < 60 then 'b. 10-60 phút' when ngay = 0 then 'c. cùng ngày' when ngay = 1 then 'd. 1 ngày' else 'e. 2 ngày' end, count(*) from p group by 3
  union all select 4, 'Cửa hàng', case when cung_shop then 'Cùng cửa hàng' else 'Khác cửa hàng' end, count(*) from p group by 3
  union all select 5, 'Nhân sự', case when cung_ns then 'Cùng nhân sự' else 'Khác nhân sự' end, count(*) from p group by 3
  union all select 6, 'Mã vận đơn', case when cung_vd then 'Hai đơn CÙNG mã vận đơn (một đơn nằm 2 lần trên POS?)' else 'Khác / chưa có mã vận đơn' end, count(*) from p group by 3
  union all select 7, 'Đơn sau tạo', case when d >= current_date - 3 then 'a. 3 ngày gần đây' when d >= current_date - 14 then 'b. 4-14 ngày trước' when d >= current_date - 30 then 'c. 15-30 ngày trước' else 'd. hơn 30 ngày trước (đơn treo)' end, count(*) from p group by 3
  union all select 8, 'Số đơn nghi trùng của một SĐT', case when c = 1 then 'a. 1 đơn' when c <= 3 then 'b. 2-3 đơn' when c <= 9 then 'c. 4-9 đơn' else 'd. từ 10 đơn (số dùng chung / số ảo?)' end, sum(c)::bigint from (select pk, count(*) as c from p group by 1) z group by 3
)
select nhom, muc, n as so_don, round(100 * n / nullif((select n from t), 0), 1) as phan_tram from g order by stt, muc;
