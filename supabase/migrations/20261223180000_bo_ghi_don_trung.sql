-- Giảm việc ghi đơn từ POS: bỏ qua lần ghi đè mà KHÔNG làm đổi gì trong đơn.
--
-- Vì sao: POS đổi "giờ cập nhật" của đơn cả khi chỉ in lại phiếu, sửa ghi chú… nên mỗi lượt đồng bộ web nhận lại nhiều đơn
-- không đổi gì. Trước đây database vẫn ghi đè cả đơn (kèm dữ liệu gốc của POS) - tốn ổ đĩa, đây là phần nặng nhất khi đồng bộ.
--
-- Cách làm - an toàn tuyệt đối với lỗi "đơn đổi trạng thái mà web không cập nhật":
--   * Cách kéo đơn từ POS KHÔNG đổi (vẫn lọc theo giờ cập nhật trên POS, vẫn lùi 10 phút mỗi lần).
--   * Database vẫn tính đầy đủ mọi cột của đơn như cũ (trạng thái, COD, mã vận đơn, nhân sự, kênh, giá vốn…).
--   * Chỉ SAU KHI tính xong, nếu MỌI cột đều y hệt bản đang lưu (trừ giờ cập nhật / giờ đồng bộ) thì mới bỏ qua lần ghi.
--     Lệch dù 1 cột (đổi trạng thái, COD, mã vận đơn, tên khách…) thì ghi như cũ.
--   * Đơn đang chờ tính lại (sau khi sửa nhân sự / kênh / giá nhập) và lượt tính lại của web không bao giờ bị bỏ qua.
--   * Đơn bỏ qua giữ giờ cập nhật cũ: lần sau POS gửi lại thì web so lại từ đầu, không bao giờ bị "coi như đã có".
-- Chạy sau 20261223170000_tong_hop_san_pham.sql. Chạy lại nhiều lần không lỗi.

begin;

create or replace function public.order_skip_same() returns trigger
language plpgsql security definer set search_path = public as $$
declare since timestamptz;
begin
  -- Chỉ áp dụng cho lần POS gửi lại đơn (dữ liệu gốc có trong lần ghi); lượt tính lại của web không gửi dữ liệu gốc mới.
  if new.raw is not distinct from old.raw then return new; end if;
  -- Đơn đang chờ tính lại: ghi như cũ.
  if old.derived_at is null then return new; end if;
  since := coalesce((select (value->>'at')::timestamptz from public.app_settings where key = 'recompute_after'), '-infinity');
  if old.derived_at < since then return new; end if;
  -- So mọi cột sau khi đã tính (trừ giờ cập nhật trên POS, giờ đồng bộ, giờ tính); dữ liệu gốc so riêng, bỏ giờ cập nhật.
  if (to_jsonb(new) - array['raw', 'updated_at', 'synced_at', 'derived_at'])
       = (to_jsonb(old) - array['raw', 'updated_at', 'synced_at', 'derived_at'])
     and (new.raw - 'updated_at') is not distinct from (old.raw - 'updated_at') then
    return null;  -- không đổi gì: bỏ qua lần ghi này
  end if;
  return new;
end $$;
revoke all on function public.order_skip_same() from public, anon, authenticated;

-- Tên bắt đầu bằng "orders_zz" để chạy SAU các bước tính cột (orders_derive, orders_derive_utm - Postgres chạy theo thứ tự tên).
drop trigger if exists orders_zz_skip_same on public.orders;
create trigger orders_zz_skip_same before update on public.orders
  for each row execute function public.order_skip_same();

commit;
