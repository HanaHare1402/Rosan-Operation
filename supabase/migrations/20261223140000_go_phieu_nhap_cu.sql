-- Gỡ phiếu nhập đã xoá trên POS: cả những dòng lấy về TRƯỚC khi web ghi shop của phiếu.
-- Trước đây dòng chưa rõ shop chỉ được gỡ khi web đọc hết mọi shop POS; có shop đang tắt (VD shop Giáo dục)
-- thì không bao giờ gỡ được. Nay: dòng chưa rõ shop nằm ở kho đã chọn shop, và mọi shop của kho đó đều đã đọc hết,
-- thì cũng gỡ nếu POS không còn trả về phiếu đó.
-- Chỉ chức năng máy chủ (service_role) gọi được. Không đụng phiếu nhập tay trên web.
-- Chạy sau 20261223120000_go_phieu_nhap_da_xoa.sql. Chạy lại nhiều lần không lỗi.

begin;

alter table public.stock_moves add column if not exists source_shop text;

create or replace function public.stock_purchases_prune(p_ids text[], p_shops text[], p_all boolean) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if coalesce(cardinality(p_ids), 0) = 0 or coalesce(cardinality(p_shops), 0) = 0 then return 0; end if;   -- thiếu danh sách thì không xoá gì
  with d as (
    delete from public.stock_moves m
     where m.source_id like 'pos:%' and m.kind = 'nhap'
       and (m.source_shop = any(p_shops)
            or (m.source_shop is null and (coalesce(p_all, false)
                 or exists (select 1 from public.warehouses w
                             where w.id = m.wh_id and coalesce(cardinality(w.pos_shop_ids), 0) > 0
                               and w.pos_shop_ids <@ p_shops))))
       and not exists (select 1 from unnest(p_ids) x where 'pos:' || x = m.source_id)
    returning m.source_id)
  select count(distinct source_id) into n from d;   -- số phiếu đã gỡ
  return n;
end $$;
revoke all on function public.stock_purchases_prune(text[], text[], boolean) from public, anon, authenticated;
grant execute on function public.stock_purchases_prune(text[], text[], boolean) to service_role;

commit;
notify pgrst, 'reload schema';
