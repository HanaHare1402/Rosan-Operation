-- CHỈ ĐỌC. Chi phí ads tháng này của MỘT nhân viên đến từ đâu: BM nào, tên gì trong chiến dịch, web khớp bằng cách nào.
-- Đổi tên nhân viên ở dòng dưới nếu cần xem người khác.
with nv as (select id, name, pos_names from public.staff where public.fb_norm(name) = public.fb_norm('Duy Huy')),
r as materialized (
  select x.* from public.fb_resolve(date_trunc('month', current_date)::date, current_date) x
  where x.staff_id in (select id from nv) and x.product_key is not null and not x.skip
), k as (
  select r.day, r.campaign_id, r.part1, coalesce(t.name, 'Token chung (BM đầu tiên)') as bm, a.name as tk,
         case when upper(r.currency) = 'USD' then r.spend
              else r.spend * public.ad_rate_vnd(r.currency, r.day) / nullif(public.ad_rate_vnd('USD', r.day), 0) end as usd,
         case when r.mapped then '2. Gán tay từng chiến dịch'
              when exists (select 1 from public.fb_name_map m where m.kind = 'staff' and m.k = public.fb_norm(r.part1)) then '3. Quy tắc tên đã lưu'
              when exists (select 1 from nv where public.fb_norm(nv.name) = public.fb_norm(r.part1)
                             or public.fb_norm(r.part1) in (select public.fb_norm(n) from unnest(nv.pos_names) n)) then '1. Đúng họ tên / tên trên POS'
              else '4. CHỈ KHỚP CHỮ CUỐI CỦA TÊN (dễ nhầm người)' end as cach
  from r left join public.fb_ad_accounts a on a.id = r.account_id left join public.fb_tokens t on t.id = a.token_id
), g as (
  select 0 as stt, '► TỔNG Facebook kéo về' as cach_khop, null::text as ten_trong_chien_dich, null::text as bm, null::text as tai_khoan,
         round(sum(usd)) as usd, count(distinct campaign_id) as so_chien_dich, min(day) as tu_ngay, max(day) as den_ngay from k
  union all
  select 1, '► Chi phí trong báo cáo, kênh ' || coalesce(nullif(s.channel_id, ''), 'không ghi kênh'), null, null, null, round(sum(s.usd)), null, min(s.day), max(s.day)
  from public.ad_spend s where s.staff_id in (select id from nv) and s.day >= date_trunc('month', current_date)::date group by s.channel_id
  union all
  select 2, cach, part1, bm, string_agg(distinct tk, ', '), round(sum(usd)), count(distinct campaign_id), min(day), max(day) from k group by cach, part1, bm
  union all
  select 3, '► Nhân viên khác cũng tên này', name || case when active then '' else ' (đã nghỉ)' end, null, null, null, null, null, null from public.staff
  where id not in (select id from nv) and public.fb_norm(substring(btrim(name) from '(\S+)$')) in (select public.fb_norm(substring(btrim(name) from '(\S+)$')) from nv)
)
select cach_khop, ten_trong_chien_dich, bm, left(tai_khoan, 120) as tai_khoan, usd, so_chien_dich, tu_ngay, den_ngay from g order by stt, usd desc nulls last;
