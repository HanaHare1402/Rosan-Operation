-- Cho trang Nhập xuất tồn / Giá vốn đọc tên sản phẩm trên POS (bảng pos_products) để khớp giá nhập theo tên tiếng Anh.
-- Vì sao: tên trong kho thường là tên tiếng Việt (VD "Kem Tẩy Lông Toàn Thân"), còn file nhập hàng ghi tên tiếng Anh
-- giống tên trên POS ("Body Hair Cream") → trước đây trang tồn kho không tìm ra giá vốn, giá trị tồn để "–".
-- Chỉ cho đọc; chỉ admin, quản lý, kế toán, lãnh đạo. Chạy lại nhiều lần không lỗi.
alter table public.pos_products enable row level security;
revoke all on public.pos_products from anon;
grant select on public.pos_products to authenticated;
drop policy if exists pos_products_read on public.pos_products;
create policy pos_products_read on public.pos_products for select to authenticated
  using ((select public.has_role('admin','quan_ly','ke_toan','lanh_dao')));
