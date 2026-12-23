-- Danh sách sản phẩm 60 ngày (kpi_products) bị quá giờ: mỗi lần mở Cài đặt → Nhóm sản phẩm / Chi phí ads / KPI đều đọc lại
-- từng dòng hàng của mọi đơn 60 ngày, và trang tải theo trang 1.000 dòng nên hàm chạy lại nhiều lần (pg_stat_statements:
-- ~1.700 lần × 3-4 giây).
--   * kpi_products_cache: máy chủ tính sẵn danh sách 60 ngày 30 phút / lần (pg_cron), CÙNG công thức cũ (theo tên, bỏ hàng tặng,
--     đếm số đơn). kpi_products(60) đọc bảng này; bảng chưa có / cũ quá 2 giờ / số ngày khác 60 thì tính thẳng như cũ.
--   * Số "Đơn 60 ngày" có thể chậm tối đa 30 phút so với đơn mới nhất (chỉ dùng để sắp xếp / gợi ý tên sản phẩm).
-- Chạy lại nhiều lần không lỗi.

begin;
set local statement_timeout = '3min';

create table if not exists public.kpi_products_cache (
  product_key text primary key,
  name text,
  orders bigint not null,
  built_at timestamptz not null default now()
);
alter table public.kpi_products_cache enable row level security;
revoke all on public.kpi_products_cache from public, anon, authenticated;

create or replace function public.kpi_products_refresh() returns int
language plpgsql security definer set search_path = public set statement_timeout = '3min' as $$
declare n int;
begin
  if auth.uid() is not null and not public.has_role('admin') then raise exception 'Chỉ admin.'; end if;
  delete from public.kpi_products_cache where true;
  insert into public.kpi_products_cache (product_key, name, orders, built_at)
  select lower(btrim(i->>'name')), max(btrim(i->>'name')), count(distinct o.pos_order_id), now()
  from public.orders o cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
  where o.inserted_at >= now() - interval '60 days'
    and coalesce(btrim(i->>'name'), '') <> '' and not coalesce((i->>'bonus')::boolean, false)
  group by 1;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.kpi_products_refresh() from public, anon, authenticated;

create or replace function public.kpi_products(p_days int default 60)
returns table (product_key text, name text, orders bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if (select public.my_role()) is null then return; end if;
  if coalesce(p_days, 60) = 60 and exists (select 1 from public.kpi_products_cache c where c.built_at > now() - interval '2 hours') then
    return query select c.product_key, c.name, c.orders from public.kpi_products_cache c;
    return;
  end if;
  return query
  select lower(btrim(i->>'name')), max(btrim(i->>'name')), count(distinct o.pos_order_id)
  from public.orders o cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
  where o.inserted_at >= now() - make_interval(days => greatest(1, least(p_days, 400)))
    and coalesce(btrim(i->>'name'), '') <> '' and not coalesce((i->>'bonus')::boolean, false)
  group by 1;
end $$;
revoke all on function public.kpi_products(int) from public, anon;
grant execute on function public.kpi_products(int) to authenticated;

select public.kpi_products_refresh();

commit;

-- Lịch tính lại 30 phút / lần (pg_cron). Không có pg_cron thì bỏ qua: hàm tự tính thẳng như cũ khi bảng cũ quá 2 giờ.
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('kpi-products-cache', '*/30 * * * *', 'select public.kpi_products_refresh()');
  else
    raise notice 'Chưa bật pg_cron - danh sách sản phẩm sẽ tính thẳng như cũ khi bảng tính sẵn quá 2 giờ.';
  end if;
end $$;
