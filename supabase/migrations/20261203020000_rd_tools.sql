-- Công cụ cho R&D: số liệu sản phẩm theo ngày / tuần / kênh / thị trường, sản phẩm mới, ngách hàng, vai trò nhân viên R&D.
--   * product_stats(): như kpi_report nhưng gộp theo sản phẩm × (ngày | tuần | kênh | thị trường | cả kỳ).
--     Chỉ đơn đã gửi hàng trở đi (như doanh số gửi đi); chi phí ads theo ngày / kênh (thị trường: không có ads).
--   * product_first_seen(): ngày có đơn đầu tiên của từng sản phẩm (để xem sản phẩm mới test).
--   * product_names.niche: ngách hàng của sản phẩm (sửa ở Quản trị → Nhóm sản phẩm); tên tiếng Việt không còn bắt buộc.
--   * Vai trò "rd" (nhân viên R&D): xem Sản phẩm (cả giá vốn), KPI R&D chỉ của chính mình.
-- Lệnh "commit" sau khi thêm vai trò là bắt buộc (Postgres chỉ dùng được giá trị mới sau khi chốt).
-- Chạy sau 20261203010000_truong_rd_role.sql. Chạy lại nhiều lần không lỗi.

alter type public.app_role add value if not exists 'rd';
commit;

begin;
set local statement_timeout = '2min';

-- ---------- ngách hàng ----------
create table if not exists public.product_names (
  product_key text primary key,
  name_vi text,
  updated_by uuid default auth.uid(),
  updated_at timestamptz not null default now()
);
alter table public.product_names add column if not exists niche text;
alter table public.product_names alter column name_vi drop not null;
alter table public.product_names enable row level security;
grant select, insert, update, delete on public.product_names to authenticated;
drop policy if exists product_names_read on public.product_names;
create policy product_names_read on public.product_names for select to authenticated using ((select public.my_role()) is not null);
drop policy if exists product_names_write on public.product_names;
create policy product_names_write on public.product_names for all to authenticated
  using ((select public.has_role('admin','quan_ly','ke_toan','truong_rd'))) with check ((select public.has_role('admin','quan_ly','ke_toan','truong_rd')));

-- ---------- nhân viên R&D xem giá vốn ----------
create or replace function public.sees_cost() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role::text from public.profiles where id = auth.uid()) in ('admin','quan_ly','ke_toan','lanh_dao','truong_rd','rd'), false)
$$;
revoke all on function public.sees_cost() from public, anon;
grant execute on function public.sees_cost() to authenticated;

-- ---------- số liệu sản phẩm theo ngày / tuần / kênh / thị trường ----------
create or replace function public.product_stats(p_from timestamptz, p_to timestamptz, p_group text default 'all',
  p_project text default null, p_market text default null, p_channel text default null, p_pk text default null)
returns table (k text, product_key text, product text, orders bigint, sent numeric, ret numeric, ok numeric,
               cogs numeric, cogs_missing bigint, ship_rate numeric, ad_usd numeric, ok_n bigint, ret_n bigint, platform_fee numeric)
language plpgsql stable security definer set search_path = public set plan_cache_mode = force_custom_plan as $$
#variable_conflict use_column
declare d1 date := (p_from at time zone 'Asia/Ho_Chi_Minh')::date; d2 date := (p_to at time zone 'Asia/Ho_Chi_Minh')::date;
begin
  if (select public.my_role()) is null then return; end if;
  if coalesce(p_group, '') not in ('all', 'day', 'week', 'channel', 'market') then
    raise exception 'Cách gộp không hợp lệ: % (all, day, week, channel, market)', p_group;
  end if;
  return query
  with sc as (select * from public.my_scope() limit 1),
  o as (
    select case p_group when 'day' then f.day::text when 'week' then date_trunc('week', f.day)::date::text
                        when 'channel' then coalesce(f.channel_id, '') when 'market' then coalesce(f.market_id, '') else '' end as k,
           lower(coalesce(f.pname, '(không rõ sản phẩm)')) as pk, coalesce(f.pname, '(không rõ sản phẩm)') as name,
           f.status, f.n, coalesce(m.rate_vnd, 1) as rate,
           f.rev * coalesce(m.rate_vnd, 1) as rv, f.fee * coalesce(m.rate_vnd, 1) as fv, f.cogs, f.miss0
    from public.order_facts(d1, d2) f
    left join public.markets m on m.id = f.market_id
    , sc
    where coalesce(f.status, 0) in (2, 3, 4, 5, 15, 16)
      and (p_pk is null or lower(coalesce(f.pname, '(không rõ sản phẩm)')) = p_pk)
      and (p_project is null or f.project_id = p_project)
      and (p_market is null or f.market_id = any(string_to_array(p_market, ',')))
      and (p_channel is null or f.channel_id = any(string_to_array(p_channel, ',')) or ('__none' = any(string_to_array(p_channel, ',')) and f.channel_id is null))
      and (sc.scope = 'all'
           or (sc.scope = 'project' and f.project_id = any(sc.project_ids))
           or (sc.scope = 'team' and f.team_id = sc.team_id)
           or (sc.scope = 'self' and f.staff_id = sc.staff_id))
  ),
  ol as (
    select o.k, o.pk, max(o.name) as product, sum(o.n)::bigint as orders, sum(o.rv) as sent,
           sum(o.rv) filter (where o.status in (4, 5, 15)) as ret,
           sum(o.rv) filter (where o.status in (3, 16)) as ok,
           sum(o.cogs) filter (where o.status in (3, 16)) as cogs,
           (sum(o.miss0) filter (where o.status in (3, 16)))::bigint as cm,
           sum(o.n * o.rate) as sr,
           (sum(o.n) filter (where o.status in (3, 16)))::bigint as okn,
           (sum(o.n) filter (where o.status in (4, 5, 15)))::bigint as retn,
           sum(o.fv) filter (where o.status in (3, 16)) as fee
    from o group by 1, 2
  ),
  a as (
    select case p_group when 'day' then x.day::text when 'week' then date_trunc('week', x.day)::date::text
                        when 'channel' then coalesce(x.channel_id, '') else '' end as k,
           x.product_key as pk, max(x.product_name) as product, sum(x.usd) as usd
    from public.ad_spend_alloc(d1, d2) x
    left join public.staff s on s.id = x.staff_id left join public.teams t on t.id = s.team_id
    , sc
    where p_group <> 'market'
      and (p_pk is null or x.product_key = p_pk)
      and (p_project is null or coalesce(t.project_id, s.project_id) = p_project)
      and (p_channel is null or x.channel_id = any(string_to_array(p_channel, ',')) or ('__none' = any(string_to_array(p_channel, ',')) and coalesce(x.channel_id, '') = ''))
      and (sc.scope = 'all'
           or (sc.scope = 'project' and coalesce(t.project_id, s.project_id) = any(sc.project_ids))
           or (sc.scope = 'team' and s.team_id = sc.team_id)
           or (sc.scope = 'self' and s.id = sc.staff_id))
    group by 1, 2
  )
  select coalesce(ol.k, a.k), coalesce(ol.pk, a.pk), coalesce(ol.product, a.product),
         coalesce(ol.orders, 0::bigint), coalesce(ol.sent, 0), coalesce(ol.ret, 0), coalesce(ol.ok, 0),
         case when (select public.sees_cost()) then coalesce(ol.cogs, 0) end, coalesce(ol.cm, 0::bigint),
         coalesce(ol.sr, 0), coalesce(a.usd, 0), coalesce(ol.okn, 0::bigint), coalesce(ol.retn, 0::bigint), coalesce(ol.fee, 0)
  from ol full join a on a.k = ol.k and a.pk = ol.pk;
end $$;
revoke all on function public.product_stats(timestamptz, timestamptz, text, text, text, text, text) from public, anon;
grant execute on function public.product_stats(timestamptz, timestamptz, text, text, text, text, text) to authenticated;

-- ---------- ngày có đơn đầu tiên của sản phẩm (sản phẩm mới trong p_days ngày) ----------
create or replace function public.product_first_seen(p_days int default 60)
returns table (product_key text, product text, first_day date)
language sql stable security definer set search_path = public as $$
  select lower(f.pname), max(f.pname), min(f.day)
  from public.order_facts(date '2020-01-01', current_date + 1) f
  where f.pname is not null and coalesce(f.status, 0) not in (6, 7) and (select public.my_role()) is not null
  group by 1
  having min(f.day) >= current_date - greatest(1, least(coalesce(p_days, 60), 400))
$$;
revoke all on function public.product_first_seen(int) from public, anon;
grant execute on function public.product_first_seen(int) to authenticated;

-- ---------- KPI: nhân viên R&D chỉ thấy của chính mình ----------
create or replace function public.kpi_report(p_from timestamptz, p_to timestamptz, p_mode text default 'ads', p_project text default null,
  p_market text default null, p_channel text default null)
returns table (who text, product_key text, product text, grp smallint, orders bigint, sent numeric, ret numeric, ok numeric,
               cogs numeric, cogs_missing bigint, ship_rate numeric, ad_usd numeric, ok_n bigint, ret_n bigint, platform_fee numeric)
language plpgsql stable security definer set search_path = public set plan_cache_mode = force_custom_plan as $$
#variable_conflict use_column
begin
  return query
  with sc as (select * from public.my_scope() limit 1),
  mon as (select date_trunc('month', p_from at time zone 'Asia/Ho_Chi_Minh')::date as m),
  pg as (
    select distinct on (g.product_key) g.product_key, g.grp, g.rd_staff_id
    from public.product_groups g, mon where g.month <= mon.m
    order by g.product_key, g.month desc
  ),
  vis as (  -- nhân sự người xem được thấy
    select s.id, coalesce(t.project_id, s.project_id) as project_id
    from public.staff s left join public.teams t on t.id = s.team_id, sc
    where sc.scope = 'all'
       or (sc.scope = 'project' and coalesce(t.project_id, s.project_id) = any(sc.project_ids))
       or (sc.scope = 'team' and s.team_id = sc.team_id)
       or (sc.scope = 'self' and s.id = sc.staff_id)
  ),
  o as (
    select f.staff_id, f.project_id, f.status, f.n, coalesce(m.rate_vnd, 1) as rate,
           f.rev * coalesce(m.rate_vnd, 1) as cod_vnd,
           f.fee * coalesce(m.rate_vnd, 1) as fee_vnd,
           f.cogs, f.miss0,
           coalesce(f.pname, '(không rõ sản phẩm)') as name
    from public.order_facts((p_from at time zone 'Asia/Ho_Chi_Minh')::date, (p_to at time zone 'Asia/Ho_Chi_Minh')::date) f
    left join public.markets m on m.id = f.market_id
    , sc
    where coalesce(f.status, 0) in (2, 3, 4, 5, 15, 16)  -- chỉ đơn đã gửi hàng trở đi
      and (p_mode = 'rd' or p_project is null or f.project_id = p_project)
      and (p_market is null or f.market_id = any(string_to_array(p_market, ',')))
      and (p_channel is null or f.channel_id = any(string_to_array(p_channel, ',')) or ('__none' = any(string_to_array(p_channel, ',')) and f.channel_id is null))
      and (p_mode = 'rd'
           or sc.scope = 'all'
           or (sc.scope = 'project' and f.project_id = any(sc.project_ids))
           or (sc.scope = 'team' and f.team_id = sc.team_id)
           or (sc.scope = 'self' and f.staff_id = sc.staff_id))
  ),
  ol as (
    select case when p_mode = 'rd' then pg.rd_staff_id else o.staff_id end as who, lower(o.name) as pk, max(o.name) as product,
           sum(o.n)::bigint as orders, sum(o.cod_vnd) as sent,
           sum(o.cod_vnd) filter (where o.status in (4, 5, 15)) as ret,
           sum(o.cod_vnd) filter (where o.status in (3, 16)) as ok,
           sum(o.cogs) filter (where o.status in (3, 16)) as cogs,
           (sum(o.miss0) filter (where o.status in (3, 16)))::bigint as cogs_missing,
           sum(o.n * o.rate) as ship_rate,
           (sum(o.n) filter (where o.status in (3, 16)))::bigint as ok_n,
           (sum(o.n) filter (where o.status in (4, 5, 15)))::bigint as ret_n,
           sum(o.fee_vnd) filter (where o.status in (3, 16)) as fee
    from o left join pg on pg.product_key = lower(o.name)
    group by 1, 2
  ),
  a as (
    select case when p_mode = 'rd' then pg.rd_staff_id else x.staff_id end as who, x.product_key as pk,
           max(x.product_name) as product, sum(x.usd) as usd
    from public.ad_spend_alloc((p_from at time zone 'Asia/Ho_Chi_Minh')::date, (p_to at time zone 'Asia/Ho_Chi_Minh')::date) x
    left join pg on pg.product_key = x.product_key
    left join public.staff s on s.id = x.staff_id left join public.teams t on t.id = s.team_id
    where x.day >= (p_from at time zone 'Asia/Ho_Chi_Minh')::date and x.day < (p_to at time zone 'Asia/Ho_Chi_Minh')::date
      and (p_mode = 'rd' or p_project is null or coalesce(t.project_id, s.project_id) = p_project)
      and (p_channel is null or x.channel_id = any(string_to_array(p_channel, ',')) or ('__none' = any(string_to_array(p_channel, ',')) and coalesce(x.channel_id, '') = ''))
    group by 1, 2
  ),
  j as (
    select coalesce(ol.who, a.who) as who, coalesce(ol.pk, a.pk) as pk, coalesce(ol.product, a.product) as product,
           coalesce(ol.orders, 0) as orders, coalesce(ol.sent, 0) as sent, coalesce(ol.ret, 0) as ret, coalesce(ol.ok, 0) as ok,
           coalesce(ol.cogs, 0) as cogs, coalesce(ol.cogs_missing, 0) as cogs_missing, coalesce(ol.ship_rate, 0) as ship_rate,
           coalesce(a.usd, 0) as usd, coalesce(ol.ok_n, 0) as ok_n, coalesce(ol.ret_n, 0) as ret_n, coalesce(ol.fee, 0) as fee
    from ol full join a on a.who is not distinct from ol.who and a.pk = ol.pk
  )
  select j.who, j.pk, j.product, pg.grp, j.orders, j.sent, j.ret, j.ok, j.cogs, j.cogs_missing, j.ship_rate, j.usd, j.ok_n, j.ret_n, j.fee
  from j left join pg on pg.product_key = j.pk, sc
  -- Xem toàn công ty: tính mọi đơn, kể cả đơn của nhân sự đã xoá khỏi danh mục (để khớp số đơn với Tổng quan).
  where (sc.scope = 'all' or j.who in (select id from vis))
    -- Nhân viên R&D (vai trò rd): chỉ thấy KPI của chính mình.
    and ((select public.my_role())::text is distinct from 'rd' or j.who = sc.staff_id);
end $$;
revoke all on function public.kpi_report(timestamptz, timestamptz, text, text, text, text) from public, anon;
grant execute on function public.kpi_report(timestamptz, timestamptz, text, text, text, text) to authenticated;

commit;
