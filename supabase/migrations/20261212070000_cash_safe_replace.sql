-- Sửa lỗi mất dữ liệu dòng tiền: cash_delete_imported(từ, đến) cũ xoá MỌI dòng tải từ file (mọi quỹ, mọi file, ví sàn,
-- chi phí ads tự động) trong khoảng ngày mỗi khi tải một file sổ thu chi có tích "Thay các dòng…".
-- Trang web mới chỉ xoá dòng của lần tải trước cùng tên file, cùng quỹ, và không gọi hàm này nữa.
-- Hàm cũ đổi thành báo lỗi để trang cũ còn mở trên máy nào đó không xoá được nữa.
-- Chạy lại nhiều lần không lỗi.

create or replace function public.cash_delete_imported(p_from date, p_to date)
returns int language plpgsql security definer set search_path = public as $$
begin
  raise exception 'Trang Dòng tiền đang là bản cũ. Bấm Ctrl+F5 để tải lại trang rồi tải file lại (bản mới không xoá dữ liệu của file khác).';
end $$;
revoke all on function public.cash_delete_imported(date, date) from public, anon;
grant execute on function public.cash_delete_imported(date, date) to authenticated;
