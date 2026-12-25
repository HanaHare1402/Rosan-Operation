-- Giá vốn từ 2027: nhận thêm mã có kèm tiêu đề dài ("Fruit Max Grow - Fruit Booster…"), màu ("Permanent Paint Penx2-Black")
-- và mã POS (G042-…) theo tên trên POS. Chỉ thử thêm khi cách cũ không ra giá, nên mã đã có giá không đổi. Năm 2026 không đổi.
-- Chạy lại nhiều lần không lỗi. Cần chạy trước: 20261227010000_gia_von_tu_mua_hang.sql.

-- Một món: theo mã / tên; không có thì theo tên của mã đó trên POS; không có nữa thì bỏ màu ở cuối.
create or replace function public.cost_one(p_code text, p_name text, p_day date) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare v numeric; nm text; b text;
begin
  v := public.cost_po(p_code, p_name, p_day); if v is not null then return v; end if;
  select max(name) into nm from public.pos_products where lower(code) = lower(btrim(p_code)) having count(distinct lower(name)) = 1;
  if nm is not null then v := public.cost_po(null, nm, p_day); if v is not null then return v; end if; end if;
  b := regexp_replace(btrim(p_code), '[\s-]+(black|white|brown|blue|pink|red|green|yellow|grey|gray|silver|gold)$', '', 'i');
  if b <> btrim(p_code) and b <> '' then return public.cost_po(b, null, p_day); end if;
  return null;
end $$;

create or replace function public.cost_2027(p_code text, p_name text, p_day date) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare v numeric; n int; q numeric; h text;
begin
  v := public.cost_po(p_code, null, p_day); if v is not null then return v; end if;
  if p_code ~* '\+|[x×]\s*\d+\s*$' or exists (select 1 from public.stock_kits where kit_key = lower(btrim(p_code))) then
    select count(*), sum(p.qty), case when bool_and(c.v is not null) then sum(p.qty * c.v) end into n, q, v
    from public.stock_parts(p_code) p cross join lateral (select public.cost_one(p.code, null, p_day) v) c;
    if (n > 1 or q > 1) and v is not null then return round(v, 2); end if;
    -- Đã biết là nhiều món mà thiếu giá: chỉ thử tiếp phần trước tiêu đề, không lấy giá một món thay cho cả combo.
    if n > 1 or q > 1 then
      h := btrim(split_part(p_code, ' - ', 1));
      return case when h <> '' and h <> btrim(p_code) then public.cost_2027(h, null, p_day) end;
    end if;
  end if;
  v := public.cost_one(p_code, p_name, p_day); if v is not null then return v; end if;
  h := btrim(split_part(coalesce(p_code, ''), ' - ', 1));                                         -- "Tên hàng x2 - tiêu đề dài"
  if h <> '' and h <> btrim(p_code) then return public.cost_2027(h, null, p_day); end if;
  h := regexp_replace(btrim(coalesce(p_code, '')), '[\s-]+(black|white|brown|blue|pink|red|green|yellow|grey|gray|silver|gold)$', '', 'i');   -- "Tên hàngx2-Black"
  if h <> '' and h <> btrim(p_code) then return public.cost_2027(h, null, p_day); end if;
  if btrim(coalesce(p_name, '')) <> '' and lower(btrim(p_name)) <> lower(btrim(coalesce(p_code, ''))) then return public.cost_2027(p_name, null, p_day); end if;  -- mã bị cắt, tên còn đủ
  return null;
end $$;
revoke all on function public.cost_one(text, text, date), public.cost_2027(text, text, date) from public, anon, authenticated;
do $do$ begin
  if to_regrole('service_role') is not null then grant execute on function public.cost_one(text, text, date), public.cost_2027(text, text, date) to service_role; end if; end $do$;

-- ---------- Kết quả ----------
-- A: mã còn thiếu giá (trừ shop Giáo dục và sách). B: Mua hàng ghi giá theo set nhiều chiếc, POS bán combo "xN": cần xem lại đơn vị bán.
with sach as (select distinct lower(btrim(split_part(name, ':', 1))) k from public.pos_products where name ~ '^[A-Z0-9 ]{2,9}\s*:'),
raw as (
  select btrim(coalesce(i->>'code', '')) code, i->>'name' ten, coalesce((i->>'quantity')::numeric, 1) sl, s.name shop, i
  from public.orders o left join public.pos_shops s on s.id = o.shop_id cross join lateral jsonb_array_elements(case when jsonb_typeof(o.items) = 'array' then o.items else '[]' end) i
  where o.inserted_at >= now() - interval '30 days' and coalesce(o.status, 0) not in (6, 7) and coalesce(s.name, '') !~* 'gi[áa]o\s*d[ụu]c'),
l as (select code, max(ten) ten, sum(sl) sl, string_agg(distinct shop, ', ') shop, (array_agg(i order by (i ? 'parts') desc))[1] i from raw where code <> '' group by 1),
a as (
  select 'A. Chưa có giá' as loai, l.code as ma, l.ten, l.sl as ban_30_ngay, l.shop as ghi_chu from l
  where public.cost_item(l.i, public.cost_po_from()) is null and l.ten !~ '^[A-Z0-9 ]{2,9}\s*:' and lower(split_part(l.code, ' - ', 1)) not in (select k from sach)
    and not exists (select 1 from public.stock_parts(split_part(l.code, ' - ', 1)) p where lower(p.code) in (select k from sach)
                    or exists (select 1 from public.pos_products y where lower(y.code) = lower(p.code) and y.name ~ '^[A-Z0-9 ]{2,9}\s*:'))),
lo as (select distinct on (o.code) o.code, i.name_en, o.attr, o.sell_cost from public.po_orders o join public.po_items i on i.code = o.code
       where o.status = 'da_ve' and o.sell_unit = 'set' order by o.code, o.recv_date desc, o.id desc),
b as (
  select 'B. Xem lại đơn vị bán', lo.code, lo.name_en, sum(l.sl), 'Mua hàng: ' || round(lo.sell_cost) || ' đ / set (' || coalesce(nullif(btrim(regexp_replace(lo.attr, '\s+', ' ', 'g')), ''), 'không ghi mấy chiếc') || '). POS bán: ' || string_agg(distinct 'x' || p.qty::text, ', ')
  from l cross join lateral public.stock_parts(split_part(l.code, ' - ', 1)) p
  cross join lateral (select regexp_replace(lower(btrim(p.code)), '[\s-]+(black|white|brown|blue|pink|red|green|yellow|grey|gray|silver|gold)$', '') c) c
  join lo on lower(lo.name_en) = c.c or lower(lo.code) = c.c
    or lower(lo.name_en) in (select lower(y.name) from public.pos_products y where lower(y.code) = c.c)
  where p.qty > 1 group by lo.code, lo.name_en, lo.attr, lo.sell_cost
  -- Chỉ báo khi POS bán từ đủ một set trở lên (VD set 5 chiếc, POS bán x5); không ghi số chiếc thì báo khi bán từ x5.
  having max(p.qty) >= greatest(2, coalesce((regexp_match(lower(lo.attr), '(\d+)\s*(?:c|cái|chiếc|pcs|v|viên|tấm|miếng)(?![a-zà-ỹ])'))[1]::numeric, 5)))
select * from a union all select * from b order by 1, 4 desc limit 300;
