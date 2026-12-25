-- CHỈ ĐỌC, không sửa gì. Tìm chi phí quảng cáo Facebook tháng 12/2026 chưa vào báo cáo Dòng tiền.
-- Phần 1: từng tài khoản quảng cáo, đang gắn quỹ nào, đã tính bao nhiêu, còn thiếu bao nhiêu (USD).
-- Phần 2: phiếu chi "Chi tiền quảng cáo, MKT" theo từng quỹ. Phần 3: chi phí ads mà Kết quả kinh doanh dùng.
with k as (select date '2026-12-01' as d1, date '2027-01-01' as d2),
s as (
  select x.account_id, x.day,
         sum(case when upper(x.currency) = 'USD' then x.spend
                  else x.spend * public.ad_rate_vnd(x.currency, x.day) / nullif(public.ad_rate_vnd('USD', x.day), 0) end) as usd
  from public.fb_campaign_spend x, k where x.day >= k.d1 and x.day < k.d2 and x.spend > 0
  group by 1, 2
),
a as (
  select s.account_id, sum(s.usd) as usd, max(s.day) as den_ngay,
         sum(s.usd) filter (where exists (select 1 from public.cash_funds f
           where s.account_id = any(f.ads_accounts) and s.day >= coalesce(f.ads_from, f.open_day))) as da_ghi
  from s group by 1
),
g as (
  select u.acc, count(*) as n,
         string_agg(f.name || ' (tính từ ' || coalesce(to_char(coalesce(f.ads_from, f.open_day), 'DD/MM/YYYY'), 'chưa có ngày') || ')', ', ') as quy
  from public.cash_funds f cross join unnest(f.ads_accounts) u(acc) group by 1
),
r as (
  select 1 as stt, '1. Tài khoản quảng cáo' as phan, coalesce(c.name, a.account_id) as ten,
         round(a.usd, 2) as chi_phi_usd, round(coalesce(a.da_ghi, 0), 2) as da_vao_dong_tien_usd,
         round(a.usd - coalesce(a.da_ghi, 0), 2) as con_thieu_usd, null::numeric as so_tien_vnd,
         case when g.acc is null then 'CHƯA GẮN QUỸ NÀO' when g.n > 1 then 'GẮN ' || g.n || ' QUỸ, bị tính nhiều lần: ' || g.quy else g.quy end
           || ' · số đến ' || to_char(a.den_ngay, 'DD/MM') as ghi_chu
  from a left join public.fb_ad_accounts c on c.id = a.account_id left join g on g.acc = a.account_id
  union all
  select 2, '1. TỔNG tài khoản', 'Tổng cộng', round(sum(a.usd), 2), round(sum(coalesce(a.da_ghi, 0)), 2),
         round(sum(a.usd - coalesce(a.da_ghi, 0)), 2), null, count(*) || ' tài khoản có chi' from a
  union all
  select 3, '2. Phiếu chi ads theo quỹ', coalesce(f.name, '(không có quỹ)'), null, null, null, round(sum(t.vnd)),
         coalesce(nullif(t.batch, ''), 'nhập tay') || ' · ' || count(*) || ' phiếu · ' || to_char(min(t.day), 'DD/MM') || ' đến ' || to_char(max(t.day), 'DD/MM')
  from public.cash_txns t left join public.cash_funds f on f.id = t.fund_id, k
  where t.day >= k.d1 and t.day < k.d2 and t.kind = 'chi' and t.cat = 'Chi tiền quảng cáo, MKT'
  group by f.name, t.batch
  union all
  select 4, '3. Ads trong Kết quả kinh doanh', coalesce(nullif(x.channel_id, ''), '(không ghi kênh)'), round(sum(x.usd), 2), null, null, null,
         'số đến ' || to_char(max(x.day), 'DD/MM')
  from public.ad_spend x, k where x.day >= k.d1 and x.day < k.d2 group by x.channel_id
)
select phan, ten, chi_phi_usd, da_vao_dong_tien_usd, con_thieu_usd, so_tien_vnd, ghi_chu
from r order by stt, con_thieu_usd desc nulls last, so_tien_vnd desc nulls last, ten;
