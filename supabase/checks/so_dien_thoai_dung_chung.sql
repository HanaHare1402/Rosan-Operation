-- CHỈ ĐỌC. Các số điện thoại có từ 10 đơn nghi trùng trở lên (số dùng chung / số điền tạm). Số được che bớt, không có tên khách.
-- Dòng đầu: số đơn nghi trùng CÒN LẠI cần kiểm tra theo quy tắc mới (chưa gửi, trong 30 ngày, bỏ số dùng chung).
with b as materialized (
  select shop_id, pos_order_id, status, market_id, inserted_at, staff_id, bill_full_name, channel_id, source_name, coalesce(local_day, (inserted_at at time zone 'Asia/Ho_Chi_Minh')::date) as d,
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
), p as materialized (
  select distinct on (y.shop_id, y.pos_order_id) y.*, coalesce(y.status, 0) as st
  from o y join o x on x.pk = y.pk and x.ik = y.ik and x.market_id is not distinct from y.market_id
   and y.d - x.d between 0 and 2 and (x.inserted_at, x.shop_id, x.pos_order_id) < (y.inserted_at, y.shop_id, y.pos_order_id)
  order by y.shop_id, y.pos_order_id
), sh as (select pk, market_id from p group by 1, 2 having count(*) >= 10)
select '► CÒN LẠI cần kiểm tra' as so_dien_thoai, count(*) as so_don, null::bigint as so_ten_khach_khac_nhau, null as cua_hang, null as kenh, null as nguon, null::bigint as chua_gui, null::date as don_moi_nhat
from p where st <> 2 and d >= current_date - 30 and not exists (select 1 from sh where sh.pk = p.pk and sh.market_id is not distinct from p.market_id)
union all
(select left(p.pk, 3) || '•••' || right(p.pk, 3), count(*), count(distinct lower(btrim(p.bill_full_name))), string_agg(distinct s.name, ', '), string_agg(distinct coalesce(p.channel_id, 'Mess'), ', '),
        left(string_agg(distinct p.source_name, ', '), 80), count(*) filter (where p.st <> 2), max(p.d)
 from p join sh on sh.pk = p.pk and sh.market_id is not distinct from p.market_id left join public.pos_shops s on s.id = p.shop_id
 group by p.pk, p.market_id order by 2 desc limit 40);
