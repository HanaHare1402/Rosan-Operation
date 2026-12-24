-- Mua hàng (trang muahang.html): đơn đặt hàng, nhận hàng, khiếu nại, danh mục mã hàng; và "Hàng sắp về · cách bán" cho team bán hàng.
--   * Đang chạy song song với Google Sheet: phần này lưu RIÊNG, chưa đẩy sang Giá vốn, không cộng tồn kho, không sửa bảng nào đang có.
--   * Đơn giá = (tiền hàng tới kho Trung Quốc + cước về Philippines − tiền được hoàn) ÷ số THỰC NHẬN (chưa về: ÷ số đặt).
--   * Mua theo set mà bán theo pcs (hoặc ngược lại): database tính thêm giá vốn theo ĐƠN VỊ BÁN.
-- Phân quyền (database chặn):
--   * Xem, nhập, sửa, huỷ đơn: admin, kế toán, kế toán viên. Không ai xoá được; chỉ Huỷ (mở lại được). Có lịch sử sửa.
--   * Hàng sắp về · cách bán (KHÔNG có giá tiền): thêm quản lý, lãnh đạo, trưởng team, marketing, vận đơn, kho.
-- Chạy lại nhiều lần không lỗi.

begin;

create or replace function public.po_can() returns boolean
language sql stable security definer set search_path = public as $$ select public.has_role('admin', 'ke_toan', 'ke_toan_vien') $$;
revoke all on function public.po_can() from public, anon;
grant execute on function public.po_can() to authenticated;

create table if not exists public.po_items (
  code text primary key check (code = btrim(code) and length(code) between 1 and 60),
  name_vi text not null check (length(btrim(name_vi)) between 1 and 200),
  name_en text not null check (length(btrim(name_en)) between 1 and 200),
  wh text not null default '', cat text not null default '',
  finder text not null default '', tester text not null default '',
  pos_code text not null default '',        -- mã trên POS nếu khác mã đặt hàng
  updated_by_name text, updated_at timestamptz not null default now()
);
create unique index if not exists po_items_code_u on public.po_items (upper(code));

create table if not exists public.po_orders (
  id bigint generated always as identity primary key,
  code text not null references public.po_items (code) on update cascade,
  attr text not null default '',
  order_date date not null, eta date,
  buyer text not null default '', shipper text not null default '',
  reason text not null default '', channel text not null default '', link text not null default '', note text not null default '',
  status text not null default 'cho_dat' check (status in ('cho_dat', 'da_dat', 'da_ve', 'huy')),
  qty numeric not null check (qty > 0),
  unit text not null default 'pcs' check (unit in ('pcs', 'set', 'pair')),
  sell_unit text not null check (sell_unit in ('pcs', 'set', 'pair')),
  set_size numeric check (set_size > 0),    -- 1 set / đôi gồm mấy pcs
  sell_note text not null default '',
  price_cny numeric not null default 0 check (price_cny >= 0), ship_cny numeric not null default 0 check (ship_cny >= 0),
  pack_cny numeric not null default 0 check (pack_cny >= 0), other_cny numeric not null default 0 check (other_cny >= 0),
  rate numeric not null check (rate > 0),
  freight_est numeric not null default 0 check (freight_est >= 0),
  recv_date date, qty_recv numeric check (qty_recv > 0),
  freight_real numeric check (freight_real >= 0), freight_ref text not null default '', freight_date date,
  claim_kind text not null default '' check (claim_kind in ('', 'hoan_tien', 'phat_bu', 'con_kien', 'dang_xu_ly')),
  claim_done boolean not null default false,
  claim_qty numeric not null default 0 check (claim_qty >= 0),        -- số hàng bù đã nhận thêm
  refund_cny numeric not null default 0 check (refund_cny >= 0),
  claim_note text not null default '',
  told_at timestamptz, told_by text,        -- đã báo team cách bán
  total_vnd numeric, unit_cost numeric, sell_cost numeric,            -- database tự tính
  created_at timestamptz not null default now(), created_by_name text,
  updated_at timestamptz not null default now(), updated_by_name text
);
create index if not exists po_orders_date on public.po_orders (order_date desc);
create index if not exists po_orders_code on public.po_orders (code);
create index if not exists po_orders_open on public.po_orders (status, recv_date) where status in ('da_dat', 'da_ve');

create table if not exists public.po_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(), by_id uuid default auth.uid(), by_name text,
  tbl text not null, ref text not null, op text not null, old jsonb, new jsonb
);
create index if not exists po_log_ref on public.po_log (tbl, ref, at desc);

create or replace function public.po_who() returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select coalesce(nullif(p.full_name, ''), p.email) from public.profiles p where p.id = auth.uid()), 'Hệ thống') $$;
revoke all on function public.po_who() from public, anon, authenticated;

create or replace function public.po_items_trg() returns trigger
language plpgsql security definer set search_path = public as $$
begin new.updated_at := clock_timestamp(); new.updated_by_name := public.po_who(); return new; end $$;

-- Kiểm tra + tự tính tiền, đơn giá.
create or replace function public.po_orders_trg() returns trigger
language plpgsql security definer set search_path = public as $$
declare n numeric; ratio numeric := 1; goods numeric;
begin
  if tg_op = 'UPDATE' then
    if old.status = 'da_ve' and new.status = 'huy' then raise exception 'Đơn đã nhận hàng, không huỷ được.'; end if;
    new.created_at := old.created_at; new.created_by_name := old.created_by_name;
    -- Đổi cách bán sau khi đã báo: phải báo lại team.
    if (new.sell_unit, new.unit, new.set_size, new.sell_note, new.code) is distinct from (old.sell_unit, old.unit, old.set_size, old.sell_note, old.code) then
      new.told_at := null; new.told_by := null; end if;
  else new.created_at := now(); new.created_by_name := public.po_who(); new.told_at := null; new.told_by := null; end if;
  if new.unit <> new.sell_unit then
    if 'pcs' not in (new.unit, new.sell_unit) then raise exception 'Mua theo set thì bán theo set hoặc pcs; mua theo đôi thì bán theo đôi hoặc pcs.'; end if;
    if new.set_size is null then raise exception 'Cần nhập 1 set (đôi) gồm mấy pcs, vì đơn vị mua và đơn vị bán khác nhau.'; end if;
    ratio := case when new.sell_unit = 'pcs' then new.set_size else 1 / new.set_size end;
  end if;
  if new.status = 'da_ve' then
    if new.recv_date is null or new.qty_recv is null then raise exception 'Nhận hàng cần có ngày về và số lượng thực nhận.'; end if;
    if new.recv_date < new.order_date then raise exception 'Ngày về không thể trước ngày đặt hàng.'; end if;
  end if;
  n := case when new.status = 'da_ve' then new.qty_recv + case when new.claim_done and new.claim_kind in ('phat_bu', 'con_kien') then new.claim_qty else 0 end else new.qty end;
  goods := new.qty * new.price_cny + new.ship_cny + new.pack_cny + new.other_cny;
  if new.refund_cny > goods then raise exception 'Tiền được hoàn lớn hơn tiền hàng.'; end if;
  new.total_vnd := round((goods - case when new.status = 'da_ve' and new.claim_done and new.claim_kind = 'hoan_tien' then new.refund_cny else 0 end) * new.rate
                         + coalesce(case when new.status = 'da_ve' then new.freight_real end, new.freight_est));
  new.unit_cost := round(new.total_vnd / n, 2);
  new.sell_cost := round(new.total_vnd / (n * ratio), 2);
  new.updated_at := clock_timestamp(); new.updated_by_name := public.po_who();
  return new;
end $$;

create or replace function public.po_log_trg() returns trigger
language plpgsql security definer set search_path = public as $$
declare o jsonb := '{}'; n jsonb := '{}'; k text; a jsonb := case when tg_op = 'UPDATE' then to_jsonb(old) else '{}' end; b jsonb := to_jsonb(new);
begin
  for k in select jsonb_object_keys(b) loop
    continue when k in ('updated_at', 'updated_by_name', 'created_at', 'created_by_name');
    if (a -> k) is distinct from (b -> k) then o := o || jsonb_build_object(k, a -> k); n := n || jsonb_build_object(k, b -> k); end if;
  end loop;
  if tg_op = 'UPDATE' and n = '{}' then return null; end if;
  insert into public.po_log (by_name, tbl, ref, op, old, new)
  values (public.po_who(), tg_table_name, case tg_table_name when 'po_items' then b ->> 'code' else b ->> 'id' end, case tg_op when 'INSERT' then 'them' else 'sua' end,
          case when tg_op = 'UPDATE' then o end, case when tg_op = 'UPDATE' then n else jsonb_strip_nulls(n) end);
  return null;
end $$;
revoke all on function public.po_items_trg(), public.po_orders_trg(), public.po_log_trg() from public, anon, authenticated;
drop trigger if exists po_items_trg on public.po_items;
create trigger po_items_trg before insert or update on public.po_items for each row execute function public.po_items_trg();
drop trigger if exists po_orders_trg on public.po_orders;
create trigger po_orders_trg before insert or update on public.po_orders for each row execute function public.po_orders_trg();
drop trigger if exists po_items_log on public.po_items;
create trigger po_items_log after insert or update on public.po_items for each row execute function public.po_log_trg();
drop trigger if exists po_orders_log on public.po_orders;
create trigger po_orders_log after insert or update on public.po_orders for each row execute function public.po_log_trg();

do $$ declare t text; begin
  foreach t in array array['po_items', 'po_orders', 'po_log'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('drop policy if exists %1$s_read on public.%1$s', t);
    execute format('create policy %1$s_read on public.%1$s for select to authenticated using ((select public.po_can()))', t);
    execute format('grant select on public.%I to authenticated', t);
    if t <> 'po_log' then
      execute format('grant insert, update on public.%I to authenticated', t);   -- không cấp quyền xoá cho ai
      execute format('drop policy if exists %1$s_ins on public.%1$s', t);
      execute format('create policy %1$s_ins on public.%1$s for insert to authenticated with check ((select public.po_can()))', t);
      execute format('drop policy if exists %1$s_upd on public.%1$s', t);
      execute format('create policy %1$s_upd on public.%1$s for update to authenticated using ((select public.po_can())) with check ((select public.po_can()))', t);
    end if;
  end loop;
end $$;

-- Danh mục kèm tình trạng trên POS: da_noi (đúng mã, hoặc mã POS nối tay) / khac_ten (đúng mã, tên khác) / khac_ma (khớp tên, mã khác) / chua_co.
create or replace function public.po_items_list() returns jsonb
language sql stable security definer set search_path = public as $$
  with p as materialized (
    select upper(btrim(x.c)) k, min(pp.name) nm, bool_or(false) f, array_agg(distinct lower(btrim(pp.name))) nms
      from public.pos_products pp cross join lateral (values (pp.code), (pp.vcode)) x(c) where btrim(coalesce(x.c, '')) <> '' group by 1),
  q as materialized (select lower(btrim(name)) k, min(code) c from public.pos_products where btrim(coalesce(name, '')) <> '' group by 1)
  select case when public.po_can() then coalesce(jsonb_agg(to_jsonb(i) || jsonb_build_object(
      'pos', case when i.pos_code <> '' and p.k is not null then 'da_noi' when p.k is not null and lower(btrim(i.name_en)) = any (p.nms) then 'da_noi'
                  when p.k is not null then 'khac_ten' when q.k is not null then 'khac_ma' else 'chua_co' end,
      'pos_name', p.nm, 'pos_ma', q.c) order by i.updated_at desc), '[]') end
  from public.po_items i left join p on p.k = upper(coalesce(nullif(btrim(i.pos_code), ''), i.code)) left join q on q.k = lower(btrim(i.name_en)) $$;

-- Mã chưa khai báo nhưng đã có trên POS: lấy sẵn tên.
create or replace function public.po_pos_find(p_code text) returns jsonb
language sql stable security definer set search_path = public as $$
  select case when public.po_can() then (select jsonb_build_object('code', code, 'name', name) from public.pos_products
    where upper(code) = upper(btrim(p_code)) or upper(vcode) = upper(btrim(p_code)) order by (upper(code) = upper(btrim(p_code))) desc limit 1) end $$;

-- Hàng sắp về · cách bán: không trả giá, bên mua, link. Gồm đơn đã đặt và hàng về trong 14 ngày gần đây.
create or replace function public.po_incoming() returns jsonb
language sql stable security definer set search_path = public as $$
  select case when public.has_role('admin', 'lanh_dao', 'quan_ly', 'truong_team', 'marketing', 'ke_toan', 'ke_toan_vien', 'van_don', 'kho') then
    coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'code', coalesce(nullif(i.pos_code, ''), o.code), 'name_vi', i.name_vi, 'name_en', i.name_en, 'attr', o.attr,
        'status', o.status, 'eta', o.eta, 'recv_date', o.recv_date, 'unit', o.unit, 'sell_unit', o.sell_unit, 'set_size', o.set_size, 'sell_note', o.sell_note,
        'told_at', o.told_at, 'told_by', o.told_by) order by (o.told_at is not null), coalesce(o.recv_date, o.eta), o.id)
      from public.po_orders o join public.po_items i on i.code = o.code
      where o.status = 'da_dat' or (o.status = 'da_ve' and o.recv_date >= (now() at time zone 'Asia/Ho_Chi_Minh')::date - 14)), '[]') end $$;

create or replace function public.po_told(p_id bigint, p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.has_role('admin', 'quan_ly', 'truong_team', 'ke_toan', 'ke_toan_vien', 'van_don') then raise exception 'Tài khoản này không được đánh dấu đã báo team.'; end if;
  update public.po_orders set told_at = case when p_on then now() end, told_by = case when p_on then public.po_who() end where id = p_id;
  if not found then raise exception 'Không thấy đơn đặt hàng này.'; end if;
end $$;
revoke all on function public.po_items_list(), public.po_pos_find(text), public.po_incoming(), public.po_told(bigint, boolean) from public, anon;
grant execute on function public.po_items_list(), public.po_pos_find(text), public.po_incoming(), public.po_told(bigint, boolean) to authenticated;

commit;
notify pgrst, 'reload schema';
select 'Đã tạo phần Mua hàng. Mở trang Mua hàng trên web để nhập đơn.' as ket_qua;
