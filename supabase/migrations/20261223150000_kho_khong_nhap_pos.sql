-- Kho không lấy phiếu nhập từ POS (VD Kho Shopee: hàng vào kho bằng phiếu chuyển kho từ kho Gia dụng / kho Sách,
-- để kho gửi đi bị trừ tồn). Bật tuỳ chọn ở Cấu hình kho:
--   * phiếu nhập POS của kho đó không ghi vào web nữa (cả lần lấy tự động lẫn bấm tay);
--   * dòng nhập đã lấy từ POS trước đây của kho đó được gỡ ngay. Phiếu nhập / chuyển kho nhập tay trên web giữ nguyên.
--   * tắt tuỳ chọn: bấm "Cập nhật hàng nhập từ POS" để lấy lại.
-- Chạy sau 20261223130000_ma_mau_ma.sql. Chạy lại nhiều lần không lỗi.

begin;

alter table public.warehouses add column if not exists skip_pos_nhap boolean not null default false;

-- Lấy phiếu nhập: bỏ qua kho đã tắt nhập từ POS.
do $$
declare d text; d2 text;
begin
  d := pg_get_functiondef('public.stock_import_purchases(text,jsonb)'::regprocedure);
  if position('skip_pos_nhap' in d) = 0 then
    d2 := replace(d, 'where p.ok and p.wh_id is not null and',
      'where p.ok and p.wh_id is not null and not exists (select 1 from public.warehouses ws where ws.id = p.wh_id and ws.skip_pos_nhap) and');
    if d2 = d then raise exception 'Hàm stock_import_purchases có dạng khác dự kiến, chưa đổi được. Báo lại cho người làm web.'; end if;
    execute d2;
  end if;
end $$;

-- Bật tuỳ chọn: gỡ ngay các dòng nhập đã lấy từ POS của kho đó.
create or replace function public.stock_skip_pos_nhap_trg() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.skip_pos_nhap and not coalesce(old.skip_pos_nhap, false) then
    delete from public.stock_moves m where m.wh_id = new.id and m.kind = 'nhap' and m.source_id like 'pos:%';
  end if;
  return new;
end $$;
revoke all on function public.stock_skip_pos_nhap_trg() from public, anon, authenticated;

drop trigger if exists warehouses_skip_pos_nhap on public.warehouses;
create trigger warehouses_skip_pos_nhap after update of skip_pos_nhap on public.warehouses
  for each row execute function public.stock_skip_pos_nhap_trg();

commit;
notify pgrst, 'reload schema';
