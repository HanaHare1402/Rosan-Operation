-- Kho lấy mã hàng theo MÃ MẪU MÃ trên POS (VD Kho sách: mã sản phẩm sách trên POS lộn xộn, mã mẫu mã mới đúng).
--   * warehouses.code_variant: bật cho kho nào thì đơn xuất / hoàn và phiếu nhập POS của kho đó tính theo mã mẫu mã
--     (variation display_id); dòng hàng không có mã mẫu mã thì vẫn dùng mã sản phẩm như cũ.
--   * orders.items: thêm khoá "vcode" (mã mẫu mã) cho mỗi dòng hàng. Đơn mới tự có; đơn cũ điền dần bằng
--     stock_vcode_backfill() (web tự gọi khi bật). Không đổi cột "code" nên doanh số, KPI, giá vốn trên web không đổi.
--   * stock_items(items, bật?): đổi "code" thành "vcode" khi kho bật; các hàm tồn kho đọc dòng hàng qua hàm này.
-- Chạy sau 20261223080000_kho_theo_shop.sql và 20261223120000_go_phieu_nhap_da_xoa.sql. Chạy lại nhiều lần không lỗi.

begin;

alter table public.warehouses add column if not exists code_variant boolean not null default false;

create or replace function public.stock_items(p_items jsonb, p_variant boolean) returns jsonb
language sql immutable as $$
  select case when not coalesce(p_variant, false) or jsonb_typeof(p_items) <> 'array' then coalesce(p_items, '[]'::jsonb)
    else (select coalesce(jsonb_agg(case when coalesce(btrim(i->>'vcode'), '') <> '' then i || jsonb_build_object('code', btrim(i->>'vcode')) else i end order by n), '[]'::jsonb)
          from jsonb_array_elements(p_items) with ordinality t(i, n)) end
$$;
grant execute on function public.stock_items(jsonb, boolean) to authenticated, service_role;

-- Đơn: ghi thêm mã mẫu mã vào từng dòng hàng.
do $$
declare d text; d2 text;
begin
  d := pg_get_functiondef('public.order_derive()'::regprocedure);
  if position('''vcode''' in d) = 0 then
    d2 := replace(d, '''ret'', (i->>''return_quantity'')::numeric)',
                     '''ret'', (i->>''return_quantity'')::numeric, ''vcode'', nullif(btrim(i->''variation_info''->>''display_id''), ''''))');
    if d2 = d then raise exception 'Hàm order_derive có dạng khác dự kiến, chưa đổi được. Báo lại cho người làm web.'; end if;
    execute d2;
  end if;
end $$;

-- Các hàm tồn kho: đọc dòng hàng qua stock_items theo cài đặt của kho.
do $$
declare f text; d text; d2 text; n int := 0;
begin
  foreach f in array array['public.stock_flow(text,date,date)', 'public.stock_ledger(text,date,date)',
                           'public.stock_ledger_orders(text,text,date,text)', 'public.stock_report()', 'public.stock_since(text,date)'] loop
    if to_regprocedure(f) is null then continue; end if;
    d := pg_get_functiondef(f::regprocedure);
    if position('stock_items(' in d) > 0 then continue; end if;
    d2 := replace(d, 'coalesce(w.pos_shop_ids, ''{}''::text[]) as shops', 'coalesce(w.pos_shop_ids, ''{}''::text[]) as shops, coalesce(w.code_variant, false) as cv');
    d2 := replace(d2, 'jsonb_array_elements(coalesce(o.items, ''[]''::jsonb)) i',
                  'jsonb_array_elements(case when w.cv then public.stock_items(o.items, true) else coalesce(o.items, ''[]''::jsonb) end) i');
    if position('as cv' in d2) = 0 or position('stock_items(o.items, true)' in d2) = 0 then
      raise exception 'Hàm % có dạng khác dự kiến (cần chạy 20261223080000_kho_theo_shop.sql trước), chưa đổi được.', f;
    end if;
    execute d2; n := n + 1;
  end loop;
  raise notice 'Đã đổi % hàm tồn kho', n;
end $$;

-- Phiếu nhập POS: kho bật thì dùng mã mẫu mã ("vcode" do máy chủ gửi kèm).
do $$
declare d text; d2 text;
begin
  d := pg_get_functiondef('public.stock_import_purchases(text,jsonb)'::regprocedure);
  if position('stock_items(' in d) = 0 then
    d2 := replace(d, 'jsonb_array_elements(coalesce(p.items, ''[]''::jsonb)) i',
      'jsonb_array_elements(public.stock_items(p.items, (select w.code_variant from public.warehouses w where w.id = p.wh_id))) i');
    if d2 = d then raise exception 'Hàm stock_import_purchases có dạng khác dự kiến, chưa đổi được. Báo lại cho người làm web.'; end if;
    execute d2;
  end if;
end $$;

-- Điền mã mẫu mã cho đơn cũ của các kho đã bật (mỗi lần một đợt nhỏ, web gọi lặp tới khi trả 0).
create or replace function public.stock_vcode_backfill(p_limit int default 400) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.has_role('admin', 'quan_ly', 'ke_toan') then raise exception 'Chỉ admin, quản lý, kế toán.'; end if;
  with w as (
    select coalesce(pos_shop_ids, '{}'::text[]) as shops,
           array(select lower(btrim(x)) from unnest(pos_names) x where btrim(x) <> '') as names
    from public.warehouses where code_variant),
  t as (
    select o.shop_id, o.pos_order_id from public.orders o
    where exists (select 1 from w where case when cardinality(w.shops) > 0 then o.shop_id = any(w.shops) else lower(btrim(o.warehouse)) = any(w.names) end)
      and jsonb_typeof(o.items) = 'array' and jsonb_array_length(o.items) > 0 and not (o.items->0 ? 'vcode')
    limit greatest(1, least(coalesce(p_limit, 400), 2000)))
  update public.orders o set items = (
      select coalesce(jsonb_agg(x.i || jsonb_build_object('vcode', nullif(btrim(r.ri->'variation_info'->>'display_id'), '')) order by x.n), '[]'::jsonb)
      from jsonb_array_elements(o.items) with ordinality x(i, n)
      left join lateral (select ri from jsonb_array_elements(case when jsonb_typeof(o.raw->'items') = 'array' then o.raw->'items' else '[]'::jsonb end)
                         with ordinality y(ri, m) where y.m = x.n) r on true)
  from t where o.shop_id = t.shop_id and o.pos_order_id = t.pos_order_id;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.stock_vcode_backfill(int) from public, anon;
grant execute on function public.stock_vcode_backfill(int) to authenticated;

commit;
notify pgrst, 'reload schema';
