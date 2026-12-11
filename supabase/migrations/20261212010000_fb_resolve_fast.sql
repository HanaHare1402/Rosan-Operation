-- Sửa lỗi "canceling statement due to statement timeout" khi bấm "Lấy ngay" chi phí Facebook.
-- fb_resolve cũ so tên chiến dịch với từng tên nhân sự / sản phẩm từng dòng một (rất chậm khi nhiều chiến dịch × ngày).
-- Bản mới: đọc tên một lần, ghép bằng bảng (nhanh), fb_apply chỉ đọc kết quả một lần.
-- Cần chạy sau 20261212000000_fb_ads.sql. Chạy lại nhiều lần không lỗi.

create or replace function public.fb_resolve(p_from date, p_to date)
returns table (campaign_id text, campaign_name text, account_id text, day date, spend numeric, currency text,
               staff_id text, product_key text, product_name text, skip boolean, mapped boolean, part1 text, part2 text)
language sql stable security definer set search_path = public as $$
  with c as materialized (
    select s.campaign_id, s.campaign_name, s.account_id, s.day, s.spend, s.currency,
           p.parts[1] as part1, p.parts[2] as part2,
           public.fb_norm(p.parts[1]) as k1, public.fb_norm(p.parts[2]) as k2
    from public.fb_campaign_spend s
    cross join lateral (select regexp_split_to_array(btrim(s.campaign_name), '\s+-\s+') as parts) p
    where s.day between p_from and p_to and s.spend > 0
  ), st as (
    select x.k, min(x.id) as id from (
      select s.id, public.fb_norm(s.name) as k from public.staff s where s.active
      union select s.id, public.fb_norm(n) from public.staff s cross join unnest(s.pos_names) n where s.active
    ) x group by x.k having count(distinct x.id) = 1
  ), pn as (
    select x.k, min(x.product_key) as product_key from (
      select n.product_key, public.fb_norm(n.name_vi) as k from public.product_names n where coalesce(btrim(n.name_vi), '') <> ''
    ) x group by x.k having count(distinct x.product_key) = 1
  ), ak as (
    select distinct a.product_key from public.ad_spend a where a.product_key in (select distinct c.k2 from c)
  )
  select c.campaign_id, c.campaign_name, c.account_id, c.day, c.spend, c.currency,
         case when m.campaign_id is not null then m.staff_id else st.id end,
         case when m.campaign_id is not null then m.product_key else coalesce(pn.product_key, ak.product_key) end,
         m.product_name, coalesce(m.skip, false), m.campaign_id is not null, c.part1, c.part2
  from c
  left join public.fb_campaign_map m on m.campaign_id = c.campaign_id
  left join st on st.k = c.k1
  left join pn on pn.k = c.k2
  left join ak on ak.product_key = c.k2
$$;
revoke all on function public.fb_resolve(date, date) from public, anon;
grant execute on function public.fb_resolve(date, date) to authenticated, service_role;

create or replace function public.fb_apply(p_from date, p_to date) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n_del int; n_ins int; n_un int;
begin
  drop table if exists pg_temp.fb_r;
  create temp table fb_r on commit drop as select * from public.fb_resolve(p_from, p_to);

  delete from public.ad_spend where channel_id = 'fb' and day between p_from and p_to;
  get diagnostics n_del = row_count;

  with g as (
    select r.day, r.staff_id, r.product_key, max(r.product_name) as pname,
           sum(case when upper(r.currency) = 'USD' then r.spend
                    else r.spend * coalesce(public.ad_rate_vnd(r.currency, r.day), 0) / nullif(public.ad_rate_vnd('USD', r.day), 0) end) as usd
    from fb_r r
    where not r.skip and r.staff_id is not null and r.product_key is not null
      and exists (select 1 from public.staff s where s.id = r.staff_id)
    group by r.day, r.staff_id, r.product_key
  ), nm as (
    select distinct on (a.product_key) a.product_key, a.product_name from public.ad_spend a
    where a.product_key in (select g.product_key from g) and a.product_name <> ''
    order by a.product_key, a.day desc
  )
  insert into public.ad_spend (day, staff_id, product_key, product_name, channel_id, currency, amount, usd)
  select g.day, g.staff_id, g.product_key, coalesce(g.pname, nm.product_name, g.product_key), 'fb', 'USD', round(g.usd, 4), round(g.usd, 4)
  from g left join nm on nm.product_key = g.product_key
  where g.usd > 0;
  get diagnostics n_ins = row_count;

  select count(distinct r.campaign_id) into n_un from fb_r r where not r.skip and (r.staff_id is null or r.product_key is null);
  return jsonb_build_object('deleted', n_del, 'inserted', n_ins, 'unmatched', n_un);
end $$;
revoke all on function public.fb_apply(date, date) from public, anon, authenticated;
grant execute on function public.fb_apply(date, date) to service_role;
