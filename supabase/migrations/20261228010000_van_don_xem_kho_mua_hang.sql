-- Vai trò Vận đơn: được XEM Kho hàng, Nhập xuất tồn, Mua hàng. Không thêm, sửa, xoá được gì; không thấy số tiền nào.
--   * Kho hàng, Nhập xuất tồn: mở quyền đọc số lượng. Giá vốn, giá trị tồn vẫn khoá (sees_cost không có vận đơn).
--   * Mua hàng: bảng đơn đặt hàng vẫn khoá với vận đơn (có giá nhập, cước). Vận đơn đọc qua hàm po_view(),
--     hàm này chỉ trả mã hàng, số lượng, ngày, tình trạng, khiếu nại; không trả giá, tỷ giá, cước, link, ghi chú.
-- Quyền của các vai trò khác không đổi. Chạy lại nhiều lần không lỗi.
begin;
set local statement_timeout = '2min';

do $do$
declare t text;
begin
  foreach t in array array['stock_moves', 'stock_counts', 'stock_kits'] loop
    execute format('drop policy if exists %I on public.%I', t || '_vd_read', t);
    execute format('create policy %I on public.%I for select to authenticated using ((select public.has_role(''van_don'')))', t || '_vd_read', t);
  end loop;
end $do$;

-- Các hàm chỉ đọc của kho: thêm 'van_don' vào danh sách vai trò được xem, trên đúng bản đang chạy.
do $do$
declare f text; r regprocedure; d text; e text; ds text[] := array[
  'public.stock_report()', 'public.stock_known_products()', 'public.stock_kit_list_all()', 'public.stock_nhap_totals_all()', 'public.stock_pos_warehouses()',
  'public.stock_since(text,date)', 'public.stock_flow_old(text,date,date)', 'public.stock_flow_new(text,date,date)', 'public.stock_ledger(text,date,date)',
  'public.stock_ledger_orders(text,text,date,text)', 'public.stock_order_wh(text[])'];
begin
  foreach f in array ds loop
    r := to_regprocedure(f);
    -- Hàm phụ (tên kho trên POS trong sổ chi tiết): máy chủ chưa cài thì bỏ qua, web vẫn chạy bình thường.
    if r is null and f like '%stock_order_wh%' then continue; end if;
    if r is null then raise exception 'Chưa có hàm % trên máy chủ, chưa sửa gì. Gửi dòng này cho người hỗ trợ.', f; end if;
    d := pg_get_functiondef(r);
    if position('''van_don''' in d) > 0 then continue; end if;
    e := regexp_replace(d, '(''ke_toan''(\s*,\s*''ke_toan_vien'')?)(?=\s*[,)])', '\1, ''van_don''', 'g');
    if e = d then raise exception 'Hàm % trên máy chủ khác bản dự kiến, chưa sửa gì. Gửi dòng này cho người hỗ trợ.', f; end if;
    execute e;
  end loop;
end $do$;

create or replace function public.po_view() returns jsonb
language sql stable security definer set search_path = public as $$
  select case when public.has_role('admin', 'ke_toan', 'ke_toan_vien', 'van_don') then jsonb_build_object(
    'orders', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'code', o.code, 'attr', o.attr, 'order_date', o.order_date, 'eta', o.eta,
        'buyer', o.buyer, 'shipper', o.shipper, 'status', o.status, 'qty', o.qty, 'unit', o.unit, 'sell_unit', o.sell_unit, 'set_size', o.set_size,
        'sell_checked', o.sell_checked, 'recv_date', o.recv_date, 'qty_recv', o.qty_recv, 'claim_kind', o.claim_kind, 'claim_done', o.claim_done,
        'claim_qty', o.claim_qty) order by o.order_date desc, o.id desc) from public.po_orders o), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object('code', i.code, 'name_vi', i.name_vi, 'name_en', i.name_en)) from public.po_items i), '[]'::jsonb)) end
$$;
revoke all on function public.po_view() from public, anon;
grant execute on function public.po_view() to authenticated;
commit;
notify pgrst, 'reload schema';

select 'Đã mở quyền xem cho Vận đơn' as ket_qua, (select count(*) from public.profiles where role::text = 'van_don') as so_tai_khoan_van_don;
