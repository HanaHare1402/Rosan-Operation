-- Phân kho trên web theo SHOP của POS (giống danh sách cửa hàng trên Pancake POS):
-- mỗi kho trên web chọn một hoặc nhiều shop POS; đơn xuất / hoàn và phiếu nhập của shop nào thì tính vào kho đó.
-- Kho chưa chọn shop nào thì vẫn gán như cũ theo "Tên kho trên POS" ghi trên đơn / phiếu.
--
-- Lý do: trước đây chỉ so TÊN kho ghi trên đơn / phiếu POS, nên kho trùng tên giữa các shop (hoặc khai nhầm tên)
-- làm hàng của shop này bị tính vào kho khác (VD phiếu nhập ở shop Shopee lại vào Kho gia dụng).
--
-- Không đổi cách tính số. Chỉ đổi điều kiện "đơn / phiếu này thuộc kho nào" trong các hàm tồn kho.
-- Chạy SAU 20261223040000_speed_rpc.sql và 20261223060000_ktv_ton_kho.sql. Chạy lại nhiều lần không lỗi.
-- (Nếu sau này chạy lại file speed_rpc thì chạy lại file này và file ktv_ton_kho.)
-- Sau khi chạy: vào Cài đặt → Cấu hình kho chọn shop cho từng kho, rồi vào Kho hàng bấm "Lấy phiếu nhập từ POS"
-- để phiếu nhập cũ được xếp lại đúng kho.

begin;

alter table public.warehouses add column if not exists pos_shop_ids text[] not null default '{}';

-- ---------- Các hàm tồn kho: đơn thuộc kho theo shop (nếu kho đã chọn shop), không thì theo tên kho ----------
do $$
declare f text; d text; d2 text; n int := 0;
begin
  foreach f in array array['public.stock_flow(text,date,date)', 'public.stock_ledger(text,date,date)',
                           'public.stock_ledger_orders(text,text,date,text)', 'public.stock_report()', 'public.stock_since(text,date)'] loop
    if to_regprocedure(f) is null then continue; end if;
    d := pg_get_functiondef(f::regprocedure);
    if position('pos_shop_ids' in d) > 0 then continue; end if;   -- đã đổi rồi
    d2 := replace(d, 'where btrim(x) <> '''') as names', 'where btrim(x) <> '''') as names, coalesce(w.pos_shop_ids, ''{}''::text[]) as shops');
    d2 := replace(d2, 'lower(btrim(o.warehouse)) = any(w.names)',
                      '(case when cardinality(w.shops) > 0 then o.shop_id = any(w.shops) else lower(btrim(o.warehouse)) = any(w.names) end)');
    if d2 = d or position('w.shops' in d2) = 0 or position('lower(btrim(o.warehouse)) = any(w.names) end' in d2) = 0 then
      raise exception 'Hàm % có dạng khác dự kiến, chưa đổi được. Báo lại cho người làm web.', f;
    end if;
    execute d2; n := n + 1;
  end loop;
  raise notice 'Đã đổi % hàm tồn kho sang gán kho theo shop', n;
end $$;

-- ---------- Phiếu nhập từ POS: vào kho đã chọn shop của phiếu; kho chưa chọn shop thì theo tên kho trên phiếu ----------
do $$
declare d text; d2 text;
begin
  d := pg_get_functiondef('public.stock_import_purchases(text,jsonb)'::regprocedure);
  if position('pos_shop_ids' in d) = 0 then
    d2 := replace(d,
      'where w.active and lower(btrim(coalesce(r.wh_name, ''''))) = any(array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> ''''))',
      'where w.active and case when cardinality(coalesce(w.pos_shop_ids, ''{}''::text[])) > 0 then p_shop = any(w.pos_shop_ids)
                  else lower(btrim(coalesce(r.wh_name, ''''))) = any(array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '''')) end');
    if d2 = d then raise exception 'Hàm stock_import_purchases có dạng khác dự kiến, chưa đổi được. Báo lại cho người làm web.'; end if;
    execute d2;
    raise notice 'Đã đổi phiếu nhập POS sang gán kho theo shop';
  end if;
end $$;

-- ---------- Danh sách shop POS cho màn Cấu hình kho ----------
-- [{id, name, orders (số đơn 60 ngày), wh_id (kho trên web đang chọn shop này)}]
create or replace function public.stock_pos_shops() returns jsonb
language sql stable security definer set search_path = public as $$
  with c as (select o.shop_id, count(*) as n from public.orders o where o.inserted_at >= now() - interval '60 days' group by 1)
  select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'active', s.active, 'orders', coalesce(c.n, 0),
           'wh_id', (select w.id from public.warehouses w where s.id = any(w.pos_shop_ids) order by w.sort, w.name limit 1))
         order by s.name), '[]'::jsonb)
  from public.pos_shops s left join c on c.shop_id = s.id
  where (select public.my_role())::text in ('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien', 'kho')
$$;
revoke all on function public.stock_pos_shops() from public, anon;
grant execute on function public.stock_pos_shops() to authenticated;

commit;
