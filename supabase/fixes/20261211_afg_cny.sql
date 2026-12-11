-- Quỹ AFG- Nhập hàng: ghi số tiền CNY cho các khoản chi, theo sổ tiền gửi MISA tài khoản AFG- Nhập hàng (CNY) gửi ngày 11/12/2026.
-- Trước đây sổ MISA tải lên web chỉ có số VNĐ, nên web không biết mỗi khoản chi bao nhiêu CNY.
--   1. Khoản chi (TK 331, 6418…): CNY = số trong file; tỷ giá = số VNĐ trên web ÷ CNY (sổ MISA dùng 3.960). Số VNĐ giữ nguyên.
--   2. Dòng lãi tỷ giá (TK 515) đi kèm chuyển tiền nội bộ: 0 CNY, chỉ có VNĐ.
-- Khớp từng dòng trên web theo: quỹ AFG- Nhập hàng + ngày + số chứng từ (đầu diễn giải) + tỷ giá hợp lý (3.000–5.000).
-- Chạy lại nhiều lần không lỗi. Kết quả cuối: bảng tóm tắt và các dòng trong file chưa tìm thấy trên web (nếu có).

create temp table if not exists afg_src (d date, no text, tk text, a numeric);
truncate afg_src;
insert into afg_src (d, no, tk, a) values
('2026-11-03','UNC9017','331',2600),
('2026-11-04','CTNB00011','1122',0),
('2026-11-04','UNC9018','331',41358),
('2026-11-05','UNC9019','331',10800),
('2026-11-06','UNC9020','331',12000),
('2026-11-06','UNC9021','331',10255),
('2026-11-06','UNC9022','331',3400),
('2026-11-06','UNC9023','331',4720),
('2026-11-06','UNC9024','331',4800),
('2026-11-10','CTNB00024','1122',0),
('2026-11-12','CTNB00035','1122',0),
('2026-11-12','UNC9025','331',2440),
('2026-11-12','UNC9026','331',42000),
('2026-11-12','UNC9027','331',4290),
('2026-11-12','UNC9028','331',6600),
('2026-11-12','UNC9029','331',20),
('2026-11-13','UNC9030','331',8283),
('2026-11-13','UNC9031','331',3100),
('2026-11-16','UNC9032','331',5500),
('2026-11-17','UNC9033','331',5825),
('2026-11-18','UNC9035','331',4110),
('2026-11-18','UNC9036','331',4758.17),
('2026-11-18','UNC9037','331',6300),
('2026-11-18','UNC9038','331',3675),
('2026-11-18','UNC9039','331',7589.15),
('2026-11-19','CTNB00049','1122',0),
('2026-11-20','UNC9040','331',19470),
('2026-11-20','UNC9041','331',13520),
('2026-11-20','UNC9042','331',5960),
('2026-11-23','UNC9045','331',2830),
('2026-11-23','UNC9047','331',14000),
('2026-11-23','UNC9048','331',100),
('2026-11-24','CTNB00067','1122',0),
('2026-11-25','UNC9043','331',16398),
('2026-11-25','UNC9044','331',20),
('2026-11-25','UNC9046','331',9840),
('2026-11-25','UNC9049','331',4680),
('2026-11-25','UNC9050','331',1824.9),
('2026-11-25','UNC9057','331',8400),
('2026-11-25','UNC9058','331',7400),
('2026-11-25','UNC9059','331',3750),
('2026-11-25','UNC9060','331',5010),
('2026-11-25','UNC9061','331',53000),
('2026-11-25','UNC9062','331',13100),
('2026-11-26','CTNB00079','1122',0),
('2026-11-30','UNC9063','331',14484.88),
('2026-11-30','UNC9063','6418',30),
('2026-12-01','CTNB00076','1122',0),
('2026-12-01','CTNB00076','515',0),
('2026-12-02','UNC9064','331',116014),
('2026-12-03','UNC9065','331',53713.9),
('2026-12-03','CTNB00077','1122',0),
('2026-12-03','CTNB00080','1122',0),
('2026-12-03','CTNB00080','515',0),
('2026-12-04','UNC9069','331',14910),
('2026-12-07','UNC9070','331',29468.01);

-- 0. Kiểm tra quỹ AFG- Nhập hàng đã đặt tiền tệ CNY chưa
do $$ begin
  if not exists (select 1 from public.cash_funds where name = 'AFG- Nhập hàng') then
    raise exception 'Không thấy quỹ tên "AFG- Nhập hàng". Vào trang Dòng tiền → Quỹ, kiểm tra tên quỹ rồi chạy lại.';
  end if;
  if exists (select 1 from public.cash_funds where name = 'AFG- Nhập hàng' and currency = 'VND') then
    raise exception 'Quỹ "AFG- Nhập hàng" đang để tiền tệ VND. Vào trang Dòng tiền → Quỹ, sửa tiền tệ thành CNY (tỷ giá 3960) rồi chạy lại.';
  end if;
end $$;

-- 1. Khoản chi
update public.cash_txns t set currency = f.currency, amount = s.a, rate = round(t.vnd / s.a, 4)
from afg_src s, public.cash_funds f
where f.name = 'AFG- Nhập hàng' and t.fund_id = f.id and t.kind = 'chi' and t.day = s.d and split_part(t.note, ' · ', 1) = s.no
  and s.a > 0 and t.vnd / s.a between 3000 and 5000;

-- 2. Lãi tỷ giá (TK 515)
update public.cash_txns t set currency = f.currency, amount = 0, rate = f.rate
from afg_src s, public.cash_funds f
where f.name = 'AFG- Nhập hàng' and t.fund_id = f.id and t.kind = 'thu' and t.day = s.d and split_part(t.note, ' · ', 1) = s.no
  and s.tk = '515' and t.vnd < 1000000;

-- Tóm tắt
with f as (select id from public.cash_funds where name = 'AFG- Nhập hàng'),
w as (select t.* from public.cash_txns t, f where t.fund_id = f.id and t.day between (select min(d) from afg_src) and (select max(d) from afg_src))
select 'Khoản chi đã ghi CNY' as muc, count(*)::text as so_dong, translate(to_char(sum(amount), 'FM999,999,990.00'), ',.', '.,') as cny from w where kind = 'chi' and amount > 0 and currency <> 'VND'
union all select 'Khoản chi trên web CHƯA có CNY', count(*)::text, null from w where kind = 'chi' and (currency = 'VND' or amount is null)
union all select 'Dòng trong file chưa thấy trên web: ' || s.no || ' ngày ' || to_char(s.d, 'DD/MM/YYYY'), '', translate(to_char(s.a, 'FM999,999,990.00'), ',.', '.,')
  from afg_src s where s.a > 0
  and not exists (select 1 from w where w.kind = 'chi' and w.day = s.d and split_part(w.note, ' · ', 1) = s.no and w.vnd / s.a between 3000 and 5000);
