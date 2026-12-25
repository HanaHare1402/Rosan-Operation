-- Steel Zip Ties, đơn tạo từ 01/12/2026 đến 31/12/2026: giá vốn 368,81 đ một chiếc (1 set 30 chiếc = 11.064 đ); mã x30 là 30 chiếc.
-- Sửa cả giá tháng 12/2026 trong Giá vốn / Nhập xuất tồn. Tháng trước và sản phẩm khác không đổi. Từ 01/01/2027 giá lấy từ Mua hàng.
-- Chạy lại nhiều lần không lỗi. Cần chạy trước: 20261227060000_magnetic_x2_theo_chiec.sql.

-- Mã bán theo chiếc nhưng file kế toán ghi giá cả set: đơn giá đúng cho từng khoảng ngày của năm 2026.
create table if not exists public.cost_fix (k text primary key, day_from date not null, day_to date not null, price numeric not null);
alter table public.cost_fix enable row level security;
revoke all on public.cost_fix from anon, authenticated;
insert into public.cost_fix (k, day_from, day_to, price)
select k, date '2026-12-01', date '2026-12-31', 368.81 * max(m) from (
  select 'steel zip ties' as k, 1::numeric as m
  union all
  -- mã riêng của từng shop (Shopee): nhận theo tên sản phẩm; một mã có nhiều quy cách khác nhau thì bỏ qua
  select lower(btrim(code)), coalesce(substring(lower(btrim(name)) from 'x\s*(\d+)$')::numeric, 1) from public.pos_products
  where lower(btrim(name)) ~ '^steel zip ties(\s*x\s*\d+)?$' and coalesce(btrim(code), '') <> '' and lower(btrim(code)) !~ '^steel zip ties' and lower(btrim(code)) <> 'ht2322'
) z group by k having count(distinct m) = 1
on conflict (k) do update set day_from = excluded.day_from, day_to = excluded.day_to, price = excluded.price;

create temp table if not exists _zt (shop_id text, pos_order_id text, code text, qty numeric, cu numeric);
truncate _zt;
insert into _zt
select o.shop_id, o.pos_order_id, i->>'code', coalesce((i->>'quantity')::numeric, 1), (i->>'ucost')::numeric
from public.orders o cross join lateral jsonb_array_elements(case when jsonb_typeof(o.items) = 'array' then o.items else '[]'::jsonb end) i
where o.inserted_at >= timestamptz '2026-12-01 00:00+07' and o.inserted_at < timestamptz '2027-01-01 00:00+07'
  and (lower(btrim(i->>'code')) in (select k from public.cost_fix where price % 368.81 = 0)
       or regexp_replace(lower(btrim(i->>'code')), '\s*x\s*\d+$', '') in (select k from public.cost_fix where price % 368.81 = 0));
create temp table if not exists _zs (cu numeric);
truncate _zs;
insert into _zs select sum(cogs_vnd) from public.orders where inserted_at >= timestamptz '2026-12-01 00:00+07' and inserted_at < timestamptz '2027-01-01 00:00+07';

do $do$
declare s text; a constant text := 'return public.cost_at_2026(p_code, p_name, p_day);';
begin
  s := pg_get_functiondef('public.cost_at(text,text,date)'::regprocedure);
  if position('cost_fix' in s) = 0 then
    if position('496 * coalesce' in s) = 0 then raise exception 'Cần chạy file 20261227060000_magnetic_x2_theo_chiec.sql trước, rồi chạy lại file này.'; end if;
    if position(a in s) = 0 or position('declare' in s) > 0 then raise exception 'Hàm giá vốn khác bản mong đợi, chưa đổi gì. Gửi thông báo này cho người hỗ trợ.'; end if;
    execute replace(s, a, $x$if p_day >= date '2026-12-01' then
    -- đúng mã trước, không có thì bỏ đuôi x30 và nhân số chiếc
    return coalesce(
      (select f.price from public.cost_fix f where f.k = lower(btrim(p_code)) and p_day between f.day_from and f.day_to),
      (select f.price * substring(lower(btrim(p_code)) from 'x\s*(\d+)$')::numeric from public.cost_fix f
        where f.k = regexp_replace(lower(btrim(p_code)), '\s*x\s*\d+$', '') and p_day between f.day_from and f.day_to),
      public.cost_at_2026(p_code, p_name, p_day));
  end if;
  $x$ || a);
  end if;
end $do$;

-- Tính lại đúng các đơn có sản phẩm này.
update public.orders o set derived_at = null where derived_at is not null and exists (select 1 from _zt m where m.shop_id = o.shop_id and m.pos_order_id = o.pos_order_id
  and m.cu is distinct from public.cost_at(m.code, null, date '2026-12-15'));
update public.orders o set synced_at = o.synced_at where derived_at is null and exists (select 1 from _zt m where m.shop_id = o.shop_id and m.pos_order_id = o.pos_order_id);

-- Giá tháng 12/2026 trong Giá vốn / Nhập xuất tồn: chỉ mã có trong kho hoặc đã có giá, và chỉ khi đang là giá cả set.
insert into public.cost_monthly (sku_key, month, sku, name, kind, grp, cost_vnd, updated_by_name, updated_at)
select f.k, date '2026-12-01', coalesce(c.sku, s.code, f.k), coalesce(c.name, 'Steel Zip Ties'), coalesce(c.kind, 'Đơn lẻ'), c.grp, f.price, 'Sửa theo chiếc (1 set = 30)', now()
from public.cost_fix f
left join lateral (select sku, name, kind, grp from public.cost_monthly c where c.sku_key = f.k order by month desc limit 1) c on true
left join lateral (select max(code) as code from (select code from public.stock_counts where product_key = f.k union all select code from public.stock_moves where product_key = f.k) q) s on true
where f.price = 368.81 and (c.sku is not null or s.code is not null)
on conflict (sku_key, month) do update set cost_vnd = excluded.cost_vnd, updated_by_name = excluded.updated_by_name, updated_at = now() where cost_monthly.cost_vnd > 5000;
notify pgrst, 'reload schema';

select * from (
  select 1 as stt, 'Theo chiếc: ' || m.code as muc, sum(m.qty) as so_luong, round(sum(m.qty * m.cu)) as gia_von_truoc,
         (select round(sum(coalesce((i->>'quantity')::numeric, 1) * (i->>'ucost')::numeric)) from public.orders o cross join lateral jsonb_array_elements(o.items) i
           where (o.shop_id, o.pos_order_id) in (select x.shop_id, x.pos_order_id from _zt x) and i->>'code' = m.code) as gia_von_sau,
         count(distinct (m.shop_id, m.pos_order_id)) || ' đơn' as ghi_chu
  from _zt m group by m.code
  union all
  select 2, 'Tổng giá vốn mọi sản phẩm, đơn tháng 12/2026', null, round((select cu from _zs)), round(sum(cogs_vnd)), 'chênh lệch phải bằng đúng tổng chênh lệch các dòng trên'
  from public.orders where inserted_at >= timestamptz '2026-12-01 00:00+07' and inserted_at < timestamptz '2027-01-01 00:00+07'
  union all
  select 3, 'Chưa sửa (đi chung combo): ' || (i->>'code'), sum(coalesce((i->>'quantity')::numeric, 1)), round(sum(coalesce((i->>'quantity')::numeric, 1) * (i->>'ucost')::numeric)), null, count(*) || ' dòng'
  from public.orders o cross join lateral jsonb_array_elements(case when jsonb_typeof(o.items) = 'array' then o.items else '[]'::jsonb end) i
  where o.inserted_at >= timestamptz '2026-12-01 00:00+07' and o.inserted_at < timestamptz '2027-01-01 00:00+07' and i->>'code' ilike '%steel zip tie%'
    and not exists (select 1 from _zt x where x.code = i->>'code') group by i->>'code'
  union all
  select 4, 'Tồn mốc kiểm kho: ' || s.code, s.qty, null, null, w.name || ' · ' || to_char(s.as_of, 'dd/mm/yyyy') || ' · giá 12/2026 trong kho ' || coalesce((select c.cost_vnd::text from public.cost_monthly c where c.sku_key = s.product_key and c.month = date '2026-12-01'), '(chưa có)') || ' đ'
  from public.stock_counts s join public.warehouses w on w.id = s.wh_id
  where s.product_key in (select k from public.cost_fix where price = 368.81) and s.as_of = (select max(as_of) from public.stock_counts c where c.wh_id = s.wh_id)
) t order by stt, muc, ghi_chu;
