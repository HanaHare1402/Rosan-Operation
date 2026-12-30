-- Công nợ mua hàng, AFG: "Đã chuyển tiền" = khoản Chi của quỹ "AFG- Nhập hàng", gồm hai khoản mục "Chi tiền nhập mua hàng" và "Chi tiền vận chuyển hàng mua".
-- Ô "Hạng mục chi" trong Thiết lập giờ nhận nhiều khoản mục, cách nhau bằng dấu chấm phẩy.
-- Thay cho 20261230030000 (chưa chạy thì không cần chạy nữa; đã chạy cũng không sao). Đã tự sửa trong Thiết lập thì giữ nguyên.
-- Chạy sau 20261230000000_cong_no_mua_hang.sql. Chạy lại nhiều lần không lỗi.
begin;
do $$ declare f text; n int; d text; a text := 'normalize(lower(btrim(t.cat)), NFC) = normalize(lower(btrim(p_cat)), NFC)'; begin
  if to_regprocedure('public.ap_cash(text,text,text,text,date)') is null then raise exception 'Cần chạy file 20261230000000_cong_no_mua_hang.sql trước, rồi chạy lại file này.'; end if;
  d := pg_get_functiondef('public.ap_cash(text,text,text,text,date)'::regprocedure);
  if strpos(d, 'string_to_array(p_cat') = 0 then
    if strpos(d, a) = 0 then raise exception 'Phần tìm khoản chi khác bản đã biết, dừng lại để không làm hỏng. Gửi lại dòng này cho người hỗ trợ.'; end if;
    execute replace(d, a, 'normalize(lower(btrim(t.cat)), NFC) = any (select normalize(lower(btrim(c)), NFC) from unnest(string_to_array(p_cat, '';'')) c where btrim(c) <> '''')');
  end if;
  select min(id), count(*) into f, n from public.cash_funds where regexp_replace(normalize(lower(name), NFC), '\s', '', 'g') = normalize('afg-nhậphàng', NFC);
  if n <> 1 then raise exception 'Tìm thấy % quỹ tên "AFG- Nhập hàng", cần đúng 1 quỹ. Kiểm tra lại tên quỹ ở Dòng tiền.', n; end if;
  update public.ap_partners set pay_fund = f, pay_cat = 'Chi tiền nhập mua hàng; Chi tiền vận chuyển hàng mua'
    where id = 'AFG' and btrim(pay_kw) = '' and ((pay_fund is null and btrim(pay_cat) = '') or (pay_fund = f and pay_cat = 'Chi tiền nhập mua hàng'));
end $$;
commit;
select f.name as quy, coalesce(c.cat, '(không có khoản nào)') as khoan_muc, count(c.id) as so_khoan_thang_12, coalesce(sum(c.amt), 0) as so_te_thang_12, coalesce(sum(c.vnd), 0) as so_dong_thang_12
from public.ap_partners p left join public.cash_funds f on f.id = p.pay_fund
  left join lateral (select * from public.ap_cash(p.cur, p.pay_cat, p.pay_kw, p.pay_fund, '2026-12-01') where day <= '2026-12-31') c on true
where p.id = 'AFG' group by 1, 2 order by 2;
