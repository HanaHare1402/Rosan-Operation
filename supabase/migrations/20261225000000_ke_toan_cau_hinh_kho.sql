-- Kế toán (ke_toan) được vào Cài đặt → Cấu hình kho: thêm kho, sửa tên / tên kho trên POS / shop POS, bật "Không lấy phiếu
-- nhập từ POS", "Lấy mã hàng theo mã mẫu mã", ngừng dùng kho.
-- XOÁ kho vẫn chỉ admin và quản lý (xoá kho xoá luôn số kiểm kho, phiếu kho của kho đó). Kế toán viên không có quyền này.
-- Chạy lại nhiều lần không lỗi.

begin;

drop policy if exists warehouses_write on public.warehouses;
drop policy if exists warehouses_ins on public.warehouses;
create policy warehouses_ins on public.warehouses for insert to authenticated
  with check ((select public.has_role('admin', 'quan_ly', 'ke_toan')));
drop policy if exists warehouses_upd on public.warehouses;
create policy warehouses_upd on public.warehouses for update to authenticated
  using ((select public.has_role('admin', 'quan_ly', 'ke_toan'))) with check ((select public.has_role('admin', 'quan_ly', 'ke_toan')));
drop policy if exists warehouses_del on public.warehouses;
create policy warehouses_del on public.warehouses for delete to authenticated
  using ((select public.has_role('admin', 'quan_ly')));

commit;
