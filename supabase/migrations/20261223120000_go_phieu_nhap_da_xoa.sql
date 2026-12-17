-- Phiếu nhập kho đã XOÁ trên POS: gỡ khỏi web khi bấm "Lấy phiếu nhập từ POS" / "Cập nhật hàng nhập từ POS".
-- POS không trả lại phiếu đã xoá nên web không biết để gỡ. Cách làm:
--   * stock_moves.source_shop: phiếu nhập lấy từ shop POS nào (ghi khi lấy phiếu; phiếu lấy trước đây để trống,
--     lần lấy lại toàn bộ tiếp theo sẽ tự điền).
--   * stock_purchases_prune(mã các phiếu POS còn trả về, các shop đã đọc hết, đã đọc hết mọi shop?):
--     xoá dòng nhập "pos:<mã phiếu>" của các shop đã đọc mà POS không còn trả về. Dòng chưa rõ shop chỉ xoá khi đã đọc hết mọi shop.
--     Shop đang tắt / chưa có khoá POS không bị đụng tới.
-- Chỉ chức năng máy chủ (service_role) gọi được. Không đụng phiếu nhập tay trên web.
-- Chạy sau 20261223080000_kho_theo_shop.sql. Chạy lại nhiều lần không lỗi.

begin;

alter table public.stock_moves add column if not exists source_shop text;

-- Lấy phiếu nhập: ghi thêm shop của phiếu.
do $$
declare d text; d2 text;
begin
  d := pg_get_functiondef('public.stock_import_purchases(text,jsonb)'::regprocedure);
  if position('source_shop' in d) = 0 then
    d2 := replace(d, 'created_by_name, source_id, created_at)', 'created_by_name, source_id, source_shop, created_at)');
    d2 := replace(d2, '''pos:'' || p.id,', '''pos:'' || p.id, p_shop,');
    if d2 = d or position('source_shop' in d2) = 0 or position('p.id, p_shop,' in d2) = 0 then
      raise exception 'Hàm stock_import_purchases có dạng khác dự kiến, chưa đổi được. Báo lại cho người làm web.';
    end if;
    execute d2;
  end if;
end $$;

drop function if exists public.stock_purchases_prune(text[]);
create or replace function public.stock_purchases_prune(p_ids text[], p_shops text[], p_all boolean) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if coalesce(cardinality(p_ids), 0) = 0 or coalesce(cardinality(p_shops), 0) = 0 then return 0; end if;   -- thiếu danh sách thì không xoá gì
  with d as (
    delete from public.stock_moves m
     where m.source_id like 'pos:%' and m.kind = 'nhap'
       and (m.source_shop = any(p_shops) or (m.source_shop is null and coalesce(p_all, false)))
       and not exists (select 1 from unnest(p_ids) x where 'pos:' || x = m.source_id)
    returning m.source_id)
  select count(distinct source_id) into n from d;   -- số phiếu đã gỡ
  return n;
end $$;
revoke all on function public.stock_purchases_prune(text[], text[], boolean) from public, anon, authenticated;
grant execute on function public.stock_purchases_prune(text[], text[], boolean) to service_role;

commit;
notify pgrst, 'reload schema';
