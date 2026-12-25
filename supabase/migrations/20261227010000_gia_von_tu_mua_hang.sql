-- Từ 01/01/2027: giá vốn lấy từ Mua hàng (hàng đã về). Đơn tạo trước ngày đó tính y như cũ, không đổi số.
--   * Lô hàng về gần nhất tính đến ngày tạo đơn; cùng ngày về nhiều lô thì lấy bình quân theo số lượng.
--   * Mã gồm nhiều phần (po_items.mix = 'cong', VD gậy + cưa): cộng giá các phần. Mã gồm nhiều cỡ ('tb'): bình quân theo số lượng.
--   * Combo: món con và số lượng lấy từ đơn trên POS (components), giá từng món lấy từ Mua hàng; thiếu giá một món thì coi như chưa có giá vốn.
--   * Hàng về, sửa đơn mua, chốt cước → chỉ đánh dấu tính lại đơn năm 2027 có mã đó.
-- Chạy lại nhiều lần không lỗi. Cần chạy trước: các file Mua hàng tới 20261226050000.

create or replace function public.cost_po_from() returns date language sql immutable as $$ select date '2027-01-01' $$;

-- ---------- 1. Giá từng lô ----------
alter table public.po_items add column if not exists mix text not null default '';
alter table public.po_items drop constraint if exists po_items_mix_check;
alter table public.po_items add constraint po_items_mix_check check (mix in ('', 'cong', 'tb'));

create table if not exists public.po_lot_cost (
  ck text not null, gk text not null, code text not null, en text not null default '', pk text not null default '',
  d date not null, v numeric not null, parts jsonb, primary key (ck, gk));
create index if not exists po_lot_cost_en on public.po_lot_cost (en) where en <> '';
create index if not exists po_lot_cost_pk on public.po_lot_cost (pk) where pk <> '';
alter table public.po_lot_cost enable row level security;   -- không policy: chỉ đọc qua hàm
revoke all on public.po_lot_cost from anon, authenticated;

create or replace function public.po_lots_of(p_codes text[]) returns setof public.po_lot_cost
language sql stable security definer set search_path = public as $$
  with o as (
    select lower(btrim(o.code)) ck, o.*, i.mix, lower(btrim(i.name_en)) en, lower(btrim(i.pos_code)) pk, coalesce(o.recv_date, o.order_date) rd,
           bool_or(o.status in ('cho_dat', 'da_dat')) over (partition by o.code, o.order_date) wait
    from public.po_orders o join public.po_items i on i.code = o.code
    where o.status <> 'huy' and (p_codes is null or lower(btrim(o.code)) = any(p_codes))),
  r as (select o.*, case when mix = '' then 'v' || rd else 'd' || order_date end gk,
               coalesce(nullif(lower(btrim(attr)), ''), '#' || id) part from o where status = 'da_ve' and sell_cost > 0 and total_vnd > 0 and (mix = '' or not wait)),
  -- Bình quân theo số lượng bán = tổng tiền ÷ tổng số lượng (số lượng = tiền ÷ đơn giá, đã quy theo set / pcs).
  p as (select ck, gk, part, sum(total_vnd) / sum(total_vnd / sell_cost) v from r where mix = 'cong' group by 1, 2, 3),
  c as (select ck, gk, sum(v) v, count(*) n, jsonb_object_agg(part, round(v, 2)) parts from p group by 1, 2),
  g as (select ck, gk, max(code) code, max(en) en, max(pk) pk, max(mix) mix, max(rd) d, sum(total_vnd) / sum(total_vnd / sell_cost) v from r group by 1, 2)
  select g.ck, g.gk, g.code, g.en, g.pk, g.d, round(coalesce(c.v, g.v), 2), c.parts
  from g left join c on c.ck = g.ck and c.gk = g.gk
  where g.mix <> 'cong' or c.n > 1   -- mới về một phần thì chưa đủ bộ, giữ giá bộ gần nhất trước đó
$$;
revoke all on function public.po_lots_of(text[]) from public, anon, authenticated;

-- ---------- 2. Tra giá ----------
-- p_how: 'ma' chỉ khớp mã (mã Mua hàng, mã đã gán tay, mã POS, tên tiếng Anh = mã); 'ten' khớp thêm tên trên POS.
-- Viết bằng plpgsql để database nhớ kế hoạch truy vấn (gọi cho từng dòng hàng khi tính lại đơn).
create or replace function public.cost_po(p_code text, p_name text, p_day date) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare c0 text := lower(btrim(coalesce(p_code, ''))); c1 text; nm text := lower(btrim(coalesce(p_name, ''))); r numeric;
begin
  select lower(btrim(cost_code)) into c1 from public.product_alias where pos_key = c0;
  c1 := coalesce(c1, c0);
  if c1 = '' and nm = '' then return null; end if;
  select z.v into r from (
    select l.d, l.v, l.ck, l.gk from public.po_lot_cost l where l.ck = c1 and c1 <> '' union
    select l.d, l.v, l.ck, l.gk from public.po_lot_cost l where l.en = c1 and l.en <> '' union
    select l.d, l.v, l.ck, l.gk from public.po_lot_cost l where l.pk = c0 and l.pk <> '' union
    select l.d, l.v, l.ck, l.gk from public.po_lot_cost l where l.en = nm and l.en <> '') z
  -- Lô gần nhất tính đến ngày đó; chưa có lô nào thì lấy lô đầu tiên sau đó.
  order by (z.d <= p_day) desc, case when z.d <= p_day then z.d end desc, z.d, case when z.d <= p_day then z.ck end desc, case when z.d <= p_day then z.gk end desc, z.ck, z.gk limit 1;
  return r;
end $$;

-- Mã có sẵn trong Mua hàng → giá đó. Không có thì tách theo khai báo combo của web hoặc "A + B", "A x2"; vẫn không được thì khớp theo tên.
create or replace function public.cost_2027(p_code text, p_name text, p_day date) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare v numeric; n int; q numeric;
begin
  v := public.cost_po(p_code, null, p_day); if v is not null then return v; end if;
  if p_code ~* '\+|[x×]\s*\d+\s*$' or exists (select 1 from public.stock_kits where kit_key = lower(btrim(p_code))) then
    select count(*), sum(p.qty), case when bool_and(c.v is not null) then sum(p.qty * c.v) end into n, q, v
    from public.stock_parts(p_code) p cross join lateral (select public.cost_po(p.code, null, p_day) v) c;
    if n > 1 or q > 1 then return round(v, 2); end if;
  end if;
  return public.cost_po(p_code, p_name, p_day);
end $$;

-- Một dòng hàng trên đơn: có món con từ POS thì cộng từng món.
create or replace function public.cost_item(p_item jsonb, p_day date) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare v numeric;
begin
  if p_day >= public.cost_po_from() and jsonb_typeof(p_item->'parts') = 'array' and jsonb_array_length(p_item->'parts') > 0 then
    select case when bool_and(c.v is not null) then round(sum((x->>'qty')::numeric * c.v), 2) end into v
    from jsonb_array_elements(p_item->'parts') x cross join lateral (select public.cost_po(x->>'code', x->>'name', p_day) v) c;
    return v;
  end if;
  return public.cost_at(p_item->>'code', p_item->>'name', p_day);
end $$;
revoke all on function public.cost_po(text, text, date), public.cost_2027(text, text, date), public.cost_item(jsonb, date) from public, anon, authenticated;

-- cost_at: trước 2027 giữ nguyên bản cũ (đổi tên thành cost_at_2026), từ 2027 dùng Mua hàng.
do $do$
declare s text;
begin
  if to_regprocedure('public.cost_at_2026(text,text,date)') is null then
    s := pg_get_functiondef('public.cost_at(text,text,date)'::regprocedure);
    if position('FUNCTION public.cost_at(' in s) = 0 or position('public.purchases' in s) = 0 then raise exception 'Hàm cost_at khác bản mong đợi, dừng lại để kiểm tra.'; end if;
    execute replace(s, 'FUNCTION public.cost_at(', 'FUNCTION public.cost_at_2026(');
  end if;
end $do$;
create or replace function public.cost_at(p_code text, p_name text, p_day date) returns numeric
language plpgsql stable security definer set search_path = public as $$
begin
  if p_day >= public.cost_po_from() then return public.cost_2027(p_code, p_name, p_day); end if;
  return public.cost_at_2026(p_code, p_name, p_day);
end $$;
revoke all on function public.cost_at_2026(text, text, date) from public, anon, authenticated;
do $do$ begin
  if to_regrole('service_role') is not null then grant execute on function public.cost_item(jsonb, date), public.cost_2027(text, text, date), public.cost_po(text, text, date) to service_role; end if; end $do$;

-- ---------- 3. Giữ món con của combo từ POS ----------
create or replace function public.pos_comp(i jsonb) returns jsonb language sql immutable as $$
  select case when jsonb_typeof(i->'components') = 'array' and jsonb_array_length(i->'components') > 0 then
    (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('variation_id', c->'variation_id', 'quantity', c->'quantity', 'item_quantity', c->'item_quantity',
       'name', coalesce(c->'variation_info'->'name', c->'name'))) order by n) from jsonb_array_elements(i->'components') with ordinality t(c, n)) end $$;
create or replace function public.pos_parts(i jsonb) returns jsonb language sql stable security definer set search_path = public as $$
  select case when jsonb_typeof(i->'components') = 'array' and jsonb_array_length(i->'components') > 0 then jsonb_build_object('parts',
    (select jsonb_agg(jsonb_build_object('code', p.code, 'name', coalesce(c->>'name', p.name), 'qty', coalesce((c->>'quantity')::numeric, 1)) order by n)
     from jsonb_array_elements(i->'components') with ordinality t(c, n) left join public.pos_products p on p.variation_id = c->>'variation_id')) else '{}'::jsonb end $$;

-- Món con → mã combo đã thấy trên đơn: để biết đơn combo nào cần tính lại khi giá món con đổi.
create table if not exists public.pos_combo_part (part text not null, combo text not null, primary key (part, combo));
alter table public.pos_combo_part enable row level security;
revoke all on public.pos_combo_part from anon, authenticated;

do $do$
declare s text; a text; b text;
begin
  s := pg_get_functiondef('public.pos_slim(jsonb)'::regprocedure);
  if position('pos_comp' in s) = 0 then
    a := $x$'product_name', i->'product_name', 'retail_price', i->'retail_price',$x$;
    if position(a in s) = 0 then raise exception 'Hàm pos_slim khác bản mong đợi, dừng lại để kiểm tra.'; end if;
    execute replace(s, a, a || $x$ 'components', public.pos_comp(i),$x$);
  end if;
  s := pg_get_functiondef('public.order_derive()'::regprocedure);
  if position('cost_item' in s) = 0 then
    a := $x$'vcode', nullif(btrim(i->'variation_info'->>'display_id'), ''))), '[]'::jsonb)$x$;
    b := $x$public.cost_at(t.i->>'code', t.i->>'name', $x$;
    if position(a in s) = 0 or position(b in s) = 0 or position('  new.derived_at := clock_timestamp();' in s) = 0 then raise exception 'Hàm order_derive khác bản mong đợi, dừng lại để kiểm tra.'; end if;
    s := replace(s, a, $x$'vcode', nullif(btrim(i->'variation_info'->>'display_id'), '')) || public.pos_parts(i)), '[]'::jsonb)$x$);
    s := replace(s, b, 'public.cost_item(t.i, ');
    s := replace(s, '  new.derived_at := clock_timestamp();', $x$  if new.items @? '$[*].parts' then
    insert into public.pos_combo_part (part, combo)
    select distinct lower(btrim(k.v)), lower(btrim(i->>'code')) from jsonb_array_elements(new.items) i cross join lateral jsonb_array_elements(case when jsonb_typeof(i->'parts') = 'array' then i->'parts' else '[]' end) c
      cross join lateral (values (c->>'code'), (c->>'name')) k(v)
    where coalesce(btrim(k.v), '') <> '' and coalesce(btrim(i->>'code'), '') <> '' and not exists (select 1 from public.pos_combo_part y where y.part = lower(btrim(k.v)) and y.combo = lower(btrim(i->>'code')))
    order by 1, 2 on conflict do nothing;
  end if;
  new.derived_at := clock_timestamp();$x$);
    execute s;
  end if;
end $do$;

-- ---------- 4. Mua hàng đổi → cập nhật giá lô, đánh dấu tính lại đơn 2027 ----------
create or replace function public.po_lots_sync(p_codes text[]) returns integer
language plpgsql security definer set search_path = public as $$
declare ch jsonb; n int := 0; x record; keys text[]; nms text[]; frm timestamptz;
begin
  p_codes := (select array_agg(distinct lower(btrim(c))) from unnest(p_codes) c where btrim(coalesce(c, '')) <> '');
  if p_codes is null then return 0; end if;
  with nw as materialized (select * from public.po_lots_of(p_codes)),
  del as (delete from public.po_lot_cost l where l.ck = any(p_codes) and not exists (select 1 from nw where nw.ck = l.ck and nw.gk = l.gk) returning l.ck, l.d, l.en, l.pk),
  ups as (insert into public.po_lot_cost as l select * from nw where not exists (select 1 from public.po_lot_cost z where z is not distinct from nw)
          on conflict (ck, gk) do update set code = excluded.code, en = excluded.en, pk = excluded.pk, d = excluded.d, v = excluded.v, parts = excluded.parts returning l.ck, l.d, l.en, l.pk),
  -- Giá trị cũ của dòng bị sửa (câu lệnh thấy bảng như lúc bắt đầu).
  old as (select l.ck, l.d, l.en, l.pk from public.po_lot_cost l join ups u on u.ck = l.ck)
  select jsonb_agg(to_jsonb(t)) into ch from (select ck, min(d) d, array_agg(distinct en) en, array_agg(distinct pk) pk from (select * from del union all select * from ups union all select * from old where exists (select 1 from ups where ups.ck = old.ck and (ups.en, ups.pk) is distinct from (old.en, old.pk)) union all
     select o.ck, o.d, o.en, o.pk from (select l.* from public.po_lot_cost l join nw on nw.ck = l.ck and nw.gk = l.gk and (nw.d, nw.v) is distinct from (l.d, l.v)) o) z group by ck) t;
  if ch is null or now() < cost_po_from() at time zone 'Asia/Ho_Chi_Minh' then return 0; end if;
  for x in select * from jsonb_to_recordset(ch) as t(ck text, d date, en text[], pk text[]) loop
    -- Lô mới chỉ ảnh hưởng đơn từ ngày lô về; mã chưa có lô nào trước đó thì cả các đơn trước cũng dùng giá này.
    frm := (case when exists (select 1 from public.po_lot_cost l where l.ck = x.ck and l.d < x.d) then greatest(x.d, cost_po_from()) else cost_po_from() end)::timestamp at time zone 'Asia/Ho_Chi_Minh';
    keys := array(select distinct k from (select x.ck k union select unnest(x.en) union select unnest(x.pk) union select a.pos_key from public.product_alias a where lower(a.cost_code) = x.ck or lower(a.cost_code) = any(x.en)) z where k <> '');
    keys := keys || array(select combo from public.pos_combo_part where part = any(keys));
    update public.orders o set derived_at = null from (
      select l.shop_id, l.pos_order_id from public.order_lines l where lower(l.code) = any(keys) union
      select l.shop_id, l.pos_order_id from public.order_lines l where lower(l.name) = any(array_remove(x.en, ''))) l
    where o.shop_id = l.shop_id and o.pos_order_id = l.pos_order_id and o.derived_at is not null and o.inserted_at >= frm;
    get diagnostics n = row_count;
  end loop;
  return n;
end $$;
revoke all on function public.po_lots_sync(text[]) from public, anon, authenticated;

create or replace function public.po_lots_trg() returns trigger language plpgsql security definer set search_path = public as $$
declare c text[];
begin
  if tg_op = 'INSERT' then select array_agg(code) into c from new_rows;
  elsif tg_op = 'DELETE' then select array_agg(code) into c from old_rows;
  else select array_agg(code) into c from (select code from new_rows union select code from old_rows) z; end if;
  perform public.po_lots_sync(c); return null;
end $$;
do $do$
declare t text;
begin
  foreach t in array array['po_orders', 'po_items'] loop
    execute format('drop trigger if exists %1$s_lots_ins on public.%1$s; drop trigger if exists %1$s_lots_upd on public.%1$s; drop trigger if exists %1$s_lots_del on public.%1$s', t);
    execute format('create trigger %1$s_lots_ins after insert on public.%1$s referencing new table as new_rows for each statement execute function public.po_lots_trg()', t);
    execute format('create trigger %1$s_lots_upd after update on public.%1$s referencing old table as old_rows new table as new_rows for each statement execute function public.po_lots_trg()', t);
    execute format('create trigger %1$s_lots_del after delete on public.%1$s referencing old table as old_rows for each statement execute function public.po_lots_trg()', t);
  end loop;
end $do$;

-- Mã đã chốt cách tính: gậy + cưa, đế mài + đá mài thì cộng; hộp to / hộp nhỏ thì bình quân.
update public.po_items set mix = 'cong' where upper(code) in ('MC78', 'VP3978') and mix = '';
update public.po_items set mix = 'tb' where upper(code) = 'HT1073' and mix = '';
select public.po_lots_sync(array(select code from public.po_items)) as da_dung_gia_lo;

-- ---------- 5. Cho trang Nhập xuất tồn và Giá vốn đọc giá lô ----------
create or replace function public.po_lot_prices() returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not (select public.sees_cost()) then raise exception 'Vai trò này không xem được giá vốn.'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('code', code, 'en', en, 'pk', pk, 'd', d, 'v', v) order by d, ck, gk), '[]'::jsonb) from public.po_lot_cost);
end $$;
revoke all on function public.po_lot_prices() from public, anon;
grant execute on function public.po_lot_prices() to authenticated;
notify pgrst, 'reload schema';

-- ---------- 6. Kết quả: mã đang bán 30 ngày qua mà Mua hàng chưa có giá (trừ shop Giáo dục) ----------
with l as (
  select btrim(l.code) code, max(l.name) ten, sum(l.qty) sl, string_agg(distinct s.name, ', ') shop
  from public.order_lines l join public.orders o using (shop_id, pos_order_id) left join public.pos_shops s on s.id = o.shop_id
  where o.inserted_at >= now() - interval '30 days' and coalesce(o.status, 0) not in (6, 7) and coalesce(s.name, '') !~* 'gi[áa]o\s*d[ụu]c'
  group by 1)
select case when l.ten ~ '^[A-Z0-9]{2,8}\s*:' then '3. Sách' when p.n > 1 or p.q > 1 then '2. Combo' else '1. Hàng thường' end as loai,
       l.code as ma, l.ten, l.sl as ban_30_ngay, l.shop
from l cross join lateral (select count(*) n, sum(qty) q from public.stock_parts(l.code)) p
where public.cost_2027(l.code, l.ten, public.cost_po_from()) is null
order by 1, 4 desc limit 300;
