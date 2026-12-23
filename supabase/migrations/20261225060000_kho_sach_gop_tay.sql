-- Gộp tay RIÊNG cho kho bật "Lấy mã hàng theo mã mẫu mã" (Kho sách), khi hai mã là một sản phẩm trên POS
-- (VD "APKT" là mã mẫu mã của sản phẩm "531", sản phẩm này có nhiều mẫu mã nên web không tự đổi được).
-- Gộp thường (stock_merge_codes) báo "Hai mã giống nhau" trong trường hợp này.
--   * stock_vkey_manual(mã phụ → mã chính): ở Kho sách, mọi số của mã phụ (đơn, hoàn, phiếu, kiểm kho) tính vào mã chính.
--     Quy đổi lúc tính, không sửa dữ liệu; các kho khác không đổi (vẫn theo mã sản phẩm của POS).
--   * stock_vkey_merge(mã phụ, mã chính) / stock_vkey_unmerge(mã phụ): Kho hàng → Combo → Gộp hai mã bất kỳ tự dùng khi cần.
-- Chạy sau 20261225050000_kho_sach_gop_cung_ten.sql. Chạy lại nhiều lần không lỗi.

begin;

create table if not exists public.stock_vkey_manual (
  k text primary key,              -- mã phụ, viết thường
  code text not null,              -- mã chính
  updated_by_name text,
  updated_at timestamptz not null default now()
);
alter table public.stock_vkey_manual enable row level security;
revoke all on public.stock_vkey_manual from public, anon, authenticated;
grant select on public.stock_vkey_manual to authenticated;
drop policy if exists stock_vkey_manual_read on public.stock_vkey_manual;
create policy stock_vkey_manual_read on public.stock_vkey_manual for select to authenticated using (true);

create or replace function public.stock_vkey_name_refresh() returns void
language plpgsql security definer set search_path = public set enable_nestloop = off set jit = off as $$
begin
  delete from public.stock_vkey_name where true;
  insert into public.stock_vkey_name (k, canon)
  with x as (
    select lower(btrim(name)) as n, lower(btrim(code)) as pcode, coalesce(nullif(btrim(vcode), ''), btrim(code)) as k
    from public.pos_products where coalesce(btrim(name), '') <> '' and coalesce(btrim(code), '') <> ''
  ),
  bad as (  -- tên có sản phẩm nhiều mẫu mã: không gộp nhóm đó
    select distinct n from x group by n, pcode having count(distinct lower(k)) > 1
  ),
  ok as (   -- nhóm tên có từ 2 mã trở lên
    select n from x where n not in (select n from bad) group by n having count(distinct lower(k)) > 1
  ),
  c as (
    select distinct on (x.n) x.n, x.k as canon from x join ok using (n)
    order by x.n, (x.k ~ '^[A-Za-z][0-9]{2,4}-[0-9]+$'), lower(x.k), x.k
  ),
  kn as (   -- một mã thuộc đúng một tên thì mới gộp
    select lower(k) as k, min(n) as n from x group by lower(k) having count(distinct n) = 1
  )
  select kn.k, c.canon from kn join c on c.n = kn.n;
  -- Gộp tay riêng cho Kho sách: ưu tiên hơn gộp theo tên.
  if to_regclass('public.stock_vkey_manual') is not null then
    insert into public.stock_vkey_name (k, canon)
    select m.k, m.code from public.stock_vkey_manual m
    on conflict (k) do update set canon = excluded.canon;
  end if;
end $$;
revoke all on function public.stock_vkey_name_refresh() from public, anon, authenticated;

create or replace function public.stock_vkey_merge(p_from text, p_to text, p_by text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare kf text := lower(btrim(coalesce(p_from, ''))); v text := btrim(coalesce(p_to, ''));
begin
  if not public.has_role('admin', 'quan_ly', 'ke_toan', 'ke_toan_vien', 'kho') then
    raise exception 'Chỉ admin, quản lý, kế toán hoặc kho được gộp mã' using errcode = '42501';
  end if;
  if kf = '' or v = '' then raise exception 'Thiếu mã sản phẩm'; end if;
  if kf = lower(v) then raise exception 'Mã phụ và mã chính đang là cùng một mã'; end if;
  insert into public.stock_vkey_manual (k, code, updated_by_name, updated_at) values (kf, v, p_by, now())
  on conflict on constraint stock_vkey_manual_pkey do update set code = excluded.code, updated_by_name = excluded.updated_by_name, updated_at = now();
  -- mã đang gộp vào mã phụ thì theo về mã chính
  update public.stock_vkey_manual set code = v, updated_at = now() where lower(stock_vkey_manual.code) = kf and stock_vkey_manual.k <> lower(v);
  perform public.stock_vkey_name_refresh();
  return jsonb_build_object('from', p_from, 'to', v);
end $$;
revoke all on function public.stock_vkey_merge(text, text, text) from public, anon;
grant execute on function public.stock_vkey_merge(text, text, text) to authenticated;

create or replace function public.stock_vkey_unmerge(p_from text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.has_role('admin', 'quan_ly', 'ke_toan', 'ke_toan_vien', 'kho') then
    raise exception 'Chỉ admin, quản lý, kế toán hoặc kho được bỏ gộp mã' using errcode = '42501';
  end if;
  delete from public.stock_vkey_manual where k = lower(btrim(coalesce(p_from, '')));
  perform public.stock_vkey_name_refresh();
end $$;
revoke all on function public.stock_vkey_unmerge(text) from public, anon;
grant execute on function public.stock_vkey_unmerge(text) to authenticated;

select public.stock_vkey_name_refresh();

commit;
notify pgrst, 'reload schema';
