-- Vai trò "Kế toán viên" (ke_toan_vien).
--   Xem: Nhập xuất tồn (tonkho), Dòng tiền → chỉ Sổ thu chi, Kế hoạch công việc (việc của mình).
--   Được: thêm / sửa giao dịch thu chi; nhập phiếu kho (nhập, chuyển, điều chỉnh), gửi phiếu kiểm kho chờ kế toán duyệt;
--         lấy phiếu nhập / ảnh từ POS.
--   KHÔNG được: xoá bất kỳ dữ liệu, chứng từ nào (chặn ở mọi bảng); duyệt kiểm kho; sửa quỹ, combo, gộp mã;
--         xem đơn hàng, kết quả kinh doanh, chi phí ads, KPI bán hàng, cài đặt.
-- Chặn bằng quyền database (RLS), không chỉ ẩn trên giao diện.
-- Lệnh "commit" ngay sau khi thêm vai trò là bắt buộc: Postgres chỉ cho dùng giá trị mới sau khi đã chốt.
-- Chạy lại nhiều lần không lỗi (dòng cảnh báo "there is no transaction in progress" là bình thường).

alter type public.app_role add value if not exists 'ke_toan_vien';
commit;

begin;

-- ---------- 1. Phạm vi xem đơn: kế toán viên không thấy đơn hàng nào, dù admin chọn phạm vi gì ----------
create or replace function public.my_scope() returns table (scope text, project_ids text[], team_id text, staff_id text)
language sql stable security definer set search_path = public as $$
  select case when p.role = 'ke_toan_vien' then 'none' else p.scope end, p.project_ids, p.team_id, p.staff_id
  from public.profiles p where p.id = auth.uid() and p.role is not null
$$;

-- ---------- 2. Cấm xoá ở MỌI bảng (chính sách "restrictive": cộng thêm điều kiện, không mở thêm quyền) ----------
do $$ declare t text; begin
  for t in select tablename from pg_tables where schemaname = 'public' and rowsecurity loop
    execute format('drop policy if exists %I on public.%I', t || '_no_del_ktv', t);
    execute format('create policy %I on public.%I as restrictive for delete to authenticated using (not (select public.has_role(''ke_toan_vien'')))', t || '_no_del_ktv', t);
  end loop;
end $$;

-- ---------- 3. Cấm đọc / ghi các bảng không thuộc việc của kế toán viên ----------
do $$ declare t text; begin
  foreach t in array array['orders', 'order_lines', 'order_daily', 'order_daily_dirty', 'ad_spend', 'fb_ad_accounts', 'fb_campaign_map',
    'fb_campaign_spend', 'fb_name_map', 'fb_sync_state', 'pl_other', 'ship_fees', 'ffm_units', 'kpi_settings', 'ad_wallets',
    'ad_wallet_ticks', 'sync_runs', 'cash_txns_trash', 'pos_shops'] loop
    if to_regclass('public.' || t) is not null then
      execute format('drop policy if exists %I on public.%I', t || '_no_ktv', t);
      execute format('create policy %I on public.%I as restrictive for all to authenticated using (not (select public.has_role(''ke_toan_vien''))) with check (not (select public.has_role(''ke_toan_vien'')))', t || '_no_ktv', t);
    end if;
  end loop;
end $$;

-- ---------- 4. Sổ thu chi: đọc, thêm, sửa (không xoá); quỹ chỉ đọc ----------
drop policy if exists cash_txns_ktv_read on public.cash_txns;
create policy cash_txns_ktv_read on public.cash_txns for select to authenticated using ((select public.has_role('ke_toan_vien')));
drop policy if exists cash_txns_ktv_ins on public.cash_txns;
create policy cash_txns_ktv_ins on public.cash_txns for insert to authenticated with check ((select public.has_role('ke_toan_vien')));
drop policy if exists cash_txns_ktv_upd on public.cash_txns;
create policy cash_txns_ktv_upd on public.cash_txns for update to authenticated
  using ((select public.has_role('ke_toan_vien'))) with check ((select public.has_role('ke_toan_vien')));
drop policy if exists cash_funds_ktv_read on public.cash_funds;
create policy cash_funds_ktv_read on public.cash_funds for select to authenticated using ((select public.has_role('ke_toan_vien')));

-- ---------- 5. Kho: đọc số liệu kho, nhập phiếu kho (không xoá) ----------
do $$ declare t text; begin
  foreach t in array array['stock_moves', 'stock_counts', 'stock_count_drafts', 'stock_kits', 'product_alias', 'purchases', 'cost_monthly', 'pos_products'] loop
    if to_regclass('public.' || t) is not null then
      execute format('drop policy if exists %I on public.%I', t || '_ktv_read', t);
      execute format('create policy %I on public.%I for select to authenticated using ((select public.has_role(''ke_toan_vien'')))', t || '_ktv_read', t);
    end if;
  end loop;
end $$;
drop policy if exists stock_moves_ktv_ins on public.stock_moves;
create policy stock_moves_ktv_ins on public.stock_moves for insert to authenticated with check ((select public.has_role('ke_toan_vien')));

-- ---------- 6. Các hàm của trang Nhập xuất tồn / Sổ thu chi: thêm kế toán viên vào danh sách được dùng ----------
-- Chỉ các hàm xem số liệu, gửi phiếu kiểm kho, chuyển kho và tổng hợp thu chi. KHÔNG thêm vào: duyệt / từ chối kiểm kho,
-- lưu thẳng số kiểm kho, gộp / bỏ gộp mã, đặt mốc hàng hoàn, sửa quỹ, tải file thay sổ thu chi, ví quảng cáo.
do $$ declare r record; d text; n int := 0; begin
  for r in select p.oid from pg_proc p join pg_namespace s on s.oid = p.pronamespace
           where s.nspname = 'public' and p.proname in ('sees_cost', 'admin_cost_overview', 'stock_kit_list_all', 'stock_nhap_totals_all',
             'stock_pos_warehouses', 'stock_since', 'stock_flow', 'stock_ledger', 'stock_ledger_orders', 'stock_count_submit',
             'stock_transfer', 'cash_summary') loop
    d := pg_get_functiondef(r.oid);
    if position('ke_toan_vien' in d) = 0 and position('''ke_toan''' in d) > 0 then
      execute replace(d, '''ke_toan''', '''ke_toan'', ''ke_toan_vien''');
      n := n + 1;
    end if;
  end loop;
  raise notice 'Đã mở quyền kế toán viên cho % hàm', n;
end $$;

-- Rút lại phiếu kiểm kho đang chờ duyệt = xoá phiếu: kế toán viên không được (nhờ kế toán từ chối phiếu thay vì rút).
do $$ declare d text; begin
  d := pg_get_functiondef('public.stock_count_withdraw(bigint)'::regprocedure);
  if position('ke_toan_vien' in d) = 0 then
    execute replace(d, 'created_by = (select auth.uid())', '(created_by = (select auth.uid()) and coalesce((select public.my_role())::text, '''') <> ''ke_toan_vien'')');
  end if;
end $$;

commit;
