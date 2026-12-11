-- Đổi hạng mục các phiếu CHI đang để nhầm "Thu tiền bán hàng qua Shopee"
-- thành "Chi tiền hoàn hàng cho khách hàng" (mọi quỹ, mọi ngày).
-- Chỉ đổi phiếu Chi; phiếu Thu giữ nguyên. Chạy lại nhiều lần không lỗi.

-- Xem trước: số phiếu sẽ đổi và tổng tiền
select count(*) as so_phieu_se_doi, sum(vnd) as tong_vnd
from public.cash_txns
where kind = 'chi' and lower(trim(cat)) = lower('Thu tiền bán hàng qua Shopee');

-- Đổi hạng mục
update public.cash_txns
set cat = 'Chi tiền hoàn hàng cho khách hàng'
where kind = 'chi' and lower(trim(cat)) = lower('Thu tiền bán hàng qua Shopee');

-- Kiểm tra: phải còn 0 phiếu chi để nhầm
select count(*) as phieu_chi_con_nham
from public.cash_txns
where kind = 'chi' and lower(trim(cat)) = lower('Thu tiền bán hàng qua Shopee');
