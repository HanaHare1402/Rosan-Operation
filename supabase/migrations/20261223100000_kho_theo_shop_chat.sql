-- Trừ tồn theo ID cửa hàng (shop) POS cho CHẶT: đơn / phiếu nhập của shop đã được chọn cho một kho
-- thì CHỈ tính vào kho đó, không bao giờ rơi sang kho khác chỉ vì trùng "Tên kho trên POS".
--
-- Trước file này: kho chưa chọn shop vẫn bắt đơn theo tên kho ghi trên đơn, kể cả đơn của shop đã gán cho kho khác
-- → nếu tên trùng thì một đơn có thể bị trừ ở 2 kho. Nay cách gán theo tên chỉ áp dụng cho shop CHƯA gán kho nào.
--
-- Không đổi cách tính số. Chạy SAU 20261223080000_kho_theo_shop.sql. Chạy lại nhiều lần không lỗi.
-- Sau khi chạy: vào Kho hàng bấm "Lấy phiếu nhập từ POS" để phiếu nhập cũ được xếp lại đúng kho.

begin;

-- ---------- Các hàm tồn kho ----------
do $$
declare f text; d text; d2 text; n int := 0;
begin
  foreach f in array array['public.stock_flow(text,date,date)', 'public.stock_ledger(text,date,date)',
                           'public.stock_ledger_orders(text,text,date,text)', 'public.stock_report()', 'public.stock_since(text,date)'] loop
    if to_regprocedure(f) is null then continue; end if;
    d := pg_get_functiondef(f::regprocedure);
    if position('w2.pos_shop_ids' in d) > 0 then continue; end if;   -- đã đổi rồi
    if position('lower(btrim(o.warehouse)) = any(w.names) end' in d) = 0 then
      raise exception 'Hàm % chưa có phần gán kho theo shop: chạy file 20261223080000_kho_theo_shop.sql trước.', f;
    end if;
    d2 := replace(d, 'lower(btrim(o.warehouse)) = any(w.names) end',
      'lower(btrim(o.warehouse)) = any(w.names) and coalesce(o.shop_id, '''') <> all(array(select s2 from public.warehouses w2, unnest(w2.pos_shop_ids) s2)) end');
    execute d2; n := n + 1;
  end loop;
  raise notice 'Đã đổi % hàm tồn kho', n;
end $$;

-- ---------- Phiếu nhập từ POS ----------
do $$
declare d text; d2 text;
begin
  d := pg_get_functiondef('public.stock_import_purchases(text,jsonb)'::regprocedure);
  if position('w2.pos_shop_ids' in d) = 0 then
    if position('pos_shop_ids' in d) = 0 then
      raise exception 'Hàm stock_import_purchases chưa có phần gán kho theo shop: chạy file 20261223080000_kho_theo_shop.sql trước.';
    end if;
    d2 := replace(d, 'where btrim(x) <> '''')) end',
      'where btrim(x) <> '''')) and p_shop <> all(array(select s2 from public.warehouses w2, unnest(w2.pos_shop_ids) s2)) end');
    if d2 = d then raise exception 'Hàm stock_import_purchases có dạng khác dự kiến, chưa đổi được. Báo lại cho người làm web.'; end if;
    execute d2;
  end if;
end $$;

-- ---------- Bảng "Tên kho trên POS" (Cấu hình kho): chỉ còn tên kho từ shop chưa gán kho ----------
do $$
declare d text; d2 text;
begin
  if to_regprocedure('public.stock_pos_warehouses()') is null then return; end if;
  d := pg_get_functiondef('public.stock_pos_warehouses()'::regprocedure);
  if position('w2.pos_shop_ids' in d) = 0 then
    d2 := replace(d, 'and coalesce(o.warehouse, '''') <> ''''',
      'and coalesce(o.warehouse, '''') <> '''' and coalesce(o.shop_id, '''') <> all(array(select s2 from public.warehouses w2, unnest(w2.pos_shop_ids) s2))');
    if d2 <> d then execute d2; end if;
  end if;
end $$;

commit;
