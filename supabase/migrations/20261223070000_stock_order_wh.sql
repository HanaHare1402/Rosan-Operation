-- Sổ chi tiết kho: cho biết mỗi đơn POS ghi KHO XUẤT nào và thuộc SHOP nào, để kiểm tra đơn có bị tính nhầm kho không.
-- stock_order_wh(mã đơn POS[]): [{id, shop, wh}] — wh là tên kho ghi trên đơn POS (web gán đơn vào kho có "Tên kho trên POS" trùng tên này).
-- Chỉ đọc. Ai xem được Nhập xuất tồn thì xem được (admin, lãnh đạo, quản lý, kế toán, kế toán viên). Chạy lại nhiều lần không lỗi.
create or replace function public.stock_order_wh(p_ids text[]) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', o.pos_order_id, 'shop', s.name, 'wh', o.warehouse) order by o.pos_order_id), '[]'::jsonb)
  from public.orders o
  left join public.pos_shops s on s.id = o.shop_id
  where o.pos_order_id = any(p_ids[1:200])
    and (select public.my_role())::text in ('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien', 'van_don')
$$;
revoke all on function public.stock_order_wh(text[]) from public, anon;
grant execute on function public.stock_order_wh(text[]) to authenticated;
