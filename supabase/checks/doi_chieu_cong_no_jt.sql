-- Đối chiếu công nợ J&T - Phi của một tháng (CHỈ ĐỌC, không sửa gì). Đổi tháng ở dòng "thang" bên dưới.
-- Kết quả: từng phần cấu thành 2 con số, để biết lệch ở đâu.
--   phan = 'A. Phải thu - theo kênh'  : đơn TẠO trong tháng, Philippines, trạng thái đã giao (3, 16), chia theo kênh bán.
--                                        Web lấy kênh 'fb' và (chưa có kênh) = "Facebook, Mess" như KQKD. Cột vnd_403 = Peso × tỷ giá thị trường.
--   phan = 'B. Đơn PH theo trạng thái' : mọi đơn Philippines tạo trong tháng (mọi kênh), theo trạng thái.
--   phan = 'C. Sổ thu chi - quỹ J&T'   : giao dịch trong tháng của quỹ có tên chứa "J&T", theo loại / hạng mục.
--                                        Web hiện chỉ lấy loại Thu, hạng mục "Thu tiền COD từ J&T", quỹ "J&T - Phi".
with p as (select date '2026-12-01' as thang),
r as (select p.thang as a, (p.thang + interval '1 month')::date as b,
             coalesce((select rate from public.fx_month_close where currency = 'PHP' and month = p.thang),
                      (select avg(rate) from public.fx_daily where currency = 'PHP' and day >= p.thang and day < (p.thang + interval '1 month')::date)) as ty_gia_thang
      from p)
select 'A. Phải thu - theo kênh' as phan, coalesce(o.channel_id, '(chưa có kênh)') as nhom, count(*) as so_dong,
       round(sum(coalesce(o.cod, 0) + coalesce(o.platform_fee, 0)), 2) as peso_hoac_vnd,
       round(sum(coalesce(o.cod, 0) + coalesce(o.platform_fee, 0)) * 403, 0) as vnd_403,
       round(sum(coalesce(o.cod, 0) + coalesce(o.platform_fee, 0)) * (select ty_gia_thang from r), 0) as vnd_ty_gia_thang
from public.orders o, r
where o.market_id = 'ph' and o.status in (3, 16) and o.local_day >= r.a and o.local_day < r.b
group by 2
union all
select 'B. Đơn PH theo trạng thái', coalesce(o.status::text, '?'), count(*),
       round(sum(coalesce(o.cod, 0) + coalesce(o.platform_fee, 0)), 2), null, null
from public.orders o, r
where o.market_id = 'ph' and o.local_day >= r.a and o.local_day < r.b
group by 2
union all
select 'C. Sổ thu chi - quỹ J&T', f.name || ' | ' || t.kind || ' | ' || t.cat, count(*), round(sum(t.vnd), 2), null, null
from public.cash_txns t join public.cash_funds f on f.id = t.fund_id, r
where (f.name ilike '%j&t%' or f.name ilike '%jt%') and t.day >= r.a and t.day < r.b
group by 2
order by 1, 4 desc nulls last;
