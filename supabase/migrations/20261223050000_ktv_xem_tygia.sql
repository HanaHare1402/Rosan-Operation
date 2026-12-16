-- Kế toán viên (ke_toan_vien) được XEM tỷ giá (trang Tỷ giá). Không được sửa, chốt hay mở chốt tỷ giá.
-- (Trang Giá vốn: kế toán viên đã xem được số liệu từ file 20261223010000_ke_toan_vien.sql, không cần thêm gì.)
-- Chạy sau 20261223010000_ke_toan_vien.sql. Chạy lại nhiều lần không lỗi; nếu database chưa có vai trò kế toán viên thì bỏ qua.
do $$ begin
  if exists (select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid where t.typname = 'app_role' and e.enumlabel = 'ke_toan_vien') then
    execute $f$
      create or replace function public.fx_can_read() returns boolean
      language sql stable security definer set search_path = public as
      $b$ select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien') $b$
    $f$;
    raise notice 'Đã cho kế toán viên xem tỷ giá';
  else
    raise notice 'Database chưa có vai trò kế toán viên: chạy file 20261223010000_ke_toan_vien.sql trước rồi chạy lại file này';
  end if;
end $$;
