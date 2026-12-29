-- Đối soát J&T theo ĐỢT: từ file COD + file cước của một đợt, tính số tiền J&T phải chuyển và số tiền phải về mình.
--   J&T phải chuyển = COD − phí thu hộ (1%) − VAT của phí (12%) − cước các đơn GỬI trong đợt (file cước) ± khoản khác
--   Phải về mình    = J&T phải chuyển − phí GIP của bên trung gian nhận tiền (1,25% COD)
--   Cột cước trong file COD là cước của đơn gửi các ngày trước, J&T đã trừ ở đợt trước: KHÔNG trừ lại.
--   * jt_dots: mỗi đợt một dòng (ngày, tiền thực về, % phí GIP, khoản khác, ghi chú).
--   * jt_files: file đã tải thuộc đợt nào, tổng tiền, mức phí đọc từ file, mã trùng với file khác.
--   * Từng đơn vẫn lưu ở cod_receipts (COD) và ship_fees (cước; báo cáo Kết quả kinh doanh dùng luôn).
-- Cần chạy sau 20261229050000_doi_soat_cod_bang_gon.sql. Chạy lại nhiều lần không lỗi.
begin;
do $$ begin
  if to_regclass('public.cod_orders') is null then raise exception 'Chạy file 20261229050000_doi_soat_cod_bang_gon.sql trước.'; end if;
  if to_regprocedure('public.ship_fees_delete_file(text)') is null or to_regprocedure('public.cod_receipts_delete_file(text)') is null then
    raise exception 'Chạy file 20261210010000_kqkd_real.sql và 20261223160000_doi_soat_cod.sql trước.'; end if;
end $$;

create table if not exists public.jt_dots (
  id bigint generated always as identity primary key,
  d1 date not null, d2 date not null,
  received numeric,                                        -- tiền thực về mình (peso); trống = chưa nhập
  received_on date,
  mid_pct numeric not null default 1.25 check (mid_pct >= 0 and mid_pct < 100),   -- % phí GIP, tính trên COD
  adjust numeric not null default 0,                       -- khoản khác J&T cộng (+) / trừ (−)
  note text,
  updated_by_name text,
  updated_at timestamptz not null default now(),
  check (d1 <= d2)
);
create table if not exists public.jt_files (
  kind text not null check (kind in ('cod', 'ship')),
  name text not null,
  dot_id bigint not null references public.jt_dots(id),
  n int not null, amount numeric not null,                 -- số mã, tổng COD (file COD) hoặc tổng cước (file cước)
  fee_pct numeric, vat_pct numeric,                        -- % phí thu hộ, % VAT đọc từ file COD
  levels jsonb,                                            -- file cước: [{fee, n}]
  dups jsonb not null default '[]'::jsonb,                 -- mã đã có trong file khác: [{t, a, f, d, b}]
  created_by_name text, created_at timestamptz not null default now(),
  primary key (kind, name)
);
create index if not exists jt_files_dot on public.jt_files (dot_id);
alter table public.jt_dots enable row level security;
alter table public.jt_files enable row level security;
revoke all on public.jt_dots, public.jt_files from public, anon, authenticated;
grant select on public.jt_dots, public.jt_files to authenticated;   -- ghi: chỉ qua các hàm bên dưới
drop policy if exists jt_dots_read on public.jt_dots;
create policy jt_dots_read on public.jt_dots for select to authenticated
  using ((select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien')));
drop policy if exists jt_files_read on public.jt_files;
create policy jt_files_read on public.jt_files for select to authenticated
  using ((select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien')));

-- Mã đã có trên web (kể cả cùng tên file), để báo trước khi lưu: [{t, a: tiền, f: file, d: ngày}]
create or replace function public.jt_have(p_kind text, p_t text[]) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not (select public.has_role('admin', 'ke_toan', 'ke_toan_vien')) then raise exception 'Không có quyền tải file đối soát'; end if;
  if p_kind = 'cod' then
    return (select coalesce(jsonb_agg(jsonb_build_object('t', r.tracking, 'a', r.cod, 'f', coalesce(r.file, ''), 'd', r.paid_on)), '[]'::jsonb)
            from public.cod_receipts r where r.tracking = any(p_t));
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('t', r.tracking, 'a', r.fee, 'f', coalesce(r.file, ''), 'd', r.updated_at::date)), '[]'::jsonb)
          from public.ship_fees r where r.tracking = any(p_t));
end $$;

-- Ghi nhận một file vừa lưu xong vào đợt. Số mã và tổng tiền lấy từ dữ liệu đã lưu.
create or replace function public.jt_file_done(p_kind text, p_name text, p_dot bigint, p_d1 date, p_d2 date,
  p_fee_pct numeric default null, p_vat_pct numeric default null, p_dups jsonb default '[]'::jsonb, p_by text default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_dot bigint := p_dot; v_old bigint; v_n int; v_a numeric; v_l jsonb;
begin
  if p_kind = 'cod' and not (select public.has_role('admin', 'ke_toan', 'ke_toan_vien')) then raise exception 'Không có quyền tải file COD'; end if;
  if p_kind = 'ship' and not (select public.has_role('admin', 'ke_toan')) then raise exception 'Chỉ admin hoặc kế toán được tải file cước'; end if;
  if p_kind not in ('cod', 'ship') or p_d1 is null or p_d2 is null or p_d1 > p_d2 then raise exception 'Thiếu ngày của đợt'; end if;
  if p_kind = 'cod' then
    select count(*), sum(cod) into v_n, v_a from public.cod_receipts where file = p_name;
  else
    select sum(n), sum(n * fee), jsonb_agg(jsonb_build_object('fee', fee, 'n', n) order by fee) into v_n, v_a, v_l
    from (select fee, count(*) as n from public.ship_fees where file = p_name group by 1) g;
  end if;
  if coalesce(v_n, 0) = 0 then raise exception 'File chưa có dòng nào được lưu'; end if;
  perform pg_advisory_xact_lock(hashtext('jt_dots'));
  if v_dot is null then select id into v_dot from public.jt_dots where d1 = p_d1 and d2 = p_d2 order by id limit 1; end if;
  if v_dot is null then
    insert into public.jt_dots (d1, d2, mid_pct, updated_by_name)
    values (p_d1, p_d2, coalesce((select mid_pct from public.jt_dots order by d2 desc, id desc limit 1), 1.25), p_by) returning id into v_dot;
  else
    update public.jt_dots set d1 = least(d1, p_d1), d2 = greatest(d2, p_d2) where id = v_dot;
    if not found then raise exception 'Không còn đợt này, tải lại trang rồi chọn lại'; end if;
  end if;
  select dot_id into v_old from public.jt_files where kind = p_kind and name = p_name;
  insert into public.jt_files (kind, name, dot_id, n, amount, fee_pct, vat_pct, levels, dups, created_by_name)
  values (p_kind, p_name, v_dot, v_n, v_a, p_fee_pct, p_vat_pct, v_l, coalesce(p_dups, '[]'::jsonb), p_by)
  on conflict (kind, name) do update set dot_id = excluded.dot_id, n = excluded.n, amount = excluded.amount, fee_pct = excluded.fee_pct,
    vat_pct = excluded.vat_pct, levels = excluded.levels, dups = excluded.dups, created_by_name = excluded.created_by_name, created_at = now();
  if v_old is not null and v_old <> v_dot then
    delete from public.jt_dots d where d.id = v_old and d.received is null and not exists (select 1 from public.jt_files f where f.dot_id = d.id);
  end if;
  return v_dot;
end $$;

-- Lưu tiền thực về, % phí GIP, khoản khác, ghi chú của đợt.
create or replace function public.jt_dot_save(p_id bigint, p_received numeric, p_on date, p_mid numeric, p_adjust numeric, p_note text, p_by text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not (select public.has_role('admin', 'ke_toan', 'ke_toan_vien')) then raise exception 'Không có quyền sửa đợt đối soát'; end if;
  if coalesce(p_mid, 0) < 0 or coalesce(p_mid, 0) >= 100 then raise exception 'Phần trăm phí GIP phải từ 0 đến dưới 100'; end if;
  if p_on is not null and (p_on < date '2020-01-01' or p_on > current_date + 366) then raise exception 'Ngày tiền về không hợp lệ'; end if;
  update public.jt_dots set received = p_received, received_on = p_on, mid_pct = coalesce(p_mid, 0), adjust = coalesce(p_adjust, 0),
    note = nullif(btrim(coalesce(p_note, '')), ''), updated_by_name = p_by, updated_at = now() where id = p_id;
  if not found then raise exception 'Không còn đợt này, tải lại trang'; end if;
end $$;

-- COD và cước của đợt chia theo shop POS: [{shop, name, kho, n_cod, cod, n_ship, fee}]. shop trống = mã không có đơn trên web.
create or replace function public.jt_dot_shops(p_dot bigint) returns jsonb
language plpgsql stable security definer set search_path = public set jit = off as $$
begin
  if not (select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien')) then raise exception 'Không có quyền xem đối soát'; end if;
  return (
    with x as materialized (
      select 'cod' as k, r.tracking, r.cod as a from public.cod_receipts r
      where r.file in (select f.name from public.jt_files f where f.dot_id = p_dot and f.kind = 'cod')
      union all
      select 'ship', s.tracking, s.fee from public.ship_fees s
      where s.file in (select f.name from public.jt_files f where f.dot_id = p_dot and f.kind = 'ship')
    ), y as (
      select x.k, x.a, (select o.shop_id from public.cod_orders o where o.tk = x.tracking order by o.inserted_at desc limit 1) as shop from x
    ), g as (
      select shop, count(*) filter (where k = 'cod') as n_cod, coalesce(sum(a) filter (where k = 'cod'), 0) as cod,
             count(*) filter (where k = 'ship') as n_ship, coalesce(sum(a) filter (where k = 'ship'), 0) as fee
      from y group by shop
    )
    select coalesce(jsonb_agg(jsonb_build_object('shop', g.shop, 'name', (select ps.name from public.pos_shops ps where ps.id = g.shop),
             'kho', (select string_agg(w.name, ', ' order by w.sort, w.name) from public.warehouses w where g.shop = any(w.pos_shop_ids)),
             'n_cod', g.n_cod, 'cod', g.cod, 'n_ship', g.n_ship, 'fee', g.fee) order by g.cod desc, g.fee desc), '[]'::jsonb) from g);
end $$;

-- Xoá file ở màn nào cũng gỡ khỏi đợt; đợt không còn file và chưa nhập tiền về thì xoá luôn.
create or replace function public.jt_file_gone(p_kind text, p_name text) returns void
language plpgsql security definer set search_path = public as $$
declare v bigint;
begin
  delete from public.jt_files where kind = p_kind and name = coalesce(p_name, '') returning dot_id into v;
  delete from public.jt_dots d where d.id = v and d.received is null and not exists (select 1 from public.jt_files f where f.dot_id = d.id);
end $$;
do $$ declare r record; src text; a text := 'get diagnostics n = row_count;'; begin
  for r in select * from (values ('public.cod_receipts_delete_file(text)', 'cod'), ('public.ship_fees_delete_file(text)', 'ship')) v(fn, k) loop
    src := pg_get_functiondef(r.fn::regprocedure);
    if position('jt_file_gone' in src) > 0 then continue; end if;
    if (length(src) - length(replace(src, a, ''))) / length(a) <> 1 then raise exception 'Hàm % khác bản đã biết, dừng lại, không sửa gì.', r.fn; end if;
    execute replace(src, a, a || format(E'\n  perform public.jt_file_gone(%L, p_file);', r.k));
  end loop;
end $$;

revoke all on function public.jt_have(text, text[]), public.jt_file_done(text, text, bigint, date, date, numeric, numeric, jsonb, text),
  public.jt_dot_save(bigint, numeric, date, numeric, numeric, text, text), public.jt_dot_shops(bigint), public.jt_file_gone(text, text) from public, anon, authenticated;
grant execute on function public.jt_have(text, text[]), public.jt_file_done(text, text, bigint, date, date, numeric, numeric, jsonb, text),
  public.jt_dot_save(bigint, numeric, date, numeric, numeric, text, text), public.jt_dot_shops(bigint) to authenticated;
commit;
notify pgrst, 'reload schema';
select 'Đã bật đối soát J&T theo đợt' as ket_qua;
