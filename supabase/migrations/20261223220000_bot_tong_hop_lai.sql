-- Giảm tải: file 20261223210000_sua_ton_kho_theo_shop_mau_ma.sql bắt tổng hợp lại hàng gửi / hoàn của MỌI ngày, MỌI shop.
-- Việc đó chạy ngầm sau mỗi lượt đồng bộ đơn, dùng ổ đĩa của database rất nhiều nên các màn khác (Tổng quan…) bị chậm / quá giờ.
--
-- Thực ra chỉ shop của kho bật "Lấy mã hàng theo mã mẫu mã" mới cần tổng hợp lại (để có mã mẫu mã);
-- kho khác không dùng mã mẫu mã nên bảng tổng hợp cũ vẫn đúng. File này:
--   1. Bỏ khỏi danh sách chờ các (ngày, shop) không thuộc kho bật mã mẫu mã.
--   2. Sau này bật mã mẫu mã / đổi shop / đổi tên kho của một kho đang bật → tự xếp lại các shop của kho đó (chỉ shop đó).
-- Không đổi cách tính số. Tồn kho / Nhập xuất tồn vẫn dùng cách cũ (đúng) cho tới khi tổng hợp xong và đã chạy file kiểm tra.
-- Chạy sau 20261223210000_sua_ton_kho_theo_shop_mau_ma.sql. Chạy lại nhiều lần không lỗi.

begin;
set local statement_timeout = '2min';

-- Shop cần có mã mẫu mã trong bảng tổng hợp: shop đã gán cho kho bật mã mẫu mã, hoặc (kho chưa gán shop) shop có đơn ghi tên kho đó.
create or replace function public.stock_vc_shops() returns setof text
language sql stable security definer set search_path = public as $$
  select s from public.warehouses w, unnest(w.pos_shop_ids) s where w.code_variant
  union
  select distinct r.shop_id from public.stock_ship_daily r
  join public.warehouses w on w.code_variant and cardinality(w.pos_shop_ids) = 0
   and r.wh = any(array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> ''))
$$;
revoke all on function public.stock_vc_shops() from public, anon, authenticated;

-- 1. Danh sách chờ: chỉ giữ shop cần mã mẫu mã.
delete from public.stock_ship_dirty d
where d.shop_id not in (select s from public.stock_vc_shops() s where s is not null);

-- 2. Đổi cài đặt kho bật mã mẫu mã → xếp lại các shop của kho đó.
create or replace function public.stock_vc_mark() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.code_variant and (not coalesce(old.code_variant, false) or new.pos_shop_ids is distinct from old.pos_shop_ids
                           or new.pos_names is distinct from old.pos_names) then
    insert into public.stock_ship_dirty (day, shop_id)
    select distinct o.local_day, o.shop_id from public.orders o
    where o.local_day is not null and o.shop_id in (
      select s from unnest(new.pos_shop_ids) s
      union
      select distinct r.shop_id from public.stock_ship_daily r
      where cardinality(new.pos_shop_ids) = 0
        and r.wh = any(array(select lower(btrim(x)) from unnest(new.pos_names) x where btrim(x) <> '')))
    on conflict (day, shop_id) do nothing;
  end if;
  return null;
end $$;
revoke all on function public.stock_vc_mark() from public, anon, authenticated;
drop trigger if exists stock_vc_mark on public.warehouses;
create trigger stock_vc_mark after update of code_variant, pos_shop_ids, pos_names on public.warehouses
  for each row execute function public.stock_vc_mark();

commit;

-- Còn bao nhiêu (ngày, shop) chờ tổng hợp lại:
select count(*) as con_lai_ton_kho from public.stock_ship_dirty;
