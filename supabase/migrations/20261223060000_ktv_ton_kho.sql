-- Kế toán viên (ke_toan_vien) xem được số tồn kho và GIÁ TRỊ tồn trên trang Nhập xuất tồn.
-- Lỗi cũ: hàm stock_report (nguồn số tồn + giá vốn của trang) chưa có kế toán viên trong danh sách được xem,
-- nên kế toán viên chỉ thấy số lượng nhập / xuất mà không có giá trị.
-- Chỉ thêm kế toán viên vào danh sách, không đổi cách tính. Kế toán viên vẫn không sửa / xoá được gì ở đây.
-- Chạy SAU 20261223010000_ke_toan_vien.sql và 20261223040000_speed_rpc.sql. Chạy lại nhiều lần không lỗi.
do $$ declare d text; begin
  if not exists (select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid where t.typname = 'app_role' and e.enumlabel = 'ke_toan_vien') then
    raise notice 'Database chưa có vai trò kế toán viên: chạy file 20261223010000_ke_toan_vien.sql trước rồi chạy lại file này';
    return;
  end if;
  d := pg_get_functiondef('public.stock_report()'::regprocedure);
  if position('ke_toan_vien' in d) = 0 and position('''ke_toan''' in d) > 0 then
    execute replace(d, '''ke_toan''', '''ke_toan'', ''ke_toan_vien''');
    raise notice 'Đã cho kế toán viên xem tồn kho và giá trị tồn';
  else
    raise notice 'Kế toán viên đã xem được tồn kho từ trước, không cần đổi';
  end if;
end $$;
