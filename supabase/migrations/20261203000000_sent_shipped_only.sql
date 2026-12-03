-- "Doanh số gửi đi" chỉ tính đơn ĐÃ GỬI HÀNG trở đi (đã giao cho đơn vị vận chuyển):
--   2 Đã gửi hàng, 3 Đã nhận, 16 Đã thu tiền, 4 Đang hoàn, 5 Đã hoàn, 15 Hoàn 1 phần.
--   Trước đây tính mọi đơn tạo trong kỳ trừ huỷ / đã xoá, nên gồm cả đơn Mới, Đã xác nhận, Chờ hàng, Chờ in… chưa gửi.
--   Đổi ở kpi_report (KPI, Kết quả kinh doanh, % CP ads / % LNG ở màn Sản phẩm dùng chung):
--     số đơn, doanh số gửi đi, cước vận chuyển, phí fulfill / test / bao bì (theo % gửi đi) chỉ tính đơn đã gửi;
--     "Đang xử lý" = đơn đang giao (đã gửi, chưa có kết quả). Thành công, hoàn, chi phí ads không đổi.
--   Kỳ vẫn theo ngày tạo đơn (khớp chi phí ads theo ngày).
-- Chỉ thay một điều kiện lọc trong hàm (bản trước: 20261118000000_ad_shop.sql). Chạy lại nhiều lần không lỗi.

begin;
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
  where sc.scope = 'all' or j.who in (select id from vis);
end $$;
revoke all on function public.kpi_report(timestamptz, timestamptz, text, text, text, text) from public, anon;
grant execute on function public.kpi_report(timestamptz, timestamptz, text, text, text, text) to authenticated;
commit;
