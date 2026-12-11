-- Quỹ Bianca: ghi số tiền Peso và tỷ giá cho các khoản chi, theo sổ tiền gửi MISA tài khoản Bianca (PHP) gửi ngày 11/12/2026.
-- Trước đây sổ MISA tải lên web chỉ có số VNĐ, nên web không biết mỗi khoản chi bao nhiêu Peso.
--   1. Khoản chi (TK 334, 641…): Peso = số trong file, tỷ giá = tỷ giá trong file (403). Số VNĐ giữ nguyên (đã khớp Peso × tỷ giá).
--   2. Dòng chênh lệch tỷ giá (TK 635) đi kèm: 0 Peso, tỷ giá thực tế (VD 405,63); số VNĐ giữ nguyên.
--   3. Dòng lãi tỷ giá (TK 515): 0 Peso.
--   4. Tiền J&T chuyển sang Bianca (CTNB…): Bianca thực nhận = số VNĐ ÷ tỷ giá trong file (VD 5.062.500 ÷ 405 = 12.500 Peso).
--      Cần đã chạy 20261212020000_cash_transfer_to.sql; chưa chạy thì bỏ qua bước này.
-- Khớp từng dòng trên web theo: quỹ Bianca + ngày + số chứng từ (đầu diễn giải) + số VNĐ. Chạy lại nhiều lần không lỗi.
-- Kết quả cuối: bảng tóm tắt số dòng đã ghi Peso và các dòng trong file chưa tìm thấy trên web (nếu có).

create temp table if not exists bi_src (d date, no text, tk text, rt numeric, a numeric);
truncate bi_src;
insert into bi_src (d, no, tk, rt, a) values
('2026-11-01','UNC0001001','334',403,3500),
('2026-11-01','UNC0001002','641024',403,6000),
('2026-11-01','UNC0001003','641004',403,1950),
('2026-11-02','CTNB00001','1122',405,0),
('2026-11-03','CTNB00010','1122',405,0),
('2026-11-04','UNC0001004','641024',403,9600),
('2026-11-04','UNC0001004','635',405.63,0),
('2026-11-04','UNC0001005','641024',403,5432),
('2026-11-04','UNC0001005','635',405.63,0),
('2026-11-04','UNC0001006','641024',403,450),
('2026-11-04','UNC0001006','635',405.63,0),
('2026-11-05','UNC0001007','641024',403,5000),
('2026-11-05','UNC0001007','635',405.63,0),
('2026-11-05','UNC0001008','641024',403,7000),
('2026-11-05','UNC0001008','635',405.63,0),
('2026-11-07','UNC0001009','641024',403,1598),
('2026-11-07','UNC0001009','635',405.63,0),
('2026-11-09','CTNB00016','1122',405,0),
('2026-11-09','UNC0001010','641024',403,2630),
('2026-11-09','UNC0001010','635',405.02,0),
('2026-11-09','UNC0001011','641004',403,28800),
('2026-11-09','UNC0001011','635',405.02,0),
('2026-11-09','UNC0001012','641024',403,4400),
('2026-11-09','UNC0001012','635',405.02,0),
('2026-11-09','UNC0001013','641004',403,201000),
('2026-11-09','UNC0001013','635',405.02,0),
('2026-11-10','UNC0001014','641024',403,945),
('2026-11-10','UNC0001014','635',405.02,0),
('2026-11-12','CTNB00034','1122',405,0),
('2026-11-12','UNC0001015','641024',403,2500),
('2026-11-12','UNC0001015','635',405,0),
('2026-11-12','UNC0001016','641004',403,1950),
('2026-11-12','UNC0001016','635',405,0),
('2026-11-12','UNC0001017','641004',403,60800),
('2026-11-12','UNC0001017','635',405,0),
('2026-11-13','UNC0001018','641024',403,450),
('2026-11-13','UNC0001018','635',405,0),
('2026-11-14','CTNB00040','1122',405,0),
('2026-11-14','UNC0001019','641024',403,14990),
('2026-11-14','UNC0001019','635',404.99,0),
('2026-11-14','UNC0001020','641024',403,3500),
('2026-11-14','UNC0001020','635',404.99,0),
('2026-11-19','CTNB00048','1122',405,0),
('2026-11-19','UNC0001021','641024',403,5000),
('2026-11-19','UNC0001021','635',405,0),
('2026-11-19','UNC0001022','641004',403,28800),
('2026-11-19','UNC0001022','635',405,0),
('2026-11-19','UNC0001023','641024',403,450),
('2026-11-19','UNC0001023','635',405,0),
('2026-11-21','CTNB00062','1122',405,0),
('2026-11-23','UNC0001024','641024',403,8000),
('2026-11-23','UNC0001024','635',405,0),
('2026-11-23','UNC0001025','641024',403,4590),
('2026-11-23','UNC0001025','635',405,0),
('2026-11-23','UNC0001026','641024',403,3699.66),
('2026-11-23','UNC0001026','635',405,0),
('2026-11-23','UNC0001027','641004',403,1950),
('2026-11-23','UNC0001027','635',405,0),
('2026-11-24','UNC0001028','641004',403,450),
('2026-11-24','UNC0001028','635',405,0),
('2026-11-25','CTNB00070','1122',405,0),
('2026-11-26','UNC0001029','641024',403,26144.43),
('2026-11-26','UNC0001029','635',405,0),
('2026-11-27','UNC0001030','641004',403,60800),
('2026-11-27','UNC0001030','635',405,0),
('2026-11-27','UNC0001031','641024',403,4500),
('2026-11-27','UNC0001031','635',405,0),
('2026-11-27','UNC0001032','641024',403,1398),
('2026-11-27','UNC0001032','635',405,0),
('2026-11-27','UNC0001033','641024',403,377),
('2026-11-27','UNC0001033','635',405,0),
('2026-11-29','UNC0001034','641024',403,445),
('2026-11-29','UNC0001034','635',405,0),
('2026-11-30','CTNB00074','1122',405,0),
('2026-12-01','UNC0001050','641004',403,4680),
('2026-12-01','UNC0001050','635',405,0),
('2026-12-01','UNC0001051','641024',403,5000),
('2026-12-01','UNC0001052','641024',403,450),
('2026-12-01','UNC0001053','641024',403,93000),
('2026-12-02','CTNB00078','1122',404.91,0),
('2026-12-02','CTNB00078','515',404.91,0),
('2026-12-02','UNC0001054','641004',403,28800),
('2026-12-02','UNC0001054','635',405.82,0),
('2026-12-02','UNC0001055','641004',403,201000),
('2026-12-02','UNC0001055','635',405.82,0),
('2026-12-02','UNC0001056','641024',403,9300),
('2026-12-02','UNC0001056','635',405.82,0),
('2026-12-06','CTNB00082','1122',405,0),
('2026-12-07','UNC0001057','641004',403,60800),
('2026-12-07','UNC0001057','635',405.01,0),
('2026-12-07','UNC0001058','641024',403,5412),
('2026-12-07','UNC0001058','635',405.01,0),
('2026-12-07','UNC0001059','641024',403,4400),
('2026-12-07','UNC0001059','635',405.01,0),
('2026-12-07','UNC0001060','641024',403,1598),
('2026-12-07','UNC0001060','635',405.01,0);

-- 1. Khoản chi chính
update public.cash_txns t set currency = f.currency, amount = s.a, rate = s.rt
from bi_src s, public.cash_funds f
where f.name = 'Bianca' and t.fund_id = f.id and t.kind = 'chi' and t.day = s.d and split_part(t.note, ' · ', 1) = s.no
  and s.tk not in ('635', '515', '1122') and s.a > 0 and abs(t.vnd - s.a * s.rt) < 1;

-- 2. Chênh lệch tỷ giá (TK 635): số VNĐ = Peso khoản chính × (tỷ giá thực tế − tỷ giá ghi sổ)
update public.cash_txns t set currency = f.currency, amount = 0, rate = s.rt
from bi_src s, bi_src m, public.cash_funds f
where f.name = 'Bianca' and t.fund_id = f.id and t.kind = 'chi' and t.day = s.d and split_part(t.note, ' · ', 1) = s.no
  and s.tk = '635' and m.d = s.d and m.no = s.no and m.tk not in ('635', '515', '1122') and m.a > 0
  and abs(t.vnd - m.a * (s.rt - m.rt)) < 1;

-- 3. Lãi tỷ giá (TK 515)
update public.cash_txns t set currency = f.currency, amount = 0, rate = s.rt
from bi_src s, public.cash_funds f
where f.name = 'Bianca' and t.fund_id = f.id and t.kind = 'thu' and t.day = s.d and split_part(t.note, ' · ', 1) = s.no
  and s.tk = '515' and t.vnd < 1000000;

-- 4. Tiền chuyển sang Bianca: số Peso Bianca thực nhận
do $$
begin
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'cash_txns' and column_name = 'amount_to') then
    execute $q$
      update public.cash_txns t set amount_to = round(t.vnd / s.rt, 2)
      from bi_src s, public.cash_funds f
      where f.name = 'Bianca' and t.fund_to = f.id and t.kind = 'chuyen' and t.day = s.d and split_part(t.note, ' · ', 1) = s.no
        and s.tk = '1122' and s.rt > 0
    $q$;
  end if;
end $$;

-- Tóm tắt
with f as (select id from public.cash_funds where name = 'Bianca'),
w as (select t.* from public.cash_txns t, f where t.fund_id = f.id and t.day between '2026-11-01' and '2026-12-07')
select 'Khoản chi đã ghi Peso' as muc, count(*)::text as so_dong, translate(to_char(sum(amount), 'FM999,999,990.00'), ',.', '.,') as peso from w where kind = 'chi' and amount > 0 and currency <> 'VND'
union all select 'Dòng chênh lệch tỷ giá (0 Peso)', count(*)::text, null from w where kind = 'chi' and amount = 0 and currency <> 'VND'
union all select 'Khoản chi trên web CHƯA có Peso', count(*)::text, null from w where kind = 'chi' and (currency = 'VND' or amount is null)
union all select 'Dòng trong file chưa thấy trên web: ' || s.no || ' ngày ' || to_char(s.d, 'DD/MM/YYYY'), '', translate(to_char(s.a, 'FM999,999,990.00'), ',.', '.,')
  from bi_src s where s.tk not in ('635', '515', '1122') and s.a > 0
  and not exists (select 1 from w where w.kind = 'chi' and w.day = s.d and split_part(w.note, ' · ', 1) = s.no and abs(w.vnd - s.a * s.rt) < 1);
