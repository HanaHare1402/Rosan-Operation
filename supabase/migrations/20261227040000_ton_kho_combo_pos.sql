-- 1) Đơn tạo từ 01/01/2027: tồn kho trừ combo theo món con khai báo trên POS (đơn trước đó vẫn tách theo tên như cũ, số không đổi).
-- 2) Magnetic Mine Cubes: giá vốn tháng 12/2026 trong Giá vốn / Nhập xuất tồn về 496 đ một chiếc (đang là giá cả set 25 chiếc).
-- Chạy lại nhiều lần không lỗi. Cần chạy trước: 20261227010000_gia_von_tu_mua_hang.sql.

-- Món con kèm mã mẫu mã, để kho dùng mã mẫu mã (Kho sách) trừ đúng mã.
create or replace function public.pos_parts(i jsonb) returns jsonb language sql stable security definer set search_path = public as $$
  select case when jsonb_typeof(i->'components') = 'array' and jsonb_array_length(i->'components') > 0 then jsonb_build_object('parts',
    (select jsonb_agg(jsonb_build_object('code', p.code, 'vcode', nullif(btrim(p.vcode), ''), 'name', coalesce(c->>'name', p.name), 'qty', coalesce((c->>'quantity')::numeric, 1)) order by n)
     from jsonb_array_elements(i->'components') with ordinality t(c, n) left join public.pos_products p on p.variation_id = c->>'variation_id')) else '{}'::jsonb end $$;

create or replace function public.stock_has_parts(i jsonb) returns boolean language sql immutable as $$
  select jsonb_typeof(i->'parts') = 'array' and jsonb_array_length(i->'parts') > 0
     and not exists (select 1 from jsonb_array_elements(case when jsonb_typeof(i->'parts') = 'array' then i->'parts' else '[]'::jsonb end) c where coalesce(btrim(c->>'code'), '') = '' or coalesce((c->>'qty')::numeric, 0) <= 0) $$;
-- Dòng combo → từng món con (số lượng bán và số lượng hoàn nhân theo). Có món chưa rõ mã thì giữ nguyên dòng, tách theo tên như cũ.
-- Viết bằng plpgsql để Postgres nhớ sẵn cách chạy: sổ chi tiết đọc hàng chục nghìn đơn một lần.
create or replace function public.stock_src(p_items jsonb) returns jsonb language plpgsql immutable as $$
declare i jsonb; c jsonb; r jsonb[] := '{}'; k jsonb[]; q numeric; rt numeric; cq numeric;
begin
  for i in select value from jsonb_array_elements(p_items) loop
    k := '{}';
    if jsonb_typeof(i->'parts') = 'array' then
      q := coalesce((i->>'quantity')::numeric, 1); rt := (i->>'ret')::numeric;
      for c in select value from jsonb_array_elements(i->'parts') loop
        cq := coalesce((c->>'qty')::numeric, 0);
        if coalesce(btrim(c->>'code'), '') = '' or cq <= 0 then k := '{}'; exit; end if;
        k := k || jsonb_build_object('code', c->>'code', 'vcode', c->'vcode', 'name', c->>'name', 'quantity', q * cq, 'ret', rt * cq);
      end loop;
    end if;
    if cardinality(k) > 0 then r := r || k; else r := r || i; end if;
  end loop;
  return to_jsonb(r);
end $$;
grant execute on function public.stock_src(jsonb) to authenticated;

do $do$
declare r record; s text; k int;
  src constant text := $x$(case when o.inserted_at >= timestamptz '2027-01-01 00:00:00+07' and o.items @? '$[*].parts' then public.stock_src(o.items) else o.items end)$x$;
  a1 constant text := 'public.stock_items(o.items, true) else coalesce(o.items, ''[]''::jsonb) end) i';
  a2 constant text := 'jsonb_array_elements(coalesce(o.items, ''[]''::jsonb)) i';
begin
  for r in select * from (values ('stock_ledger', 1), ('stock_ledger_orders', 1), ('stock_since', 1), ('stock_report_new', 1), ('stock_report_old', 2), ('stock_flow_old', 1), ('stock_ship_agg', 1)) v(fn, n) loop
    select pg_get_functiondef(p.oid) into strict s from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = r.fn;
    if position('stock_src' in s) > 0 then continue; end if;
    k := case when r.fn = 'stock_ship_agg' then (length(s) - length(replace(s, a2, ''))) / length(a2) else (length(s) - length(replace(s, a1, ''))) / length(a1) end;
    if k <> r.n then raise exception 'Hàm % khác bản mong đợi, chưa đổi gì. Gửi thông báo này cho người hỗ trợ.', r.fn; end if;
    s := case when r.fn = 'stock_ship_agg' then replace(s, a2, 'jsonb_array_elements(coalesce(' || src || ', ''[]''::jsonb)) i')
              else replace(s, a1, 'public.stock_items(' || src || ', true) else coalesce(' || src || ', ''[]''::jsonb) end) i') end;
    execute s;
  end loop;
end $do$;
-- Nếu chạy file này sau 01/01/2027: tổng hợp lại các ngày đã có đơn 2027.
insert into public.stock_ship_dirty (day, shop_id) select distinct day, shop_id from public.stock_ship_daily where day >= date '2026-12-31' and current_date >= date '2027-01-01' on conflict (day, shop_id) do nothing;

-- ---------- Magnetic Mine Cubes: giá vốn 12/2026 ----------
create temp table if not exists _mmc (k text);
truncate _mmc;
insert into _mmc
select distinct x.k from (
  select product_key k from public.stock_counts union select product_key from public.stock_moves union select sku_key from public.cost_monthly) x
where x.k in ('magnetic mine cubes', 'ht775') or x.k in (select lower(btrim(code)) from public.pos_products where lower(btrim(name)) = 'magnetic mine cubes');
insert into public.cost_monthly (sku_key, month, sku, name, kind, grp, cost_vnd, updated_by_name, updated_at)
select m.k, date '2026-12-01', coalesce(c.sku, s.code, m.k), coalesce(c.name, 'Magnetic Mine Cubes'), coalesce(c.kind, 'Đơn lẻ'), c.grp, 496, 'Sửa theo chiếc (1 set = 25)', now()
from _mmc m
left join lateral (select sku, name, kind, grp from public.cost_monthly c where c.sku_key = m.k order by month desc limit 1) c on true
left join lateral (select max(code) code from public.stock_counts s where s.product_key = m.k) s on true
on conflict (sku_key, month) do update set cost_vnd = 496, updated_by_name = excluded.updated_by_name, updated_at = now() where cost_monthly.cost_vnd > 5000;
notify pgrst, 'reload schema';

-- ---------- Kết quả ----------
select * from (
  select 1 as stt, 'Giá vốn 12/2026' as muc, c.sku as ma, c.cost_vnd as so, 'đ / chiếc' as ghi_chu from public.cost_monthly c where c.sku_key in (select k from _mmc) and c.month = date '2026-12-01'
  union all
  select 2, 'Mốc kiểm kho đang dùng', coalesce(s.code, '(mã này không có trong lần kiểm kho)'), s.qty, w.name || ': tính từ đầu ngày ' || to_char(x.d, 'dd/mm/yyyy')
  from public.warehouses w cross join lateral (select max(as_of) d from public.stock_counts c where c.wh_id = w.id) x
  left join public.stock_counts s on s.wh_id = w.id and s.as_of = x.d and s.product_key in (select k from _mmc)
  where x.d is not null and (s.id is not null or w.name ilike '%gia dụng%')
  union all
  select 3, 'Phiếu kho từ mốc', m.code, m.qty, w.name || ' · ' || to_char(m.day, 'dd/mm/yyyy') || ' · ' || m.kind || coalesce(' · ' || m.note, '')
  from public.stock_moves m join public.warehouses w on w.id = m.wh_id where m.product_key in (select k from _mmc) and m.day >= coalesce((select max(as_of) from public.stock_counts c where c.wh_id = m.wh_id), m.day)
  union all
  select 4, 'Đơn tạo tháng 12/2026', l.code, sum(l.qty), count(distinct (l.shop_id, l.pos_order_id)) || ' đơn · giá vốn đang tính ' || to_char(coalesce(sum(l.qty * (i->>'ucost')::numeric), 0), 'FM999G999G999G990') || ' đ'
  from public.order_lines l join public.orders o using (shop_id, pos_order_id) cross join lateral (select o.items->(l.n - 1) i) z
  where lower(l.code) like 'magnetic mine cube%' or lower(l.code) in (select k from _mmc) group by l.code, date_trunc('month', o.inserted_at at time zone 'Asia/Ho_Chi_Minh') having date_trunc('month', o.inserted_at at time zone 'Asia/Ho_Chi_Minh') = date '2026-12-01'
) t order by stt, ghi_chu;
