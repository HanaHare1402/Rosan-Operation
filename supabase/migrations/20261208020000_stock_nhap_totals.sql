-- Tổng nhập của từng sản phẩm trong từng kho, tính từ trước tới nay (phiếu nhập tay + phiếu nhập lấy từ POS),
-- để màn Tồn kho hiện cột "Tổng nhập" giống POS. Khác với phần "nhập" trong công thức tồn, vốn chỉ tính từ ngày kiểm kho.
-- Chạy sau 20261208010000_stock_pos_purchases.sql. Chạy lại nhiều lần không lỗi.

create or replace function public.stock_nhap_totals_all() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from (
    select m.wh_id, m.product_key, max(m.code) as code, max(m.name) as name, sum(m.qty) as total
    from public.stock_moves m
    where m.kind = 'nhap'
      -- So vai trò bằng chữ: chạy được cả khi database chưa có vai trò truong_rd.
      and (select public.my_role())::text in ('admin','lanh_dao','quan_ly','ke_toan','kho','truong_team','marketing','truong_rd')
    group by m.wh_id, m.product_key
  ) t
$$;
revoke all on function public.stock_nhap_totals_all() from public, anon;
grant execute on function public.stock_nhap_totals_all() to authenticated;
