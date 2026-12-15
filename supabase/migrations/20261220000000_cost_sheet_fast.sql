-- Tự cập nhật giá nhập từ Google Sheet: ghi nhanh, không bị "statement timeout".
-- Trước đây mỗi lần thêm / xoá dòng giá nhập, database đánh dấu tính lại ngay mọi đơn có sản phẩm đó trong cùng lệnh
-- → ghi nhiều dòng một lúc dễ quá 8 giây. Nay:
--   * cost_sheet_apply: ghi (xoá + thêm) dòng giá nhập mà KHÔNG đánh dấu đơn trong lúc ghi (nhanh).
--   * Sau đó chức năng cost-sheet gọi mark_orders_by_products theo từng nhóm nhỏ mã để đánh dấu đơn cần tính lại.
-- Tải file nhập hàng bằng tay ở Cài đặt → Giá vốn vẫn chạy như cũ.
-- Chạy lại nhiều lần không lỗi.

-- Bỏ qua bước đánh dấu đơn khi đang ghi qua cost_sheet_apply.
create or replace function public.recompute_on_purchases() returns trigger
language plpgsql security definer set search_path = public as $$
declare c text[] := '{}'; nm text[] := '{}';
begin
  if coalesce(current_setting('rosan.skip_mark', true), '') = 'on' then return null; end if;
  if tg_op in ('INSERT', 'UPDATE') then
    select coalesce(array_agg(code), '{}'), coalesce(array_agg(name_en), '{}') into c, nm from new_rows;
  end if;
  if tg_op in ('DELETE', 'UPDATE') then
    select c || coalesce(array_agg(code), '{}'), nm || coalesce(array_agg(name_en), '{}') into c, nm from old_rows;
  end if;
  perform public.mark_orders_by_products(c, nm, '{}');
  return null;
end $$;
revoke all on function public.recompute_on_purchases() from public, anon, authenticated;

-- Ghi dòng giá nhập tự lấy từ Google Sheet: xoá các id trong p_del, thêm các dòng trong p_add (bỏ qua dòng trùng row_hash).
-- Trả về số dòng đã thêm. Chỉ chức năng máy chủ (service_role) gọi được.
create or replace function public.cost_sheet_apply(p_add jsonb, p_del bigint[]) returns integer
language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  perform set_config('rosan.skip_mark', 'on', true);
  if coalesce(cardinality(p_del), 0) > 0 then delete from public.purchases where id = any(p_del); end if;
  insert into public.purchases (code, name, name_en, purchase_date, qty, unit_cost, currency, unit_cost_vnd, supplier, note, row_hash, imported_by)
  select x.code, x.name, x.name_en, x.purchase_date, x.qty, x.unit_cost, coalesce(x.currency, 'VND'), x.unit_cost_vnd, x.supplier, x.note, x.row_hash, null
  from jsonb_to_recordset(coalesce(p_add, '[]'::jsonb)) as x(code text, name text, name_en text, purchase_date date, qty numeric,
       unit_cost numeric, currency text, unit_cost_vnd numeric, supplier text, note text, row_hash text)
  where coalesce(x.code, '') <> '' and x.purchase_date is not null and x.unit_cost_vnd is not null
  on conflict (row_hash) do nothing;
  get diagnostics n = row_count;
  perform set_config('rosan.skip_mark', 'off', true);
  return n;
end $$;
revoke all on function public.cost_sheet_apply(jsonb, bigint[]) from public, anon, authenticated;
grant execute on function public.cost_sheet_apply(jsonb, bigint[]) to service_role;
grant execute on function public.mark_orders_by_products(text[], text[], text[]) to service_role;
