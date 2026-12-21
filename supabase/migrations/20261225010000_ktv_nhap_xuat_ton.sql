-- SỬA LỖI: kế toán viên mở Báo cáo nhập xuất tồn chỉ thấy đầu kỳ / cuối kỳ, các cột nhập, xuất, hoàn, chênh lệch đều 0.
-- Nguyên nhân: file 20261223200000_nhap_xuat_ton_nhanh.sql viết lại hàm tính nhập xuất (stock_flow) từ bản cũ, làm mất
-- quyền xem của kế toán viên mà 20261223010000_ke_toan_vien.sql đã thêm.
-- File này thêm lại kế toán viên vào danh sách được xem (chỉ xem; quyền sửa / xoá không đổi), không đổi cách tính.
-- Chạy SAU 20261223230000_kho_sach_ma_mau_ma.sql. Chạy lại nhiều lần không lỗi.

begin;

do $$
declare f text; d text; d2 text; n int := 0;
begin
  if to_regprocedure('public.stock_vkey(text)') is null then
    raise exception 'Chạy file 20261223230000_kho_sach_ma_mau_ma.sql trước, rồi chạy lại file này. (Chưa thay đổi gì.)';
  end if;
  foreach f in array array['public.stock_flow_old(text,date,date)', 'public.stock_flow_new(text,date,date)',
                           'public.stock_ledger(text,date,date)', 'public.stock_ledger_orders(text,text,date,text)'] loop
    if to_regprocedure(f) is null then continue; end if;
    d := pg_get_functiondef(f::regprocedure);
    if position('ke_toan_vien' in d) > 0 then continue; end if;   -- đã có kế toán viên
    d2 := replace(d, '''quan_ly'', ''ke_toan'')', '''quan_ly'', ''ke_toan'', ''ke_toan_vien'')');
    if d2 = d then
      raise exception 'Hàm % có dạng khác dự kiến, chưa sửa được - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.', f;
    end if;
    execute d2; n := n + 1;
  end loop;
  raise notice 'Đã thêm kế toán viên cho % hàm', n;
end $$;

commit;
