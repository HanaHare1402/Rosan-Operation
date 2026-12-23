-- CHỈ ĐỌC. Đếm thử trước khi bật "Đơn nghi trùng" / "Khách hay hoàn" (cùng quy tắc với 20261226000000_don_nghi_trung.sql). Có thể mất 10-40 giây.
with b as materialized (
  select shop_id, pos_order_id, status, market_id, inserted_at, coalesce(local_day, (inserted_at at time zone 'Asia/Ho_Chi_Minh')::date) as d,
         ltrim(regexp_replace(coalesce(bill_phone_number, ''), '\D', '', 'g'), '0') as s, case when coalesce(status, 0) not in (3, 16, 4, 5, 15, 6, 7) then items end as items
  from public.orders where coalesce(status, 0) not in (6, 7)
), n as materialized (
  select *, ltrim(case when s ~ '^63\d{10,11}$' or s ~ '^(66|84)0?\d{9}$' then substr(s, 3) else s end, '0') as pk from b
), o as materialized (
  select n.*, (select string_agg(distinct k, ' | ' order by k) from (
      select lower(btrim(regexp_replace(coalesce(nullif(btrim(i->>'name'), ''), i->>'code', ''), '\s+', ' ', 'g'))) as k
      from jsonb_array_elements(case when jsonb_typeof(n.items) = 'array' then n.items else '[]'::jsonb end) i
      where not coalesce((i->>'bonus')::boolean, false)) z where k <> '') as ik
  from n where coalesce(status, 0) not in (3, 16, 4, 5, 15) and length(pk) between 8 and 11 and pk !~ '^(\d)\1+$'
), dup as (
  select distinct y.shop_id, y.pos_order_id from o y join o x on x.pk = y.pk and x.ik = y.ik and x.market_id is not distinct from y.market_id
   and y.d - x.d between 0 and 2 and (x.inserted_at, x.shop_id, x.pos_order_id) < (y.inserted_at, y.shop_id, y.pos_order_id)
), h as (
  select pk, market_id from n where status in (3, 16, 4, 5, 15) group by 1, 2 having count(*) >= 3 and count(*) filter (where status in (3, 16)) = 0
)
select (select count(*) from b where coalesce(status, 0) not in (3, 16, 4, 5, 15)) as don_dang_mo,
       (select count(*) from o) as don_mo_co_sdt_dung_duoc,
       (select count(*) from dup) as don_nghi_trung,
       (select count(*) from o join h on h.pk = o.pk and h.market_id is not distinct from o.market_id) as don_cua_khach_hay_hoan;
