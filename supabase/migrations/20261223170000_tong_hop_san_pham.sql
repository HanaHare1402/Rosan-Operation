-- Tăng tốc Tổng quan / Sản phẩm / KPI: tổng hợp sẵn theo ngày cho bảng sản phẩm và doanh thu theo page.
--
-- Vì sao chậm: hai phần "Sản phẩm bán chạy" (dash_products) và "chia tiền quảng cáo theo page" (ad_spend_alloc, dùng trong KPI /
-- Kết quả kinh doanh / Theo dõi theo ngày) mỗi lần mở đều đọc lại TỪNG ĐƠN trong kỳ. Bảng đơn trên Supabase rất nặng (có cả dữ liệu
-- gốc của POS), nên mỗi lần mở tốn nhiều lượt đọc ổ đĩa (đây là cái làm cạn "Disk IO Budget").
--
-- Cách làm (giống hệt cách đã làm cho số đơn - order_daily):
--   * product_daily: mỗi dòng = tổng các dòng hàng cùng ngày × cửa hàng × dự án × team × nhân sự × kênh × thị trường × trạng thái × mã.
--   * page_daily: doanh thu theo ngày × cửa hàng × page × sản phẩm chính (để chia tiền quảng cáo chạy theo page).
--   * Tiền lưu theo tiền gốc của đơn, nhân tỷ giá lúc xem (như cũ).
--   * Ngày nào có đơn vừa thêm / sửa / xoá (order_daily_dirty) thì báo cáo TÍNH THẲNG TỪ ĐƠN cho ngày đó, nên số luôn đúng ngay,
--     kể cả đơn đã đồng bộ trước đó rồi mới đổi trạng thái. Sau mỗi lần đồng bộ POS, order_daily_refresh tổng hợp lại ngày đó.
--   * Ngày chưa kịp tổng hợp lần đầu (product_daily_dirty) cũng tính thẳng từ đơn như trước - không bao giờ hiện số cũ.
--   * Đơn đổi dòng hàng / ngày tạo / page (trước đây không đánh dấu) nay cũng đánh dấu để tổng hợp lại.
--
-- File này tổng hợp ngay 70 ngày gần nhất; ngày cũ hơn được tổng hợp dần sau mỗi lần đồng bộ (vài phút / lần).
-- Tự kiểm tra cuối file: so cách tính mới với cách tính cũ trên 70 ngày gần nhất; lệch dù 1 dòng thì huỷ cả file (không thay đổi gì).
-- Chạy sau 20261223160000_doi_soat_cod.sql. Chạy lại nhiều lần không lỗi.
-- LƯU Ý: đã chạy 20261223190000_ton_kho_nhanh.sql thì KHÔNG chạy lại file này (file sau đã cập nhật tiếp hai hàm tổng hợp);
-- nếu lỡ chạy lại thì chạy lại luôn 20261223190000_ton_kho_nhanh.sql.

begin;
set local statement_timeout = '15min';

-- ---------- 1. Bảng tổng hợp ----------
create table if not exists public.product_daily (
  day date not null,
  shop_id text not null,
  project_id text,
  team_id text,
  staff_id text,
  channel_id text,
  market_id text,
  status int,
  code text not null,
  name text,
  n bigint not null,      -- số đơn có mã này (đếm 1 lần mỗi đơn)
  qty numeric not null,
  rev numeric not null,   -- phần doanh số của dòng, tiền gốc
  cost numeric not null,  -- số lượng × đơn giá vốn (VNĐ)
  ucost numeric           -- đơn giá vốn lớn nhất
);
create index if not exists product_daily_day on public.product_daily (day);
create index if not exists product_daily_shop_day on public.product_daily (shop_id, day);
alter table public.product_daily enable row level security;
revoke all on public.product_daily from public, anon, authenticated;

create table if not exists public.page_daily (
  day date not null,
  shop_id text not null,
  page text not null,     -- lower(btrim(page_name))
  pk text not null,       -- lower(sản phẩm chính)
  pname text,
  rev numeric not null    -- COD (không có thì giá trị đơn) + phí sàn, tiền gốc; không tính đơn huỷ / đã xoá
);
create index if not exists page_daily_day on public.page_daily (day);
create index if not exists page_daily_shop_day on public.page_daily (shop_id, day);
alter table public.page_daily enable row level security;
revoke all on public.page_daily from public, anon, authenticated;

-- (ngày, cửa hàng) chưa tổng hợp lần đầu vào hai bảng trên.
create table if not exists public.product_daily_dirty (
  day date not null,
  shop_id text not null,
  primary key (day, shop_id)
);
alter table public.product_daily_dirty enable row level security;
revoke all on public.product_daily_dirty from public, anon, authenticated;

-- Kế toán viên không đọc / ghi các bảng này (như order_daily).
do $$ declare t text; begin
  foreach t in array array['product_daily', 'page_daily', 'product_daily_dirty'] loop
    execute format('drop policy if exists %I on public.%I', t || '_no_ktv', t);
    execute format('create policy %I on public.%I as restrictive for all to authenticated using (not (select public.has_role(''ke_toan_vien''))) with check (not (select public.has_role(''ke_toan_vien'')))', t || '_no_ktv', t);
  end loop;
end $$;

-- ---------- 2. Cách tổng hợp (một cửa hàng, khoảng ngày [p_d1, p_d2)) ----------
create or replace function public.product_daily_agg(p_d1 date, p_d2 date, p_shop text)
returns setof public.product_daily
language sql stable as $$  -- không đặt search_path để Postgres gộp được vào câu hỏi của báo cáo (tên bảng đã ghi đủ public.)
  select o.local_day, o.shop_id, o.project_id, o.team_id, o.staff_id, o.channel_id, o.market_id, o.status,
         l.code, max(l.name), count(*) filter (where l.first_of_code), sum(l.qty), sum(l.rev),
         sum(l.qty * coalesce(l.ucost, 0)), max(l.ucost)
  from public.orders o
  join public.order_lines l on l.shop_id = o.shop_id and l.pos_order_id = o.pos_order_id
  where o.local_day >= p_d1 and o.local_day < p_d2
    and coalesce(o.status, 0) <> 7
    and o.shop_id = p_shop
  group by 1, 2, 3, 4, 5, 6, 7, 8, 9
$$;
revoke all on function public.product_daily_agg(date, date, text) from public, anon, authenticated;

create or replace function public.page_daily_agg(p_d1 date, p_d2 date, p_shop text)
returns setof public.page_daily
language sql stable as $$
  select o.local_day, o.shop_id, lower(btrim(o.page_name)),
         lower(coalesce(o.main_name, '(không rõ sản phẩm)')), max(coalesce(o.main_name, '(không rõ sản phẩm)')),
         sum(coalesce(o.cod, o.total_price, 0) + coalesce(o.platform_fee, 0))
  from public.orders o
  where o.local_day >= p_d1 and o.local_day < p_d2
    and coalesce(o.status, 0) not in (6, 7)
    and o.page_name is not null
    and o.shop_id = p_shop
  group by 1, 2, 3, 4
$$;
revoke all on function public.page_daily_agg(date, date, text) from public, anon, authenticated;

-- (ngày, cửa hàng) phải tính thẳng từ đơn: vừa đổi, hoặc chưa tổng hợp lần đầu.
create or replace function public.product_daily_live(p_d1 date, p_d2 date)
returns table (day date, shop_id text)
language sql stable as $$
  select d.day, d.shop_id from public.order_daily_dirty d where d.day >= p_d1 and d.day < p_d2
  union
  select d.day, d.shop_id from public.product_daily_dirty d where d.day >= p_d1 and d.day < p_d2
$$;
revoke all on function public.product_daily_live(date, date) from public, anon, authenticated;

create or replace function public.product_facts(p_d1 date, p_d2 date)
returns setof public.product_daily
language sql stable as $$
  select r.* from public.product_daily r
  where r.day >= p_d1 and r.day < p_d2
    and not exists (select 1 from public.order_daily_dirty d where d.day = r.day and d.shop_id = r.shop_id)
    and not exists (select 1 from public.product_daily_dirty d where d.day = r.day and d.shop_id = r.shop_id)
  union all
  select a.* from public.product_daily_live(p_d1, p_d2) d
  cross join lateral public.product_daily_agg(d.day, d.day + 1, d.shop_id) a
$$;
revoke all on function public.product_facts(date, date) from public, anon, authenticated;

create or replace function public.page_facts(p_d1 date, p_d2 date)
returns setof public.page_daily
language sql stable as $$
  select r.* from public.page_daily r
  where r.day >= p_d1 and r.day < p_d2
    and not exists (select 1 from public.order_daily_dirty d where d.day = r.day and d.shop_id = r.shop_id)
    and not exists (select 1 from public.product_daily_dirty d where d.day = r.day and d.shop_id = r.shop_id)
  union all
  select a.* from public.product_daily_live(p_d1, p_d2) d
  cross join lateral public.page_daily_agg(d.day, d.day + 1, d.shop_id) a
$$;
revoke all on function public.page_facts(date, date) from public, anon, authenticated;

-- ---------- 3. Đánh dấu thêm: đổi dòng hàng / ngày tạo / page cũng phải tổng hợp lại ----------
-- Giữ nguyên mọi điều kiện cũ; chỉ thêm items, inserted_at, page_name.
create or replace function public.order_daily_mark() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into public.order_daily_dirty (day, shop_id)
    select distinct n.local_day, n.shop_id from new_rows n where n.local_day is not null
    order by 1, 2   -- luôn khoá theo cùng một thứ tự: hai lần ghi song song không chặn chéo nhau
    on conflict (day, shop_id) do update set seq = nextval('public.order_daily_seq');
  elsif tg_op = 'DELETE' then
    insert into public.order_daily_dirty (day, shop_id)
    select distinct o.local_day, o.shop_id from old_rows o where o.local_day is not null
    order by 1, 2
    on conflict (day, shop_id) do update set seq = nextval('public.order_daily_seq');
  else
    insert into public.order_daily_dirty (day, shop_id)
    select distinct x.day, x.shop_id from (
      select n.local_day as day, n.shop_id, o.local_day as oday, o.shop_id as oshop
      from new_rows n join old_rows o on o.shop_id = n.shop_id and o.pos_order_id = n.pos_order_id
      where (n.local_day, n.shop_id, n.project_id, n.team_id, n.staff_id, n.marketer_name, n.seller_name, n.channel_id,
             n.market_id, n.status, n.main_pk, n.main_name, n.cod, n.total_price, n.platform_fee, n.cogs_vnd, n.cogs_missing,
             n.inserted_at, n.page_name)
            is distinct from
            (o.local_day, o.shop_id, o.project_id, o.team_id, o.staff_id, o.marketer_name, o.seller_name, o.channel_id,
             o.market_id, o.status, o.main_pk, o.main_name, o.cod, o.total_price, o.platform_fee, o.cogs_vnd, o.cogs_missing,
             o.inserted_at, o.page_name)
         or n.items is distinct from o.items
    ) c cross join lateral (values (c.day, c.shop_id), (c.oday, c.oshop)) x(day, shop_id)
    where x.day is not null
    order by 1, 2
    on conflict (day, shop_id) do update set seq = nextval('public.order_daily_seq');
  end if;
  return null;
end $$;
revoke all on function public.order_daily_mark() from public, anon, authenticated;

-- ---------- 4. Tổng hợp lại: số đơn + sản phẩm + page cùng một lượt ----------
-- Lượt 1: các (ngày, cửa hàng) vừa đổi (như cũ, làm luôn cả hai bảng mới).
-- Lượt 2: nếu còn thời gian, tổng hợp lần đầu các ngày cũ chưa có trong hai bảng mới.
-- Khoá dòng đánh dấu khi đang làm: đơn đổi trong lúc đó sẽ đánh dấu lại sau, không bị sót.
create or replace function public.order_daily_refresh(p_ms int default 3000, p_since date default null)
returns table (done int, remaining bigint)
language plpgsql security definer set search_path = public as $$
declare r record; k int := 0; t0 timestamptz := clock_timestamp(); lim interval := make_interval(secs => greatest(p_ms, 200) / 1000.0);
begin
  if auth.uid() is not null and not public.has_role('admin', 'quan_ly', 'ke_toan') then
    raise exception 'Không có quyền' using errcode = '42501';
  end if;
  for r in
    select d.day, d.shop_id, d.seq from public.order_daily_dirty d
    where p_since is null or d.day >= p_since
    order by d.day desc
    for update skip locked
  loop
    delete from public.order_daily where day = r.day and shop_id = r.shop_id;
    insert into public.order_daily select * from public.order_daily_agg(r.day, r.day + 1, r.shop_id);
    delete from public.product_daily where day = r.day and shop_id = r.shop_id;
    insert into public.product_daily select * from public.product_daily_agg(r.day, r.day + 1, r.shop_id);
    delete from public.page_daily where day = r.day and shop_id = r.shop_id;
    insert into public.page_daily select * from public.page_daily_agg(r.day, r.day + 1, r.shop_id);
    delete from public.product_daily_dirty where day = r.day and shop_id = r.shop_id;
    delete from public.order_daily_dirty where day = r.day and shop_id = r.shop_id and seq = r.seq;
    k := k + 1;
    exit when clock_timestamp() - t0 > lim;
  end loop;
  if clock_timestamp() - t0 <= lim then
    for r in
      select d.day, d.shop_id from public.product_daily_dirty d
      where p_since is null or d.day >= p_since
      order by d.day desc
      for update skip locked
    loop
      delete from public.product_daily where day = r.day and shop_id = r.shop_id;
      insert into public.product_daily select * from public.product_daily_agg(r.day, r.day + 1, r.shop_id);
      delete from public.page_daily where day = r.day and shop_id = r.shop_id;
      insert into public.page_daily select * from public.page_daily_agg(r.day, r.day + 1, r.shop_id);
      delete from public.product_daily_dirty where day = r.day and shop_id = r.shop_id;
      k := k + 1;
      exit when clock_timestamp() - t0 > lim;
    end loop;
  end if;
  return query select k, (select count(*) from public.order_daily_dirty) + (select count(*) from public.product_daily_dirty);
end $$;
revoke all on function public.order_daily_refresh(int, date) from public, anon;
grant execute on function public.order_daily_refresh(int, date) to authenticated, service_role;

-- ---------- 5. Giữ lại cách tính cũ (tạm, trong phiên này) để tự kiểm tra ----------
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

-- ---------- 6. Báo cáo đọc bảng tổng hợp ----------
-- Chia tiền quảng cáo chạy theo page (shop:...) cho từng sản phẩm theo doanh thu của page trong ngày - công thức giữ nguyên.
create or replace function public.ad_spend_alloc(p_d1 date, p_d2 date)
returns table (day date, staff_id text, product_key text, product_name text, channel_id text, usd numeric)
language sql stable as $$  -- không đặt search_path để Postgres gộp được vào câu hỏi của báo cáo (tên bảng đã ghi đủ public.)
  with a as (
    select x.day, x.staff_id, x.product_key, x.product_name, x.channel_id, x.usd
    from public.ad_spend x where x.day >= p_d1 and x.day < p_d2
  ),
  sh as (select a.*, substr(a.product_key, 6) as shop from a where a.product_key like 'shop:%'),
  o as (
    select f.day as d, f.page as shop, f.pk, max(f.pname) as pname, sum(f.rev) as rev,
           sum(sum(f.rev)) over (partition by f.day, f.page) as t   -- tổng của (ngày, page)
    from public.page_facts(p_d1, p_d2) f
    where f.page in (select distinct sh.shop from sh)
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
revoke all on function public.ad_spend_alloc(date, date) from public, anon, authenticated;

-- Bảng sản phẩm: cùng cột, cùng quyền xem, cùng công thức; chỉ đổi nguồn đọc.
create or replace function public.dash_products(p_from timestamptz, p_to timestamptz, p_project text default null, p_market text default null, p_channel text default null)
returns table (code text, name text, team_id text, staff_id text, st_group text, orders bigint, qty numeric, revenue_vnd numeric, cogs_vnd numeric, unit_cost_vnd numeric)
language plpgsql stable security definer set search_path = public set work_mem = '32MB' set plan_cache_mode = force_custom_plan as $$
#variable_conflict use_column
begin
  return query
  with sc as (select * from public.my_scope() limit 1)
  select f.code, max(f.name), f.team_id, f.staff_id,
         case when f.status in (3,16) then 'ok' when f.status in (4,5,15) then 'ret' when f.status = 2 then 'ship'
              when f.status = 6 then 'cancel' else 'new' end,
         sum(f.n)::bigint, sum(f.qty), sum(f.rev * coalesce(m.rate_vnd, 1)),
         case when (select public.sees_cost()) then sum(f.cost) end,
         case when (select public.sees_cost()) then max(f.ucost) end
  from public.product_facts((p_from at time zone 'Asia/Ho_Chi_Minh')::date, (p_to at time zone 'Asia/Ho_Chi_Minh')::date) f
  left join public.markets m on m.id = f.market_id
  cross join sc
  where (p_project is null or f.project_id = p_project)
    and (p_market is null or f.market_id = any(string_to_array(p_market, ',')))
    and (p_channel is null or f.channel_id = any(string_to_array(p_channel, ',')) or ('__none' = any(string_to_array(p_channel, ',')) and f.channel_id is null))
    and case sc.scope   -- giống hệt quyền xem đơn (orders_select)
          when 'all' then true
          when 'project' then array[f.project_id] <@ sc.project_ids
          when 'team' then f.team_id = sc.team_id
          when 'self' then f.staff_id = sc.staff_id
          else false
        end
  group by 1, 3, 4, 5;
end $$;
revoke all on function public.dash_products(timestamptz, timestamptz, text, text, text) from public, anon;
grant execute on function public.dash_products(timestamptz, timestamptz, text, text, text) to authenticated, service_role;

-- ---------- 7. Tổng hợp ngay 70 ngày gần nhất; ngày cũ hơn để chạy dần ----------
create temp table _pd_pairs on commit drop as
select distinct local_day as day, shop_id from public.orders where local_day is not null;

-- Ngày đã có trong hai bảng mới (chạy lại file): giữ nguyên, chỉ thêm ngày còn thiếu.
insert into public.product_daily_dirty (day, shop_id)
select p.day, p.shop_id from _pd_pairs p
where not exists (select 1 from public.product_daily x where x.day = p.day and x.shop_id = p.shop_id)
on conflict (day, shop_id) do nothing;

create temp table _pd_now on commit drop as
select d.day, d.shop_id from public.product_daily_dirty d where d.day >= current_date - 70;

delete from public.product_daily x using _pd_now n where x.day = n.day and x.shop_id = n.shop_id;
delete from public.page_daily x using _pd_now n where x.day = n.day and x.shop_id = n.shop_id;
insert into public.product_daily
select a.* from (select shop_id, min(day) d1, max(day) + 1 d2 from _pd_now group by shop_id) s
cross join lateral public.product_daily_agg(s.d1, s.d2, s.shop_id) a
where exists (select 1 from _pd_now n where n.day = a.day and n.shop_id = a.shop_id);
insert into public.page_daily
select a.* from (select shop_id, min(day) d1, max(day) + 1 d2 from _pd_now group by shop_id) s
cross join lateral public.page_daily_agg(s.d1, s.d2, s.shop_id) a
where exists (select 1 from _pd_now n where n.day = a.day and n.shop_id = a.shop_id);
delete from public.product_daily_dirty d using _pd_now n where d.day = n.day and d.shop_id = n.shop_id;

analyze public.product_daily;
analyze public.page_daily;
analyze public.product_daily_dirty;

-- ---------- 8. Tự kiểm tra trên 70 ngày gần nhất: lệch dù 1 dòng thì huỷ cả file ----------
do $$
declare d1 date := current_date - 70; d2 date := current_date + 1; bad bigint;
begin
  -- Bảng sản phẩm: cách cũ (đọc thẳng đơn × dòng hàng) và cách mới, theo mã × team × nhân sự × trạng thái × dự án × kênh × thị trường.
  select count(*) into bad from (
    (select l.code, max(l.name) nm, o.team_id, o.staff_id, o.status, o.project_id, o.channel_id, o.market_id,
            count(*) filter (where l.first_of_code) n, sum(l.qty) q, sum(l.rev) r, sum(l.qty * coalesce(l.ucost, 0)) c, max(l.ucost) u
     from public.orders o join public.order_lines l on l.shop_id = o.shop_id and l.pos_order_id = o.pos_order_id
     where o.local_day >= d1 and o.local_day < d2 and coalesce(o.status, 0) <> 7
     group by 1, 3, 4, 5, 6, 7, 8
     except
     select f.code, max(f.name), f.team_id, f.staff_id, f.status, f.project_id, f.channel_id, f.market_id,
            sum(f.n), sum(f.qty), sum(f.rev), sum(f.cost), max(f.ucost)
     from public.product_facts(d1, d2) f group by 1, 3, 4, 5, 6, 7, 8)
    union all
    (select f.code, max(f.name), f.team_id, f.staff_id, f.status, f.project_id, f.channel_id, f.market_id,
            sum(f.n), sum(f.qty), sum(f.rev), sum(f.cost), max(f.ucost)
     from public.product_facts(d1, d2) f group by 1, 3, 4, 5, 6, 7, 8
     except
     select l.code, max(l.name), o.team_id, o.staff_id, o.status, o.project_id, o.channel_id, o.market_id,
            count(*) filter (where l.first_of_code), sum(l.qty), sum(l.rev), sum(l.qty * coalesce(l.ucost, 0)), max(l.ucost)
     from public.orders o join public.order_lines l on l.shop_id = o.shop_id and l.pos_order_id = o.pos_order_id
     where o.local_day >= d1 and o.local_day < d2 and coalesce(o.status, 0) <> 7
     group by 1, 3, 4, 5, 6, 7, 8)
  ) x;
  if bad > 0 then
    raise exception 'Tự kiểm tra bảng sản phẩm: lệch % dòng so với cách tính cũ - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.', bad;
  end if;

  -- Chia tiền quảng cáo theo page: cách cũ và cách mới (làm tròn 6 chữ số sau dấu phẩy cho phép chia).
  select count(*) into bad from (
    (select day, staff_id, product_key, product_name, channel_id, round(sum(usd), 6) from pg_temp.ad_spend_alloc_v1(d1, d2) group by 1, 2, 3, 4, 5
     except
     select day, staff_id, product_key, product_name, channel_id, round(sum(usd), 6) from public.ad_spend_alloc(d1, d2) group by 1, 2, 3, 4, 5)
    union all
    (select day, staff_id, product_key, product_name, channel_id, round(sum(usd), 6) from public.ad_spend_alloc(d1, d2) group by 1, 2, 3, 4, 5
     except
     select day, staff_id, product_key, product_name, channel_id, round(sum(usd), 6) from pg_temp.ad_spend_alloc_v1(d1, d2) group by 1, 2, 3, 4, 5)
  ) x;
  if bad > 0 then
    raise exception 'Tự kiểm tra chia tiền quảng cáo theo page: lệch % dòng so với cách tính cũ - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.', bad;
  end if;
end $$;

commit;
