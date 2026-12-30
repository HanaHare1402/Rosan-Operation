-- Công nợ mua hàng, AFG: "Đã chuyển tiền" = khoản Chi của quỹ "AFG- Nhập hàng", khoản mục "Chi tiền nhập mua hàng" trong Sổ thu chi.
-- Chỉ điền khi AFG chưa nối Sổ thu chi; đã sửa trong Thiết lập thì giữ nguyên. Chạy sau 20261230000000_cong_no_mua_hang.sql. Chạy lại nhiều lần không lỗi.
begin;
do $$ declare f text; n int; begin
  if to_regclass('public.ap_partners') is null then raise exception 'Cần chạy file 20261230000000_cong_no_mua_hang.sql trước, rồi chạy lại file này.'; end if;
  select min(id), count(*) into f, n from public.cash_funds where regexp_replace(normalize(lower(name), NFC), '\s', '', 'g') = normalize('afg-nhậphàng', NFC);
  if n <> 1 then raise exception 'Tìm thấy % quỹ tên "AFG- Nhập hàng", cần đúng 1 quỹ. Kiểm tra lại tên quỹ ở Dòng tiền.', n; end if;
  update public.ap_partners set pay_fund = f, pay_cat = 'Chi tiền nhập mua hàng', pay_kw = ''
    where id = 'AFG' and pay_fund is null and btrim(pay_cat) = '' and btrim(pay_kw) = '';
end $$;
commit;
select p.name as nha_cung_cap, f.name as quy, p.pay_cat as khoan_muc, count(c.id) as so_khoan_thang_12, coalesce(sum(c.amt), 0) as so_te_thang_12, coalesce(sum(c.vnd), 0) as so_dong_thang_12
from public.ap_partners p left join public.cash_funds f on f.id = p.pay_fund
  left join lateral (select * from public.ap_cash(p.cur, p.pay_cat, p.pay_kw, p.pay_fund, '2026-12-01') where day <= '2026-12-31') c on true
where p.id = 'AFG' group by 1, 2, 3;
