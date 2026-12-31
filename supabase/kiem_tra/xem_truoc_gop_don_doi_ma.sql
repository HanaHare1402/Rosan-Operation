-- XEM TRƯỚC, CHỈ ĐỌC, KHÔNG SỬA GÌ: đơn Shopee bị lưu hai dòng do POS đổi mã, và tồn kho sẽ tăng lại bao nhiêu khi gộp.
with s as materialized (
  select o.shop_id, o.pos_order_id ma, o.status, o.local_day, o.inserted_at, o.shipped_at, o.cod, o.raw->>'system_id' sid, o.updated_at, o.synced_at
  from public.orders o where o.channel_id = 'shopee'),
r as materialized (
  select s.*, row_number() over w stt, first_value(ma) over w ma_that, first_value(shipped_at) over w ship_that, first_value(inserted_at) over w tao_that
  from s where sid is not null window w as (partition by shop_id, sid order by updated_at desc nulls last, synced_at desc nulls last, ma)),
g as materialized (select * from r where stt > 1 and coalesce(status, 0) <> 7),
w as materialized (
  select w.id, w.name, w.pos_shop_ids shops, coalesce(w.code_variant, false) cv, array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') names,
    array(select z from public.warehouses w2, unnest(w2.pos_shop_ids) z) taken, (select max(c.as_of) from public.stock_counts c where c.wh_id = w.id) as_of
  from public.warehouses w where w.active),
h as materialized (   -- hàng trong dòng thừa đã rời kho, kèm ngày gửi của dòng thừa và của đơn thật
  select w.id, w.name kho, w.as_of, w.cv, i->>'code' code, i->>'name' ten, coalesce((i->>'quantity')::numeric, 1) q,
    (g.shipped_at at time zone coalesce(k.timezone, 'Asia/Ho_Chi_Minh'))::date d1, (g.ship_that at time zone coalesce(k.timezone, 'Asia/Ho_Chi_Minh'))::date d2
  from g join public.orders o on o.shop_id = g.shop_id and o.pos_order_id = g.ma left join public.markets k on k.id = o.market_id
  join w on (case when cardinality(w.shops) > 0 then o.shop_id = any(w.shops) else lower(btrim(o.warehouse)) = any(w.names) and coalesce(o.shop_id, '') <> all(w.taken) end)
  cross join lateral jsonb_array_elements(case when w.cv then public.stock_items(o.items, true) else coalesce(o.items, '[]'::jsonb) end) i
  where g.shipped_at is not null and g.status in (2,3,4,5,15,16) and coalesce(btrim(i->>'code'), '') <> ''),
p as materialized (select c.code c, x.code, x.qty from (select distinct code from h) c cross join lateral public.stock_parts(c.code) x),
t as (   -- đang trừ = dòng thừa + đơn thật; sau khi gộp chỉ trừ một lần, theo ngày sớm nhất
  select h.kho, h.as_of, case when h.cv then public.stock_vkey(p.code) else p.code end ma, max(h.ten) ten,
    sum(h.q * p.qty * ((d1 >= coalesce(as_of, d1))::int + (coalesce(d2 >= coalesce(as_of, d2), false))::int - (d2 is not null and least(d1, d2) >= coalesce(as_of, least(d1, d2)))::int)) tang
  from h join p on p.c = h.code group by 1, 2, 3)
select x.noi_dung, x.ket_qua from (
  select 1 a, 0::numeric b, '1. Dòng thừa sẽ gộp' noi_dung, count(*) || ' đơn, COD ' || coalesce(sum(cod), 0) || ' Peso, khác giờ tạo: ' || count(*) filter (where inserted_at is distinct from tao_that) ket_qua from g
  union all select 2, 0, '2. Shopee tháng ' || to_char(s.local_day, 'MM/YYYY') || ': đơn đã gửi', count(*) || ' → ' || count(*) filter (where stt = 1) from r s where s.status in (2,3,4,5,15,16) and s.local_day >= '2026-11-01' group by to_char(s.local_day, 'MM/YYYY')
  union all select 3, 0, '3. Shopee tháng ' || to_char(s.local_day, 'MM/YYYY') || ': đơn đang giao', count(*) || ' → ' || count(*) filter (where stt = 1) from r s where s.status = 2 and s.local_day >= '2026-11-01' group by to_char(s.local_day, 'MM/YYYY')
  union all select 4, 0, '4. Kho ' || kho || ' (kiểm kho ' || coalesce(to_char(as_of, 'DD/MM/YYYY'), 'chưa có') || '): tồn tăng lại', '+' || sum(tang) || ' món, ' || count(*) filter (where tang <> 0) || ' mã' from t group by kho, as_of
  union all (select 5, -tang, '5. ' || kho || ' · ' || ma || ' · ' || coalesce(ten, ''), '+' || tang from t where tang <> 0 order by tang desc limit 60)) x
order by x.a, x.b, x.noi_dung;
