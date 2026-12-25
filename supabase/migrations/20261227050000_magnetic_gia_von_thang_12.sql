-- Magnetic Mine Cubes: giá vốn trong lãi lỗ của đơn tạo từ 01/12/2026 đến 31/12/2026 tính 496 đ một chiếc (trước đây lấy giá cả set 25 chiếc).
-- Chỉ mã "Magnetic Mine Cubes" và "G042-0000783" (Shopee). Các tháng trước, sản phẩm khác và mã x2 / x3 / x4 không đổi. Từ 01/01/2027 giá lấy từ Mua hàng như đã cài.
-- Chạy lại nhiều lần không lỗi. Cần chạy trước: 20261227010000_gia_von_tu_mua_hang.sql.
create temp table if not exists _mm (shop_id text, pos_order_id text, code text, qty numeric, cu numeric);
truncate _mm;
insert into _mm
select o.shop_id, o.pos_order_id, i->>'code', coalesce((i->>'quantity')::numeric, 1), (i->>'ucost')::numeric
from public.orders o cross join lateral jsonb_array_elements(case when jsonb_typeof(o.items) = 'array' then o.items else '[]'::jsonb end) i
where o.inserted_at >= timestamptz '2026-12-01 00:00+07' and o.inserted_at < timestamptz '2027-01-01 00:00+07'
  and lower(btrim(i->>'code')) in ('magnetic mine cubes', 'g042-0000783');
create temp table if not exists _mt (cu numeric);
truncate _mt;
insert into _mt select sum(cogs_vnd) from public.orders where inserted_at >= timestamptz '2026-12-01 00:00+07' and inserted_at < timestamptz '2027-01-01 00:00+07';

do $do$
declare s text; a constant text := 'return public.cost_at_2026(p_code, p_name, p_day);';
begin
  s := pg_get_functiondef('public.cost_at(text,text,date)'::regprocedure);
  if position('g042-0000783' in s) = 0 then
    if position(a in s) = 0 then raise exception 'Hàm giá vốn khác bản mong đợi, chưa đổi gì. Gửi thông báo này cho người hỗ trợ.'; end if;
    execute replace(s, a, 'if p_day >= date ''2026-12-01'' and lower(btrim(p_code)) in (''magnetic mine cubes'', ''g042-0000783'') then return 496; end if;' || E'\n  ' || a);
  end if;
end $do$;

-- Tính lại đúng các đơn có sản phẩm này.
update public.orders o set derived_at = null where derived_at is not null and exists (select 1 from _mm m where m.shop_id = o.shop_id and m.pos_order_id = o.pos_order_id and m.cu is distinct from 496);
update public.orders o set synced_at = o.synced_at where derived_at is null and exists (select 1 from _mm m where m.shop_id = o.shop_id and m.pos_order_id = o.pos_order_id);

select * from (
  select 1 as stt, 'Đã sửa: ' || m.code as muc, sum(m.qty) as so_luong, round(sum(m.qty * m.cu)) as gia_von_truoc,
         (select round(sum(coalesce((i->>'quantity')::numeric, 1) * (i->>'ucost')::numeric)) from public.orders o cross join lateral jsonb_array_elements(o.items) i
           where (o.shop_id, o.pos_order_id) in (select x.shop_id, x.pos_order_id from _mm x) and i->>'code' = m.code) as gia_von_sau,
         count(distinct (m.shop_id, m.pos_order_id)) || ' đơn' as ghi_chu
  from _mm m group by m.code
  union all
  select 2, 'Tổng giá vốn mọi sản phẩm, đơn tháng 12/2026', null, round((select cu from _mt)), round(sum(cogs_vnd)), 'chênh lệch phải bằng đúng phần đã sửa ở trên'
  from public.orders where inserted_at >= timestamptz '2026-12-01 00:00+07' and inserted_at < timestamptz '2027-01-01 00:00+07'
  union all
  select 3, 'Chưa sửa: ' || (i->>'code'), coalesce((i->>'quantity')::numeric, 1), round((i->>'ucost')::numeric), round((i->>'ucost')::numeric),
         'mã đơn POS ' || o.pos_order_id || ' · ' || coalesce(s.name, o.shop_id) || ' · ' || to_char(o.inserted_at at time zone 'Asia/Ho_Chi_Minh', 'dd/mm/yyyy') || ' · giá bán ' || coalesce(i->>'price', '?')
  from public.orders o left join public.pos_shops s on s.id = o.shop_id cross join lateral jsonb_array_elements(case when jsonb_typeof(o.items) = 'array' then o.items else '[]'::jsonb end) i
  where o.inserted_at >= timestamptz '2026-12-01 00:00+07' and o.inserted_at < timestamptz '2027-01-01 00:00+07'
    and lower(btrim(i->>'code')) like 'magnetic mine cube%' and lower(btrim(i->>'code')) <> 'magnetic mine cubes'
) t order by stt, muc, ghi_chu;
