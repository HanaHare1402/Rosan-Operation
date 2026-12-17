-- Kiểm tra các bảng tổng hợp sẵn (sản phẩm, page, tồn kho) - CHỈ ĐỌC, không thay đổi dữ liệu. Chạy bao nhiêu lần cũng được.
-- Kết quả 1 dòng:
--   con_lai_*        : số (ngày, cửa hàng) chưa tổng hợp lần đầu (máy chủ tự làm dần sau mỗi lần đồng bộ POS).
--   lech_san_pham    : số dòng bảng sản phẩm 14 ngày gần nhất lệch so với cách cũ (phải = 0).
--   lech_quang_cao   : số dòng chia tiền quảng cáo theo page 14 ngày gần nhất lệch so với cách cũ (phải = 0).
--   lech_ton_kho     : số dòng Tồn kho lệch so với cách cũ (phải = 0); null = chưa tổng hợp xong, Tồn kho đang dùng cách cũ.
--   chi_muc_cho_gui  : true = chỉ mục đơn chờ gửi dùng được; false = hỏng (chạy: drop index public.orders_pending_ins; rồi chạy lại
--                      file 20261223191000_chi_muc_cho_gui.sql); null = chưa tạo.
create or replace function pg_temp.ad_spend_alloc_v1(p_d1 date, p_d2 date)
returns table (day date, staff_id text, product_key text, product_name text, channel_id text, usd numeric)
language sql stable as $$
  with a as (
    select x.day, x.staff_id, x.product_key, x.product_name, x.channel_id, x.usd
    from public.ad_spend x where x.day >= p_d1 and x.day < p_d2
  ),
  sh as (select a.*, substr(a.product_key, 6) as shop from a where a.product_key like 'shop:%'),
  o as (
    select o.local_day as d, lower(btrim(o.page_name)) as shop,
           lower(coalesce(o.main_name, '(không rõ sản phẩm)')) as pk, max(coalesce(o.main_name, '(không rõ sản phẩm)')) as pname,
           sum(coalesce(o.cod, o.total_price, 0) + coalesce(o.platform_fee, 0)) as rev,
           sum(sum(coalesce(o.cod, o.total_price, 0) + coalesce(o.platform_fee, 0)))
             over (partition by o.local_day, lower(btrim(o.page_name))) as t
    from public.orders o
    where o.local_day >= p_d1 and o.local_day < p_d2 and coalesce(o.status, 0) not in (6, 7)
      and lower(btrim(o.page_name)) in (select distinct sh.shop from sh)
    group by 1, 2, 3
  )
  select a.day, a.staff_id, a.product_key, a.product_name, a.channel_id, a.usd from a where a.product_key not like 'shop:%'
  union all
  select sh.day, sh.staff_id, o.pk, o.pname, sh.channel_id, sh.usd * o.rev / o.t
  from sh join o on o.d = sh.day and o.shop = sh.shop
  where o.t > 0 and o.rev <> 0
  union all
  select sh.day, sh.staff_id, sh.product_key, sh.product_name, sh.channel_id, sh.usd
  from sh where not exists (select 1 from o where o.d = sh.day and o.shop = sh.shop and o.t > 0)
$$;

select
  (select count(*) from public.product_daily_dirty) as con_lai_san_pham,
  (select count(*) from public.stock_ship_dirty) as con_lai_ton_kho,
  (select count(*) from (
    (select l.code, max(l.name) nm, o.team_id, o.staff_id, o.status, o.project_id, o.channel_id, o.market_id,
            count(*) filter (where l.first_of_code) n, sum(l.qty) q, sum(l.rev) r, sum(l.qty * coalesce(l.ucost, 0)) c, max(l.ucost) u
     from public.orders o join public.order_lines l on l.shop_id = o.shop_id and l.pos_order_id = o.pos_order_id
     where o.local_day >= current_date - 14 and o.local_day < current_date + 2 and coalesce(o.status, 0) <> 7
     group by 1, 3, 4, 5, 6, 7, 8
     except
     select f.code, max(f.name), f.team_id, f.staff_id, f.status, f.project_id, f.channel_id, f.market_id,
            sum(f.n), sum(f.qty), sum(f.rev), sum(f.cost), max(f.ucost)
     from public.product_facts(current_date - 14, current_date + 2) f group by 1, 3, 4, 5, 6, 7, 8)
    union all
    (select f.code, max(f.name), f.team_id, f.staff_id, f.status, f.project_id, f.channel_id, f.market_id,
            sum(f.n), sum(f.qty), sum(f.rev), sum(f.cost), max(f.ucost)
     from public.product_facts(current_date - 14, current_date + 2) f group by 1, 3, 4, 5, 6, 7, 8
     except
     select l.code, max(l.name), o.team_id, o.staff_id, o.status, o.project_id, o.channel_id, o.market_id,
            count(*) filter (where l.first_of_code), sum(l.qty), sum(l.rev), sum(l.qty * coalesce(l.ucost, 0)), max(l.ucost)
     from public.orders o join public.order_lines l on l.shop_id = o.shop_id and l.pos_order_id = o.pos_order_id
     where o.local_day >= current_date - 14 and o.local_day < current_date + 2 and coalesce(o.status, 0) <> 7
     group by 1, 3, 4, 5, 6, 7, 8)
  ) x) as lech_san_pham,
  (select count(*) from (
    (select day, staff_id, product_key, product_name, channel_id, round(sum(usd), 6) from pg_temp.ad_spend_alloc_v1(current_date - 14, current_date + 2) group by 1, 2, 3, 4, 5
     except
     select day, staff_id, product_key, product_name, channel_id, round(sum(usd), 6) from public.ad_spend_alloc(current_date - 14, current_date + 2) group by 1, 2, 3, 4, 5)
    union all
    (select day, staff_id, product_key, product_name, channel_id, round(sum(usd), 6) from public.ad_spend_alloc(current_date - 14, current_date + 2) group by 1, 2, 3, 4, 5
     except
     select day, staff_id, product_key, product_name, channel_id, round(sum(usd), 6) from pg_temp.ad_spend_alloc_v1(current_date - 14, current_date + 2) group by 1, 2, 3, 4, 5)
  ) x) as lech_quang_cao,
  case when not exists (select 1 from public.stock_ship_dirty) then (select count(*) from (
    (select * from public.stock_report_old() except all select * from public.stock_report_new())
    union all
    (select * from public.stock_report_new() except all select * from public.stock_report_old())
  ) x) end as lech_ton_kho,
  (select i.indisvalid from pg_index i where i.indexrelid = to_regclass('public.orders_pending_ins')) as chi_muc_cho_gui;
