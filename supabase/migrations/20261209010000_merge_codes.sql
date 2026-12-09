-- Gộp tay hai mã sản phẩm là cùng một món hàng (VD POS có 2 sản phẩm cùng tên "Cleansing Powder":
-- một mã "Cleansing Powder", một mã "G042-0000167", đơn bán lẫn cả hai).
--   * product_aliases.manual: dòng do người dùng khai, dịch vụ đồng bộ không tự xoá / sửa.
--   * stock_merge_codes(mã phụ, mã chính): từ nay đơn bán, chờ gửi, phiếu nhập của mã phụ tính vào mã chính;
--     phiếu kho và số kiểm kho cũ của mã phụ chuyển sang mã chính. Lần kiểm kho có số ở cả hai mã: giữ số của mã chính.
--   * stock_unmerge_code(mã phụ): bỏ gộp (đơn bán tách lại ngay; phiếu nhập POS tách lại ở lần lấy phiếu kế tiếp).
-- Chạy sau 20261209000000_product_aliases.sql. Chạy lại nhiều lần không lỗi.

alter table public.product_aliases add column if not exists manual boolean not null default false;
alter table public.product_aliases add column if not exists updated_by_name text;

create or replace function public.stock_merge_codes(p_from text, p_to text, p_by text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare k_from text := lower(btrim(coalesce(p_from, ''))); v_to text := btrim(coalesce(p_to, '')); n_moves int; n_counts int; dropped jsonb;
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'quan_ly', 'ke_toan', 'kho') then
    raise exception 'Chỉ admin, quản lý, kế toán hoặc kho được gộp mã';
  end if;
  -- mã chính đang là mã phụ của mã khác thì đi tiếp tới mã cuối
  select a.code into v_to from public.product_aliases a where a.alias_key = lower(v_to);
  v_to := coalesce(v_to, btrim(p_to));
  if k_from = '' or v_to = '' then raise exception 'Thiếu mã sản phẩm'; end if;
  if k_from = lower(v_to) then raise exception 'Hai mã giống nhau'; end if;

  insert into public.product_aliases (alias_key, code, manual, updated_by_name, updated_at)
  values (k_from, v_to, true, p_by, now())
  on conflict (alias_key) do update set code = excluded.code, manual = true, updated_by_name = excluded.updated_by_name, updated_at = now();
  -- các mã đang gộp vào mã phụ thì theo về mã chính
  update public.product_aliases set code = v_to, updated_at = now() where lower(code) = k_from and alias_key <> lower(v_to);

  update public.stock_moves m set product_key = lower(v_to), code = v_to where m.product_key = k_from;
  get diagnostics n_moves = row_count;

  -- Lần kiểm kho có số ở cả hai mã: giữ số của mã chính, bỏ dòng của mã phụ (trả về để báo người dùng).
  with d as (
    delete from public.stock_counts c
    where c.product_key = k_from
      and exists (select 1 from public.stock_counts t where t.wh_id = c.wh_id and t.as_of = c.as_of and t.product_key = lower(v_to))
    returning c.wh_id, c.as_of, c.qty
  )
  select coalesce(jsonb_agg(jsonb_build_object('wh', d.wh_id, 'as_of', d.as_of, 'qty', d.qty,
           'kept', (select t.qty from public.stock_counts t where t.wh_id = d.wh_id and t.as_of = d.as_of and t.product_key = lower(v_to)))), '[]'::jsonb)
    into dropped from d;
  update public.stock_counts c set product_key = lower(v_to), code = v_to where c.product_key = k_from;
  get diagnostics n_counts = row_count;

  return jsonb_build_object('to', v_to, 'moves', n_moves, 'counts', n_counts, 'dropped', dropped);
end $$;
revoke all on function public.stock_merge_codes(text, text, text) from public, anon;
grant execute on function public.stock_merge_codes(text, text, text) to authenticated;

create or replace function public.stock_unmerge_code(p_from text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'quan_ly', 'ke_toan', 'kho') then
    raise exception 'Chỉ admin, quản lý, kế toán hoặc kho được bỏ gộp mã';
  end if;
  delete from public.product_aliases where alias_key = lower(btrim(coalesce(p_from, ''))) and manual;
end $$;
revoke all on function public.stock_unmerge_code(text) from public, anon;
grant execute on function public.stock_unmerge_code(text) to authenticated;

-- Dịch vụ đồng bộ: giữ nguyên các dòng gộp tay.
-- p_rows: [{variation_id, product_id, code, vcode, name}] đọc từ POS.
create or replace function public.stock_set_catalog(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n_alias int; n_moves int; n_counts int; n_left int;
begin
  insert into public.pos_products (variation_id, product_id, code, vcode, name, updated_at)
  select distinct on (r.variation_id) r.variation_id, nullif(r.product_id, ''), btrim(r.code), nullif(btrim(r.vcode), ''), r.name, now()
  from jsonb_to_recordset(coalesce(p_rows, '[]'::jsonb)) as r(variation_id text, product_id text, code text, vcode text, name text)
  where coalesce(r.variation_id, '') <> '' and coalesce(btrim(r.code), '') <> ''
  on conflict (variation_id) do update
    set product_id = excluded.product_id, code = excluded.code, vcode = excluded.vcode, name = excluded.name, updated_at = now();

  -- Ứng viên: (mã thấy trong đơn / mã mẫu mã) → mã sản phẩm hiện tại, dò theo ID sản phẩm của POS.
  create temp table _al on commit drop as
  with cand as (
    select lower(btrim(p.vcode)) as k, p.code from public.pos_products p where p.vcode is not null
    union
    select lower(btrim(i->>'code')), p.code
    from public.orders o
    cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
    join public.pos_products p on p.variation_id = i->>'variation_id'
    where coalesce(btrim(i->>'code'), '') <> ''
    union
    select lower(btrim(i->>'code')), p.code
    from public.orders o
    cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
    join (select product_id, min(code) as code from public.pos_products where product_id is not null
          group by product_id having count(distinct lower(code)) = 1) p on p.product_id = i->>'product_id'
    where coalesce(btrim(i->>'code'), '') <> '' and i->>'variation_id' is null
  )
  select c.k as alias_key, min(c.code) as code
  from cand c
  where c.k <> '' and c.k <> lower(c.code)
    -- mã đang là mã hiện tại của một sản phẩm nào đó thì không coi là mã cũ
    and not exists (select 1 from public.pos_products p where lower(p.code) = c.k)
  group by c.k
  having count(distinct lower(c.code)) = 1;   -- mã cũ trỏ tới 2 sản phẩm khác nhau: bỏ qua, không đoán

  delete from public.product_aliases a where not a.manual and not exists (select 1 from _al x where x.alias_key = a.alias_key);
  insert into public.product_aliases (alias_key, code, updated_at)
  select alias_key, code, now() from _al
  on conflict (alias_key) do update set code = excluded.code, updated_at = now()
    where not public.product_aliases.manual and public.product_aliases.code is distinct from excluded.code;
  select count(*) into n_alias from public.product_aliases;

  -- Phiếu kho đang nằm ở mã cũ: chuyển sang mã hiện tại.
  update public.stock_moves m set product_key = lower(a.code), code = a.code
  from public.product_aliases a where m.product_key = a.alias_key;
  get diagnostics n_moves = row_count;

  -- Số kiểm kho ở mã cũ: chuyển nếu lần kiểm kho đó chưa có dòng của mã hiện tại (có rồi thì giữ nguyên, không tự cộng).
  update public.stock_counts c set product_key = lower(a.code), code = a.code
  from public.product_aliases a
  where c.product_key = a.alias_key
    and not exists (select 1 from public.stock_counts d where d.wh_id = c.wh_id and d.as_of = c.as_of and d.product_key = lower(a.code))
    and not exists (select 1 from public.stock_counts e join public.product_aliases b on b.alias_key = e.product_key
                    where e.wh_id = c.wh_id and e.as_of = c.as_of and lower(b.code) = lower(a.code) and e.id < c.id);
  get diagnostics n_counts = row_count;
  select count(*) into n_left from public.stock_counts c join public.product_aliases a on a.alias_key = c.product_key;

  return jsonb_build_object('aliases', n_alias, 'moves', n_moves, 'counts', n_counts, 'counts_left', n_left);
end $$;
revoke all on function public.stock_set_catalog(jsonb) from public, anon, authenticated;
grant execute on function public.stock_set_catalog(jsonb) to service_role;
