-- Vai trò Vận đơn: được LẬP 3 loại phiếu kho: Nhập kho, Chuyển kho, Điều chỉnh tồn.
--   * Chỉ thêm phiếu mới, mang tên chính mình. Không sửa, không xoá phiếu; không kiểm cả kho, không gộp mã, không cấu hình kho.
--   * Số tiền (giá vốn, giá trị tồn) vẫn khoá như trước.
-- Quyền của các vai trò khác không đổi. Chạy lại nhiều lần không lỗi. Cần chạy sau file 20261228010000_van_don_xem_kho_mua_hang.sql.
begin;

-- Nhập kho, Điều chỉnh tồn. Phiếu chuyển kho phải đi qua hàm stock_transfer để luôn đủ hai kho.
drop policy if exists stock_moves_vd_ins on public.stock_moves;
create policy stock_moves_vd_ins on public.stock_moves for insert to authenticated
  with check ((select public.has_role('van_don')) and kind in ('nhap', 'dieu_chinh')
              and created_by = (select auth.uid()) and source_id is null and transfer_id is null);

-- Chuyển kho: thêm 'van_don' vào danh sách vai trò, trên đúng bản đang chạy.
do $do$
declare r regprocedure := to_regprocedure('public.stock_transfer(date,text,text,jsonb,text,text)'); d text; e text;
begin
  if r is null then raise exception 'Chưa có hàm stock_transfer trên máy chủ, chưa sửa gì. Gửi dòng này cho người hỗ trợ.'; end if;
  d := pg_get_functiondef(r);
  if position('''van_don''' in d) > 0 then return; end if;
  e := regexp_replace(d, '(has_role\([^)]*''ke_toan'')', '\1, ''van_don''');
  if e = d then raise exception 'Hàm stock_transfer trên máy chủ khác bản dự kiến, chưa sửa gì. Gửi dòng này cho người hỗ trợ.'; end if;
  execute e;
end $do$;
commit;
notify pgrst, 'reload schema';

select 'Vận đơn đã lập được phiếu Nhập kho, Chuyển kho, Điều chỉnh tồn' as ket_qua,
       (select count(*) from public.profiles where role::text = 'van_don') as so_tai_khoan_van_don;
