-- CHỈ ĐỌC. Tháng này: nhân viên đang nhận chi phí Facebook từ 2 tên khác nhau trở lên, hoặc chỉ khớp chữ cuối của tên
-- → soát xem có gộp nhầm hai người không (VD HUYND và HUYPD).
with r as materialized (
  select x.staff_id, public.fb_norm(x.part1) as k, min(x.part1) as ten, bool_or(x.mapped) as gan_tay, count(distinct x.campaign_id) as cd,
         sum(case when upper(x.currency) = 'USD' then x.spend else x.spend * public.ad_rate_vnd(x.currency, x.day) / nullif(public.ad_rate_vnd('USD', x.day), 0) end) as usd
  from public.fb_resolve(date_trunc('month', current_date)::date, current_date) x
  where x.staff_id is not null and x.product_key is not null and not x.skip group by 1, 2
), c as (
  select r.*, s.name, array_to_string(s.pos_names, ', ') as ten_pos, count(*) over (partition by r.staff_id) as so_ten,
         case when m.k is not null then 'Quy tắc đã lưu'
              when public.fb_norm(s.name) = r.k or r.k in (select public.fb_norm(n) from unnest(s.pos_names) n) then 'Đúng họ tên / tên POS'
              when r.gan_tay then 'Gán tay' else 'CHỈ KHỚP CHỮ CUỐI' end as cach
  from r join public.staff s on s.id = r.staff_id left join public.fb_name_map m on m.kind = 'staff' and m.k = r.k
)
select name as nhan_vien, ten as ten_trong_chien_dich, cach as cach_khop, round(usd) as usd, cd as so_chien_dich, ten_pos as ten_tren_pos_da_khai
from c where so_ten > 1 or cach = 'CHỈ KHỚP CHỮ CUỐI' order by name, usd desc;
