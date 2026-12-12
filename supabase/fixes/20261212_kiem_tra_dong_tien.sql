-- Kiểm tra dữ liệu dòng tiền còn lại: mỗi lần tải file / nguồn còn bao nhiêu dòng, khoảng ngày nào, quỹ nào.
-- Chỉ đọc, không sửa gì. Chạy trong Supabase SQL Editor.

-- 1. Theo nguồn (lần tải file, nhập tay, ads tự động)
select coalesce(t.batch, '(nhập tay trên web)') as nguon,
       count(*) as so_dong,
       to_char(min(t.day), 'DD/MM/YYYY') as tu_ngay,
       to_char(max(t.day), 'DD/MM/YYYY') as den_ngay,
       round(sum(t.vnd) filter (where t.kind = 'thu')) as tong_thu_vnd,
       round(sum(t.vnd) filter (where t.kind = 'chi')) as tong_chi_vnd,
       to_char(min(t.created_at) at time zone 'Asia/Ho_Chi_Minh', 'DD/MM/YYYY HH24:MI') as luc_tai
from public.cash_txns t
group by 1
order by min(t.created_at) desc;

-- 2. Theo quỹ và tháng
select f.name as quy, to_char(t.day, 'MM/YYYY') as thang, count(*) as so_dong,
       round(sum(t.vnd) filter (where t.kind = 'thu')) as thu_vnd,
       round(sum(t.vnd) filter (where t.kind = 'chi')) as chi_vnd
from public.cash_txns t join public.cash_funds f on f.id = t.fund_id
group by 1, 2, date_trunc('month', t.day)
order by 1, date_trunc('month', t.day);
