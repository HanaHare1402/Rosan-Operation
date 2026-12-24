-- "Giá vốn sản phẩm đang bán" (admin_cost_overview) quá giờ: mỗi lần mở Cài đặt → Giá vốn, Báo cáo → Giá vốn, Kho hàng đều đọc
-- lại từng dòng hàng của mọi đơn 30 ngày.
--   * cost_sold_cache: danh sách mã đã bán 30 ngày + số lượng, CÙNG công thức cũ, tính sẵn 1 giờ / lần và chỉ khi có đơn mới đồng bộ.
--   * Giá vốn, mã gán tay, lần nhập gần nhất vẫn tra trực tiếp: sửa giá là thấy ngay. Chỉ cột "Đã bán 30 ngày" chậm tối đa ~1 giờ.
--   * Bảng tính sẵn chưa có / cũ quá 1 ngày thì tính thẳng như cũ.
-- Chỉ thay đúng đoạn đọc đơn trên bản đang chạy của admin_cost_overview; khác dự kiến thì huỷ. Chạy lại nhiều lần không lỗi.

begin;
set local statement_timeout = '3min';

create table if not exists public.cost_sold_cache (k text primary key, code text, name text, q numeric);
create table if not exists public.cost_sold_meta (id int primary key default 1 check (id = 1), built_at timestamptz, checked_at timestamptz);
insert into public.cost_sold_meta (id) values (1) on conflict do nothing;
alter table public.cost_sold_cache enable row level security;
alter table public.cost_sold_meta enable row level security;
revoke all on public.cost_sold_cache, public.cost_sold_meta from public, anon, authenticated;

-- Tính thẳng từ đơn (công thức gốc).
create or replace function public.cost_sold_live() returns table (k text, code text, name text, q numeric)
language sql stable security definer set search_path = public as $$
  select lower(i->>'code'), max(i->>'code'), max(i->>'name'), sum(coalesce((i->>'quantity')::numeric, 1))
  from public.orders o cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
  where o.inserted_at >= now() - interval '30 days' and coalesce(i->>'code', '') <> ''
  group by 1
$$;

create or replace function public.cost_sold_30d() returns table (k text, code text, name text, q numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if exists (select 1 from public.cost_sold_meta m where m.id = 1 and m.checked_at > now() - interval '1 day') then
    return query select c.k, c.code, c.name, c.q from public.cost_sold_cache c;
  else
    return query select l.k, l.code, l.name, l.q from public.cost_sold_live() l;
  end if;
end $$;

create or replace function public.cost_sold_refresh(p_force boolean default false) returns text
language plpgsql security definer set search_path = public set statement_timeout = '3min' as $$
declare last timestamptz; n int; t0 timestamptz := clock_timestamp();
begin
  if not pg_try_advisory_xact_lock(hashtext('cost_sold_refresh')) then return 'Đang có lượt khác chạy'; end if;
  select built_at into last from public.cost_sold_meta where id = 1;
  -- Không có đơn mới: bỏ qua, trừ khi đã quá 6 giờ (đơn cũ rơi khỏi khoảng 30 ngày).
  if not p_force and last > now() - interval '6 hours' and not exists (
       select 1 from public.sync_runs r where coalesce(r.finished_at, r.started_at) > last and (r.finished_at is null or r.orders > 0)) then
    update public.cost_sold_meta set checked_at = t0 where id = 1;
    return 'Không có đơn mới';
  end if;
  delete from public.cost_sold_cache where true;
  insert into public.cost_sold_cache (k, code, name, q) select l.k, l.code, l.name, l.q from public.cost_sold_live() l;
  get diagnostics n = row_count;
  update public.cost_sold_meta set built_at = t0, checked_at = t0 where id = 1;
  return n || ' mã đã bán 30 ngày';
end $$;
revoke all on function public.cost_sold_live(), public.cost_sold_30d(), public.cost_sold_refresh(boolean) from public, anon, authenticated;

do $$
declare d text; a text := $r$    select lower(i->>'code') k, max(i->>'code') code, max(i->>'name') name, sum(coalesce((i->>'quantity')::numeric, 1)) q
    from public.orders o cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
    where o.inserted_at >= now() - interval '30 days' and coalesce(i->>'code', '') <> ''
    group by 1$r$;
begin
  d := pg_get_functiondef('public.admin_cost_overview()'::regprocedure);
  if position('cost_sold_30d' in d) > 0 then raise notice 'admin_cost_overview đã sửa trước đó - bỏ qua'; return; end if;
  if position(a in d) = 0 then
    raise exception 'Hàm admin_cost_overview trên database khác bản dự kiến - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
  end if;
  execute replace(d, a, '    select c.k, c.code, c.name, c.q from public.cost_sold_30d() c');
end $$;

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('cost-sold-cache', '20 * * * *', 'select public.cost_sold_refresh()');
  else raise notice 'Chưa bật pg_cron: quá 1 ngày sẽ tính thẳng như cũ.'; end if;
end $$;

commit;
notify pgrst, 'reload schema';

select public.cost_sold_refresh(true) as ket_qua;
