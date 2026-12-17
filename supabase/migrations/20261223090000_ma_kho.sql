-- Danh mục kho: thêm MÃ KHO (VD "K PHI_ VUONG_SHOPEE") bên cạnh tên kho, giống danh mục kho trên POS.
-- Mã kho không trùng nhau (không phân biệt chữ hoa / thường). Kho cũ để trống, sửa ở Cài đặt → Cấu hình kho.
-- Chạy lại nhiều lần không lỗi.
alter table public.warehouses add column if not exists code text;
create unique index if not exists warehouses_code_uniq on public.warehouses (lower(btrim(code))) where coalesce(btrim(code), '') <> '';
