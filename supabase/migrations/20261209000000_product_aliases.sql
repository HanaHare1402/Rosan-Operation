-- Gộp mã cũ của sản phẩm về mã hiện tại trên POS.
-- Vì sao: POS lưu kèm mỗi đơn / phiếu nhập mã sản phẩm TẠI THỜI ĐIỂM ĐÓ. Sản phẩm từng đổi mã
-- (VD "G042-0000167" → "Cleansing Powder") nên đơn cũ, phiếu cũ mang mã cũ và Tồn kho tách thành 2 dòng.
--   * pos_products: danh mục mẫu mã trên POS (dịch vụ đồng bộ ghi), mã hiện tại của từng sản phẩm.
--   * product_aliases: mã cũ / mã mẫu mã → mã sản phẩm hiện tại. Dựng lại tự động từ danh mục + các đơn đã kéo về.
--   * stock_parts(): mọi chỗ tính tồn (đơn bán, chờ gửi, phiếu nhập POS) đều đi qua hàm này, nay đổi mã cũ sang mã hiện tại.
--   * stock_set_catalog(): dịch vụ đồng bộ gọi sau khi đọc danh mục; cũng chuyển phiếu kho / số kiểm kho đang nằm ở mã cũ.
-- Chạy sau 20261208030000_product_images.sql. Chạy lại nhiều lần không lỗi.

create table if not exists public.pos_products (
  variation_id text primary key,
  product_id text,
  code text not null,          -- mã sản phẩm hiện tại trên POS
  vcode text,                  -- mã mẫu mã
  name text,
  updated_at timestamptz not null default now()
);
create index if not exists pos_products_pid on public.pos_products (product_id);
alter table public.pos_products enable row level security;
revoke all on public.pos_products from anon, authenticated;

create table if not exists public.product_aliases (
  alias_key text primary key,  -- mã cũ, viết thường
  code text not null,          -- mã hiện tại
  updated_at timestamptz not null default now()
);
alter table public.product_aliases enable row level security;
revoke all on public.product_aliases from anon;
grant select on public.product_aliases to authenticated;
drop policy if exists product_aliases_read on public.product_aliases;
create policy product_aliases_read on public.product_aliases for select to authenticated
  using ((select public.my_role()) is not null);

-- Tách mã bán thành món trong kho (combo đã khai báo, hoặc "A + B", "A x3"), rồi đổi mã cũ sang mã hiện tại.
create or replace function public.stock_parts(p_code text) returns table (code text, qty numeric)
language sql stable security definer set search_path = public as $$
  with k as (select parts from public.stock_kits where kit_key = lower(btrim(p_code))),
  r as (
    select btrim(e->>'code') as code, coalesce((e->>'qty')::numeric, 1) as qty
    from k cross join lateral jsonb_array_elements(k.parts) e
    where coalesce(btrim(e->>'code'), '') <> ''
    union all
    select btrim(coalesce(m.v[1], s.v)), coalesce(m.v[2]::numeric, 1)
    from regexp_split_to_table(btrim(coalesce(p_code, '')), '\s*\+\s*') as s(v)
    cross join lateral (select regexp_match(btrim(s.v), '^(.+?)\s*[xX×]\s*(\d+)$') as v) m
    where not exists (select 1 from k) and btrim(s.v) <> ''
  )
  select coalesce(a.code, r.code), r.qty
  from r left join public.product_aliases a on a.alias_key = lower(r.code)
$$;
revoke all on function public.stock_parts(text) from public, anon;
grant execute on function public.stock_parts(text) to authenticated, service_role;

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

  delete from public.product_aliases a where not exists (select 1 from _al x where x.alias_key = a.alias_key);
  insert into public.product_aliases (alias_key, code, updated_at)
  select alias_key, code, now() from _al
  on conflict (alias_key) do update set code = excluded.code, updated_at = now()
    where public.product_aliases.code is distinct from excluded.code;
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
