-- Tồn kho: chỉ mục cho đơn chờ gửi (chưa rời kho, không huỷ / xoá) - bảng Tồn kho tìm đơn chờ gửi không phải đọc cả 60 ngày đơn.
-- Postgres tự thêm / bớt đơn khỏi chỉ mục khi đơn đổi trạng thái, nên không bao giờ lệch.
-- "concurrently": tạo trong lúc web vẫn ghi đơn bình thường (không khoá). Vì vậy file chỉ có đúng MỘT lệnh, chạy riêng.
-- Nếu SQL Editor báo mất kết nối giữa chừng: chạy supabase/checks/kiem_tra_tong_hop.sql để xem chỉ mục đã dùng được chưa.
-- Chạy sau 20261223190000_ton_kho_nhanh.sql (hoặc bất kỳ lúc nào). Chạy lại nhiều lần không lỗi.
create index concurrently if not exists orders_pending_ins on public.orders (inserted_at)
  where coalesce(status, 0) not in (2,3,4,5,15,16,6,7);
