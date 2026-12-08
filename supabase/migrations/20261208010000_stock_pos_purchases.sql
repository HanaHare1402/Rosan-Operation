-- Phiếu nhập kho kéo từ POS (Pancake) thành phiếu nhập trên web.
--   * stock_moves.source_id: 'pos:<mã phiếu trên POS>' cho phiếu kéo từ POS (phiếu nhập tay để trống).
--   * stock_import_purchases(): hàm pos gọi sau khi đọc phiếu nhập từ POS. Mỗi phiếu: xoá các dòng cũ của phiếu đó
--     rồi ghi lại (phiếu sửa / huỷ trên POS thì web theo). Kho của phiếu khớp theo "tên kho trên POS" đã gán ở
--     Tồn kho → Cấu hình kho; mã combo (VD "Steel Zip Tiesx30") được tách thành món lẻ giống lúc trừ đơn bán.
--     Ngày của phiếu tính theo múi giờ thị trường của shop.
--   * Tồn vẫn tính như cũ: số kiểm kho gần nhất + nhập (tay + POS) ± chuyển ± điều chỉnh − bán + hoàn;
--     phiếu có ngày trước ngày kiểm kho của kho đó không tính.
-- Chạy sau 20261208000000_sync_keep_recent.sql. Chạy lại nhiều lần không lỗi.

alter table public.stock_moves add column if not exists source_id text;
create index if not exists stock_moves_source on public.stock_moves (source_id) where source_id is not null;

create or replace function public.stock_import_purchases(p_shop text, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tz text; n_ok int; n_lines int; no_wh text[];
begin
  select coalesce(m.timezone, 'Asia/Ho_Chi_Minh') into tz
  from public.pos_shops s left join public.markets m on m.id = s.market_id where s.id = p_shop;
  tz := coalesce(tz, 'Asia/Ho_Chi_Minh');

  create temp table _pp on commit drop as
  select r.id, r.display_id, coalesce(r.ok, false) as ok, btrim(coalesce(r.wh_name, '')) as wh_name, r.at, r.by_name, r.items,
         (select w.id from public.warehouses w
           where w.active and lower(btrim(coalesce(r.wh_name, ''))) = any(array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> ''))
           order by w.sort, w.name limit 1) as wh_id
  from jsonb_to_recordset(coalesce(p_rows, '[]'::jsonb))
       as r(id text, display_id text, ok boolean, wh_name text, at timestamptz, by_name text, items jsonb)
  where coalesce(r.id, '') <> '';

  delete from public.stock_moves m using _pp p where m.source_id = 'pos:' || p.id;

  insert into public.stock_moves (day, wh_id, kind, product_key, code, name, qty, note, created_by_name, source_id, created_at)
  select (coalesce(p.at, now()) at time zone tz)::date, p.wh_id, 'nhap', lower(btrim(x.code)), btrim(x.code),
         max(case when lower(btrim(x.code)) = lower(btrim(i->>'code')) then i->>'name' end),
         sum(coalesce((i->>'qty')::numeric, 0) * x.qty),
         'POS · phiếu nhập #' || coalesce(p.display_id, ''), max(p.by_name), 'pos:' || p.id,
         coalesce(p.at, now())   -- giờ làm phiếu trên POS, để danh sách phiếu xếp đúng thứ tự thời gian
  from _pp p
  cross join lateral jsonb_array_elements(coalesce(p.items, '[]'::jsonb)) i
  cross join lateral public.stock_parts(i->>'code') x
  where p.ok and p.wh_id is not null and coalesce(btrim(x.code), '') <> '' and coalesce((i->>'qty')::numeric, 0) > 0
  group by p.id, p.display_id, p.at, p.wh_id, lower(btrim(x.code)), btrim(x.code);
  get diagnostics n_lines = row_count;

  select count(*) filter (where ok and wh_id is not null),
         array_agg(distinct wh_name) filter (where ok and wh_id is null and wh_name <> '')
    into n_ok, no_wh from _pp;
  return jsonb_build_object('purchases', n_ok, 'lines', n_lines, 'no_wh', coalesce(to_jsonb(no_wh), '[]'::jsonb));
end $$;
revoke all on function public.stock_import_purchases(text, jsonb) from public, anon, authenticated;
grant execute on function public.stock_import_purchases(text, jsonb) to service_role;
