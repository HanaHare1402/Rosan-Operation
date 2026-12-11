-- Chi phí ads: nhận sản phẩm theo tên hoặc mã sản phẩm trên POS (như ở trang Tồn kho),
-- kể cả khi sản phẩm chưa khai tên tiếng Việt và chưa từng có chi phí ads.
-- Ví dụ chiến dịch "Nhất - Cuộn Sticker Đức Tín - …" nhận sản phẩm POS "Cuộn Sticker Đức Tín" (mã Faith Sticker Roll).
-- Chỉ đọc đơn 90 ngày gần nhất và chỉ những tên có trong chiến dịch, nên vẫn nhanh. Chạy lại nhiều lần không lỗi.

create or replace function public.fb_resolve(p_from date, p_to date)
returns table (campaign_id text, campaign_name text, account_id text, day date, spend numeric, currency text,
               staff_id text, product_key text, product_name text, skip boolean, mapped boolean, part1 text, part2 text)
language sql stable security definer set search_path = public as $$
  with c as materialized (
    select s.campaign_id, s.campaign_name, s.account_id, s.day, s.spend, s.currency,
           btrim(p.parts[1]) as part1, btrim(p.parts[2]) as part2,
           public.fb_norm(p.parts[1]) as k1, public.fb_norm(p.parts[2]) as k2
    from public.fb_campaign_spend s
    cross join lateral (select regexp_split_to_array(btrim(s.campaign_name), '\s+-\s*|\s*-\s+') as parts) p
    where s.day between p_from and p_to and s.spend > 0
  ), st as (
    select x.k, min(x.id) as id from (
      select s.id, public.fb_norm(s.name) as k from public.staff s where s.active
      union select s.id, public.fb_norm(n) from public.staff s cross join unnest(s.pos_names) n where s.active
    ) x group by x.k having count(distinct x.id) = 1
  ), sg as (   -- tên gọi: chữ cuối của họ tên
    select x.k, min(x.id) as id from (
      select s.id, public.fb_norm(substring(btrim(s.name) from '(\S+)$')) as k from public.staff s where s.active
    ) x where x.k <> '' group by x.k having count(distinct x.id) = 1
  ), pn as (
    select x.k, min(x.product_key) as product_key from (
      select n.product_key, public.fb_norm(n.name_vi) as k from public.product_names n where coalesce(btrim(n.name_vi), '') <> ''
    ) x group by x.k having count(distinct x.product_key) = 1
  ), op as materialized (   -- tên / mã sản phẩm trên POS (đơn 90 ngày gần nhất), chỉ những tên có trong chiến dịch
    select x.k, min(x.product_key) as product_key from (
      select public.fb_norm(i->>'name') as k, lower(btrim(i->>'name')) as product_key
      from public.orders o cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
      where o.inserted_at >= now() - interval '90 days' and coalesce(btrim(i->>'name'), '') <> ''
        and public.fb_norm(i->>'name') in (select distinct c.k2 from c)
      union
      select public.fb_norm(i->>'code'), lower(btrim(i->>'name'))
      from public.orders o cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
      where o.inserted_at >= now() - interval '90 days' and coalesce(btrim(i->>'name'), '') <> ''
        and public.fb_norm(i->>'code') in (select distinct c.k2 from c)
    ) x group by x.k having count(distinct x.product_key) = 1
  ), ak as (
    select distinct a.product_key from public.ad_spend a where a.product_key in (select distinct c.k2 from c)
  )
  select c.campaign_id, c.campaign_name, c.account_id, c.day, c.spend, c.currency,
         case when m.campaign_id is not null then m.staff_id else coalesce(ns.staff_id, st.id, sg.id) end,
         case when m.campaign_id is not null then m.product_key else coalesce(np.product_key, pn.product_key, ak.product_key, op.product_key) end,
         coalesce(m.product_name, np.product_name), coalesce(m.skip, false), m.campaign_id is not null, c.part1, c.part2
  from c
  left join public.fb_campaign_map m on m.campaign_id = c.campaign_id
  left join public.fb_name_map ns on ns.kind = 'staff' and ns.k = c.k1
  left join public.fb_name_map np on np.kind = 'product' and np.k = c.k2
  left join st on st.k = c.k1
  left join sg on sg.k = c.k1
  left join pn on pn.k = c.k2
  left join ak on ak.product_key = c.k2
  left join op on op.k = c.k2
$$;
revoke all on function public.fb_resolve(date, date) from public, anon;
grant execute on function public.fb_resolve(date, date) to authenticated, service_role;

