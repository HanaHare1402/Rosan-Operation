-- Magnetic Mine Cubes, đơn tạo từ 01/12/2026 đến 31/12/2026: giá vốn 496 đ một chiếc; mã x2 / x3 / x4 là 2 / 3 / 4 chiếc.
-- Thay cho 20261227050000 (đã chạy hay chưa đều được). Tháng trước và sản phẩm khác không đổi. Chạy lại nhiều lần không lỗi.
-- Cần chạy trước: 20261227010000_gia_von_tu_mua_hang.sql.
create temp table if not exists _mm6 (shop_id text, pos_order_id text, code text, qty numeric, cu numeric, moi numeric);
truncate _mm6;
insert into _mm6
select o.shop_id, o.pos_order_id, i->>'code', coalesce((i->>'quantity')::numeric, 1), (i->>'ucost')::numeric,
       496 * coalesce(substring(lower(btrim(i->>'code')) from 'x\s*(\d+)$')::numeric, 1)
from public.orders o cross join lateral jsonb_array_elements(case when jsonb_typeof(o.items) = 'array' then o.items else '[]'::jsonb end) i
where o.inserted_at >= timestamptz '2026-12-01 00:00+07' and o.inserted_at < timestamptz '2027-01-01 00:00+07'
  and lower(btrim(i->>'code')) ~ '^(magnetic mine cubes|g042-0000783)(\s*x\s*\d+)?$';
create temp table if not exists _mt6 (cu numeric);
truncate _mt6;
insert into _mt6 select sum(cogs_vnd) from public.orders where inserted_at >= timestamptz '2026-12-01 00:00+07' and inserted_at < timestamptz '2027-01-01 00:00+07';

do $do$
declare s text; a constant text := 'return public.cost_at_2026(p_code, p_name, p_day);';
begin
  s := pg_get_functiondef('public.cost_at(text,text,date)'::regprocedure);
  if position('496 * coalesce' in s) = 0 then
    s := regexp_replace(s, 'if p_day >= date ''2026-12-01''[^;]*then return 496; end if;\s*', '');  -- bỏ dòng của file trước, nếu có
    if position(a in s) = 0 or position('return 496' in s) > 0 then raise exception 'Hàm giá vốn khác bản mong đợi, chưa đổi gì. Gửi thông báo này cho người hỗ trợ.'; end if;
    execute replace(s, a, $x$if p_day >= date '2026-12-01' and lower(btrim(p_code)) ~ '^(magnetic mine cubes|g042-0000783)(\s*x\s*\d+)?$' then
    return 496 * coalesce(substring(lower(btrim(p_code)) from 'x\s*(\d+)$')::numeric, 1);
  end if;
  $x$ || a);
  end if;
end $do$;

-- Tính lại đúng các đơn có sản phẩm này.
update public.orders o set derived_at = null where derived_at is not null and exists (select 1 from _mm6 m where m.shop_id = o.shop_id and m.pos_order_id = o.pos_order_id and m.cu is distinct from m.moi);
update public.orders o set synced_at = o.synced_at where derived_at is null and exists (select 1 from _mm6 m where m.shop_id = o.shop_id and m.pos_order_id = o.pos_order_id);

select * from (
  select 1 as stt, 'Theo chiếc: ' || m.code as muc, sum(m.qty) as so_luong, round(sum(m.qty * m.cu)) as gia_von_truoc,
         (select round(sum(coalesce((i->>'quantity')::numeric, 1) * (i->>'ucost')::numeric)) from public.orders o cross join lateral jsonb_array_elements(o.items) i
           where (o.shop_id, o.pos_order_id) in (select x.shop_id, x.pos_order_id from _mm6 x) and i->>'code' = m.code) as gia_von_sau,
         count(distinct (m.shop_id, m.pos_order_id)) || ' đơn' as ghi_chu
  from _mm6 m group by m.code
  union all
  select 2, 'Tổng giá vốn mọi sản phẩm, đơn tháng 12/2026', null, round((select cu from _mt6)), round(sum(cogs_vnd)), 'chênh lệch phải bằng đúng tổng chênh lệch các dòng trên'
  from public.orders where inserted_at >= timestamptz '2026-12-01 00:00+07' and inserted_at < timestamptz '2027-01-01 00:00+07'
) t order by stt, muc, ghi_chu;
