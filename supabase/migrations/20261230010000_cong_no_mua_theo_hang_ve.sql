-- Công nợ mua hàng: mặc định ghi tiền hàng theo ngày hàng về kho (cột "Tiền hàng đã về"), thay cho ngày đặt hàng.
-- Chỉ đổi một lần; chạy lại không ghi đè lựa chọn đã sửa trong Thiết lập. Chạy sau 20261230000000_cong_no_mua_hang.sql.
begin;
do $$ begin
  if to_regclass('public.ap_partners') is null then raise exception 'Cần chạy file 20261230000000_cong_no_mua_hang.sql trước, rồi chạy lại file này.'; end if;
  if (select column_default from information_schema.columns where table_schema = 'public' and table_name = 'ap_partners' and column_name = 'goods_by') like '''dat''%' then
    update public.ap_partners set goods_by = 've' where goods_by = 'dat';
    alter table public.ap_partners alter column goods_by set default 've';
  end if;
end $$;
commit;
notify pgrst, 'reload schema';
select 'Đã đổi: ' || string_agg(id || ' ' || case goods_by when 've' then 'theo ngày hàng về' when 'dat' then 'theo ngày đặt' else 'không tính tiền hàng' end, ', ' order by sort) as ket_qua from public.ap_partners where not off;
