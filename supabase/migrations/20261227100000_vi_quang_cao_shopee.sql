-- Doanh số đơn Shopee = COD + phí sàn + VÍ QUẢNG CÁO (tiền Shopee tự trừ từ tiền đơn để nạp ví, POS: advanced_platform_fee.ads_top_up).
--   * orders.ads_topup_pos: ví quảng cáo POS ghi trên đơn (peso). Chỉ lưu, chưa vào báo cáo.
--   * orders.ads_topup: phần ĐÃ ÁP DỤNG vào doanh số. Trống cho tới khi admin bấm "Áp dụng" ở Cài đặt → Kết nối POS → ⋯ → Ví quảng cáo Shopee.
--   * app_settings 'shopee_wallet_from': áp dụng cho đơn tạo từ ngày này. Chưa có = công thức cũ.
-- Ví quảng cáo KHÔNG tính là phí sàn (chi phí ads Shopee đã nằm ở mục Quảng cáo, trừ nữa là hai lần).
-- Chạy xong file này số trên web CHƯA đổi. TikTok và các kênh khác giữ nguyên. Các hàm được vá từ bản đang chạy. Chạy lại không lỗi.
begin;
set local lock_timeout = '10s';

alter table public.orders add column if not exists ads_topup_pos numeric;
alter table public.orders add column if not exists ads_topup numeric;
create index if not exists orders_ads_topup on public.orders (local_day) where ads_topup_pos is not null;

create or replace function public.shopee_topup(r jsonb) returns numeric
language sql immutable parallel safe as $$
  select case when btrim(r->'advanced_platform_fee'->>'ads_top_up') ~ '^[0-9]+(\.[0-9]+)?$' then nullif(btrim(r->'advanced_platform_fee'->>'ads_top_up')::numeric, 0) end
$$;
create or replace function public.shopee_wallet_from() returns date
language sql stable security definer set search_path = public as $$
  select (value->>'from')::date from public.app_settings where key = 'shopee_wallet_from'
$$;
revoke all on function public.shopee_wallet_from() from public, anon;
grant execute on function public.shopee_wallet_from() to authenticated, service_role;

do $$
declare d text; f text; a text; n int := 0;
begin
  -- 1. Dữ liệu gốc của đơn Shopee giữ thêm ví quảng cáo.
  d := pg_get_functiondef('public.pos_slim(jsonb)'::regprocedure);
  if position('ads_top_up' in d) = 0 then
    a := '''marketer'', case when jsonb_typeof(r->''marketer'') = ''object''';
    if position(a in d) = 0 then raise exception 'pos_slim khác bản đã biết, chưa sửa gì. Gửi lỗi này cho người phát triển.'; end if;
    execute replace(d, a, '''advanced_platform_fee'', case when jsonb_typeof(r->''advanced_platform_fee'') = ''object'' and r->>''order_sources_name'' ~* ''shopee'' then jsonb_build_object(''ads_top_up'', coalesce(r->''advanced_platform_fee''->''ads_top_up'', ''0''::jsonb)) end,
    ' || a);
  end if;

  -- 2. Bước tính khi lưu đơn.
  d := pg_get_functiondef('public.order_derive()'::regprocedure);
  if position('ads_topup' in d) = 0 then
    a := '  -- Đường nhanh: raw không đổi';
    if position(a in d) = 0 then raise exception 'order_derive khác bản đã biết (1), chưa sửa gì.'; end if;
    d := replace(d, a, '  -- Chỉ ghi ví quảng cáo Shopee: không tính lại nhân sự, giá vốn.
  if tg_op = ''UPDATE'' and new.raw is not distinct from old.raw and new.derived_at is not distinct from old.derived_at
     and (new.ads_topup_pos is distinct from old.ads_topup_pos or new.ads_topup is distinct from old.ads_topup) then
    return new;
  end if;
' || a);
    a := '  -- Tồn kho: lúc hàng rời kho (đã gửi hàng trở đi)';
    if position(a in d) = 0 then raise exception 'order_derive khác bản đã biết (2), chưa sửa gì.'; end if;
    d := replace(d, a, '  -- Ví quảng cáo Shopee (tiền sàn tự trừ từ đơn để nạp ví).
  if public.is_marketplace(r, new.source_name) and new.source_name ~* ''shopee'' then
    if jsonb_typeof(r->''advanced_platform_fee'') = ''object'' then new.ads_topup_pos := public.shopee_topup(r); end if;
  else
    new.ads_topup_pos := null;
  end if;

' || a);
    a := '  new.derived_at := clock_timestamp();';
    if position(a in d) = 0 then raise exception 'order_derive khác bản đã biết (3), chưa sửa gì.'; end if;
    d := replace(d, a, '  new.ads_topup := case when new.ads_topup_pos is not null and new.local_day >= public.shopee_wallet_from() then new.ads_topup_pos end;
' || a);
    execute d;
  end if;

  -- 3. Mọi chỗ tính doanh số = COD + phí sàn: cộng thêm phần ví đã áp dụng.
  for f in select p.oid::regprocedure::text from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
           and position('+ coalesce(o.platform_fee, 0)' in p.prosrc) > 0 and position('ads_topup' in p.prosrc) = 0 loop
    execute replace(pg_get_functiondef(f::regprocedure), '+ coalesce(o.platform_fee, 0)', '+ coalesce(o.platform_fee, 0) + coalesce(o.ads_topup, 0)');
    n := n + 1; raise notice 'Đã sửa %', f;
  end loop;
  select count(*) into n from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('order_daily_agg', 'order_lines_build', 'page_daily_agg') and position('o.ads_topup' in p.prosrc) > 0;
  if n < 3 then raise exception 'Mới sửa được % / 3 hàm doanh số, dừng lại để không lệch số.', n; end if;

  -- 4. Ví đổi thì tính lại ngày đó và các dòng hàng của đơn.
  d := pg_get_functiondef('public.order_daily_mark()'::regprocedure);
  if position('ads_topup' in d) = 0 then
    if position('n.platform_fee,' in d) = 0 or position('o.platform_fee,' in d) = 0 then raise exception 'order_daily_mark khác bản đã biết, chưa sửa gì.'; end if;
    execute replace(replace(d, 'n.platform_fee,', 'n.platform_fee, n.ads_topup,'), 'o.platform_fee,', 'o.platform_fee, o.ads_topup,');
  end if;
  select pg_get_triggerdef(oid) into d from pg_trigger where tgrelid = 'public.orders'::regclass and tgname = 'orders_lines_upd';
  if d is null then raise exception 'Không thấy orders_lines_upd, chưa sửa gì.'; end if;
  if position('ads_topup' in d) = 0 then
    a := '(new.platform_fee IS DISTINCT FROM old.platform_fee)';
    if position(a in d) = 0 then raise exception 'orders_lines_upd khác bản đã biết, chưa sửa gì.'; end if;
    execute 'drop trigger orders_lines_upd on public.orders';
    execute replace(d, a, a || ' OR (new.ads_topup IS DISTINCT FROM old.ads_topup)');
  end if;
end $$;

-- 5. Các hàm cho nút "Ví quảng cáo Shopee": chỉ máy chủ gọi (function pos kiểm tra quyền admin).
create or replace function public.shopee_wallet_shops() returns table (id text)
language sql stable security definer set search_path = public as $$
  select s.id::text from public.pos_shops s where s.active and s.api_key_secret_id is not null
    and exists (select 1 from public.orders o where o.shop_id = s.id and o.local_day >= date '2026-11-01' and o.source_name ~* 'shopee')
$$;

create or replace function public.shopee_wallet_save(p_shop text, p_rows jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare n int; d date := public.shopee_wallet_from();
begin
  update public.orders o set ads_topup_pos = x.v, ads_topup = case when o.local_day >= d then x.v end
  from (select distinct on (e->>'id') e->>'id' as id, nullif((e->>'v')::numeric, 0) as v from jsonb_array_elements(p_rows) e order by 1) x
  where o.shop_id = p_shop and o.pos_order_id = x.id and o.source_name ~* 'shopee' and o.local_day >= date '2026-11-01'
    and (o.ads_topup_pos is distinct from x.v or o.ads_topup is distinct from case when o.local_day >= d then x.v end);
  get diagnostics n = row_count; return n;
end $$;

create or replace function public.shopee_wallet_set(p_from date) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_from is null then delete from public.app_settings where key = 'shopee_wallet_from'; return; end if;
  if p_from < date '2026-11-01' then raise exception 'Chỉ áp dụng từ 01/11/2026 trở đi.'; end if;
  insert into public.app_settings (key, value) values ('shopee_wallet_from', jsonb_build_object('from', p_from))
  on conflict (key) do update set value = excluded.value;
end $$;

-- Mỗi lần tối đa p_n đơn; trả về số đơn vừa đổi (0 = xong).
create or replace function public.shopee_wallet_batch(p_n int default 500) returns int
language plpgsql security definer set search_path = public as $$
declare n int; d date := public.shopee_wallet_from();
begin
  update public.orders o set ads_topup = case when o.local_day >= d then o.ads_topup_pos end
  from (select shop_id, pos_order_id from public.orders where ads_topup_pos is not null
          and ads_topup is distinct from case when local_day >= d then ads_topup_pos end order by shop_id, pos_order_id limit p_n) x
  where o.shop_id = x.shop_id and o.pos_order_id = x.pos_order_id;
  get diagnostics n = row_count; return n;
end $$;

-- So sánh theo tháng và theo nhân sự, đồng (VND). Đơn đã gửi hàng trở đi, tháng theo ngày tạo đơn.
create or replace function public.shopee_wallet_compare() returns jsonb
language sql stable security definer set search_path = public as $$
  with o as materialized (
    select date_trunc('month', o.local_day)::date as m, coalesce(s.name, '(chưa gán nhân sự)') as who, o.status in (3, 16) as ok, o.ads_topup_pos is not null as w,
           (coalesce(o.cod, o.total_price, 0) + coalesce(o.platform_fee, 0)) * coalesce(k.rate_vnd, 1) as cu, coalesce(o.ads_topup_pos, 0) * coalesce(k.rate_vnd, 1) as vi
    from public.orders o left join public.staff s on s.id = o.staff_id left join public.markets k on k.id = o.market_id
    where o.local_day >= date '2026-11-01' and o.source_name ~* 'shopee' and o.status in (2, 3, 4, 5, 15, 16)
  )
  select jsonb_build_object('from', public.shopee_wallet_from(),
    'months', (select coalesce(jsonb_agg(to_jsonb(t) order by t.m), '[]') from (select m, count(*) as n, count(*) filter (where w) as nw, sum(cu) as cu, sum(vi) as vi, coalesce(sum(cu) filter (where ok), 0) as ok_cu, coalesce(sum(vi) filter (where ok), 0) as ok_vi from o group by m) t),
    'staff', (select coalesce(jsonb_agg(to_jsonb(t) order by t.m, t.vi desc), '[]') from (select m, who, sum(cu) as cu, sum(vi) as vi, coalesce(sum(vi) filter (where ok), 0) as ok_vi from o group by m, who having sum(vi) > 0) t))
$$;
do $$ declare f text; begin
  foreach f in array array['shopee_wallet_shops()', 'shopee_wallet_save(text,jsonb)', 'shopee_wallet_set(date)', 'shopee_wallet_batch(integer)', 'shopee_wallet_compare()'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
    execute format('grant execute on function public.%s to service_role', f);
  end loop;
end $$;

commit;
notify pgrst, 'reload schema';
select 'Đã sẵn sàng lấy ví quảng cáo Shopee. Số trên web CHƯA đổi.' as ket_qua,
       'Vào Cài đặt → Kết nối POS → ⋯ → Ví quảng cáo Shopee' as buoc_tiep_theo;
