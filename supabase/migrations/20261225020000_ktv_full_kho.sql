-- Kế toán viên (ke_toan_vien) có ĐỦ quyền như kế toán (ke_toan) ở phần Kho hàng / Nhập xuất tồn — kể cả XOÁ
-- (chủ dự án quyết định ngày 21/12/2026, thay quy định "kế toán viên không được xoá" cho riêng phần kho):
--   * phiếu kho: nhập, chuyển, điều chỉnh, sửa, XOÁ;
--   * kiểm kho: lưu số kiểm kho, duyệt / từ chối phiếu kiểm kho (không tự duyệt phiếu mình gửi — giữ như kế toán), rút phiếu, xoá số kiểm kho;
--   * combo, gộp / bỏ gộp mã, mốc hàng hoàn, điền mã mẫu mã đơn cũ;
--   * Cấu hình kho: thêm / sửa kho (XOÁ KHO vẫn chỉ admin và quản lý, như kế toán).
-- KHÔNG đổi: giá vốn (chỉ xem), sổ thu chi (thêm, sửa, không xoá), các phần khác.
-- Mọi quyền chặn bằng database (RLS / hàm), không chỉ ẩn trên web.
-- Chạy SAU 20261225000000_ke_toan_cau_hinh_kho.sql. Chạy lại nhiều lần không lỗi.

begin;

-- 1. Bỏ "cấm xoá" của kế toán viên ở các bảng kho (các bảng khác giữ nguyên).
do $$ declare t text; begin
  foreach t in array array['stock_moves', 'stock_counts', 'stock_count_drafts', 'stock_kits', 'product_aliases'] loop
    if to_regclass('public.' || t) is not null then
      execute format('drop policy if exists %I on public.%I', t || '_no_del_ktv', t);
    end if;
  end loop;
end $$;

-- 2. Quyền của bảng kho: chỗ nào kế toán được thì kế toán viên cũng được (sửa đúng các chính sách đang có).
do $$
declare p record; q text; c text; n int := 0;
begin
  for p in select * from pg_policies
           where schemaname = 'public' and permissive = 'PERMISSIVE'
             and tablename in ('stock_moves', 'stock_counts', 'stock_count_drafts', 'stock_kits', 'product_aliases', 'warehouses')
  loop
    q := p.qual; c := p.with_check;
    if coalesce(q, '') || coalesce(c, '') !~ '''ke_toan''::' or coalesce(q, '') || coalesce(c, '') ~ 'ke_toan_vien' then continue; end if;
    q := replace(replace(q, '''ke_toan''::app_role', '''ke_toan''::app_role, ''ke_toan_vien''::app_role'), '''ke_toan''::text', '''ke_toan''::text, ''ke_toan_vien''::text');
    c := replace(replace(c, '''ke_toan''::app_role', '''ke_toan''::app_role, ''ke_toan_vien''::app_role'), '''ke_toan''::text', '''ke_toan''::text, ''ke_toan_vien''::text');
    execute format('alter policy %I on public.%I', p.policyname, p.tablename)
         || case when q is not null then format(' using (%s)', q) else '' end
         || case when c is not null then format(' with check (%s)', c) else '' end;
    n := n + 1;
  end loop;
  raise notice 'Đã mở cho kế toán viên % chính sách bảng kho', n;
end $$;

-- 3. Các hàm của phần kho: thêm kế toán viên vào chỗ có kế toán.
do $$
declare f text; d text; d2 text; n int := 0;
begin
  -- Rút phiếu kiểm kho: bỏ điều kiện chặn kế toán viên (do 20261223010000_ke_toan_vien.sql thêm).
  if to_regprocedure('public.stock_count_withdraw(bigint)') is not null then
    d := pg_get_functiondef('public.stock_count_withdraw(bigint)'::regprocedure);
    d2 := replace(d, '(created_by = (select auth.uid()) and coalesce((select public.my_role())::text, '''') <> ''ke_toan_vien'')', 'created_by = (select auth.uid())');
    if d2 <> d then execute d2; end if;
  end if;
  -- Mọi bản (mọi bộ tham số) của các hàm kho có kiểm tra vai trò.
  for f in select p.oid::regprocedure::text from pg_proc p join pg_namespace s on s.oid = p.pronamespace
           where s.nspname = 'public' and p.proname in ('stock_count_approve', 'stock_count_reject', 'stock_count_withdraw', 'stock_count_save',
                                                       'stock_merge_codes', 'stock_unmerge_code', 'stock_set_ret_from', 'stock_vcode_backfill', 'stock_transfer') loop
    d := pg_get_functiondef(f::regprocedure);
    if position('ke_toan_vien' in d) > 0 or position('''ke_toan''' in d) = 0 then continue; end if;
    execute replace(d, '''ke_toan''', '''ke_toan'', ''ke_toan_vien''');
    n := n + 1;
  end loop;
  raise notice 'Đã mở cho kế toán viên % hàm kho', n;
end $$;

commit;
