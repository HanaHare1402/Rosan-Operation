-- CHỈ ĐỌC. So cách dò tên sản phẩm hiện tại của chi phí Facebook với cách gốc (đọc thẳng đơn 90 ngày), từ đầu tháng này.
-- Dòng "TỔNG" luôn có; bên dưới là từng chiến dịch bị lệch (nếu có). Đọc đơn 90 ngày nên có thể mất 15-30 giây.
with r as materialized (
  select campaign_id, max(campaign_name) as ten, max(part2) as p2, public.fb_norm(max(part2)) as k2,
         max(product_key) as nay, sum(spend) as chi, max(currency) as tien
  from public.fb_resolve(date_trunc('month', current_date)::date, current_date)
  where not mapped and not skip group by campaign_id
), it as materialized (
  select distinct btrim(i->>'name') as ten, btrim(i->>'code') as ma
  from public.orders o cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
  where o.inserted_at >= now() - interval '90 days' and coalesce(btrim(i->>'name'), '') <> ''
), op as (
  select k, min(pk) as pk from (
    select public.fb_norm(ten) as k, lower(ten) as pk from it
    union select public.fb_norm(ma), lower(ten) from it) x
  where k in (select k2 from r) group by k having count(distinct pk) = 1
), pn as (
  select k, min(product_key) as pk from (
    select product_key, public.fb_norm(name_vi) as k from public.product_names where coalesce(btrim(name_vi), '') <> '') x
  group by k having count(distinct product_key) = 1
), s as (
  select r.*, coalesce(np.product_key, pn.pk,
           (select a.product_key from public.ad_spend a where a.product_key = r.k2 limit 1), op.pk) as goc
  from r left join public.fb_name_map np on np.kind = 'product' and np.k = r.k2
         left join pn on pn.k = r.k2 left join op on op.k = r.k2
), l as (
  select *, case when nay is null then '1. Trước nhận được, nay KHÔNG nhận'
                 when goc is null then '3. Nay nhận thêm được'
                 else '2. Nhận sang sản phẩm KHÁC' end as loai
  from s where nay is distinct from goc
)
select 'TỔNG' as loai, count(*) || ' chiến dịch đã so' as chien_dich,
       (select count(*) from l where loai like '1%') || ' mất · ' || (select count(*) from l where loai like '2%') || ' khác · '
       || (select count(*) from l where loai like '3%') || ' thêm' as cach_goc, null as hien_nay, null::numeric as chi_tieu, null as tien
from s
union all (select loai, ten, goc, nay, round(chi, 2), tien from l order by loai, chi desc limit 200);
