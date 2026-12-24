-- Mua hàng: cước vận chuyển Trung Quốc → Philippines.
--   1. Lúc đặt: chọn loại hàng + số khối ước tính, cước tạm tính = số khối × đơn giá. Số ước tính và người ước tính được giữ lại để so với thực tế.
--   2. Hàng tới kho Trung Quốc: nhập kích thước thùng, cước tính lại theo số khối thật.
--   3. Hoá đơn cước của hãng: ghép từng dòng với đơn, xử lý chỗ lệch, chốt kỳ. Chốt xong cước thật vào giá vốn của đơn; mở lại thì trả về số cũ.
--   4. Công nợ hãng = nợ đầu kỳ + cước đã chốt − đã thanh toán (Sổ thu chi theo từ khoá, và khoản ghi tay / cấn trừ).
-- Phân quyền: xem và nhập như phần Mua hàng (admin, kế toán, kế toán viên). Không ai xoá được; hoá đơn nhập nhầm thì Bỏ (mở lại được).
-- Chạy sau 20261226040000_mua_hang_nhap_excel.sql. Vẫn chỉ nằm trong phần Mua hàng, chưa đẩy sang Giá vốn. Chạy lại nhiều lần không lỗi.

begin;

do $$ begin
  if to_regprocedure('public.po_import(jsonb,boolean)') is null then raise exception 'Cần chạy file 20261226040000_mua_hang_nhap_excel.sql trước, rồi chạy lại file này.'; end if;
end $$;

-- ---------- hãng, bảng giá ----------
create table if not exists public.po_carriers (
  id text primary key check (id = btrim(id) and length(id) between 1 and 40),
  cur text not null default 'VND' check (cur in ('VND', 'CNY')),           -- hãng tính cước bằng đồng hay tệ
  open_date date, open_amt numeric not null default 0,                     -- nợ đầu kỳ, tính từ ngày
  pay_cat text not null default '', pay_kw text not null default '',       -- tìm khoản đã trả trong Sổ thu chi
  updated_at timestamptz not null default now(), updated_by_name text
);
insert into public.po_carriers (id, cur) values ('TTH', 'VND'), ('HCE', 'VND'), ('AFG', 'CNY') on conflict (id) do nothing;

create table if not exists public.po_ship_rates (
  id bigint generated always as identity primary key,
  carrier text not null references public.po_carriers (id),
  kind text not null check (kind = btrim(kind) and length(kind) between 1 and 80),   -- loại hàng
  price numeric not null check (price > 0),                                -- tiền / m³, theo loại tiền của hãng
  from_date date not null, off boolean not null default false, note text not null default '',
  updated_at timestamptz not null default now(), updated_by_name text
);
create unique index if not exists po_ship_rates_u on public.po_ship_rates (carrier, lower(kind), from_date) where not off;

-- ---------- cước trên đơn ----------
alter table public.po_orders
  add column if not exists ship_kind text not null default '',
  add column if not exists ship_price numeric check (ship_price > 0),
  add column if not exists ship_cur text not null default 'VND' check (ship_cur in ('VND', 'CNY')),
  add column if not exists cbm_est numeric check (cbm_est > 0),
  add column if not exists boxes jsonb not null default '[]',              -- [{d, r, c, n}] cm, số thùng
  add column if not exists cbm numeric, add column if not exists cartons numeric,
  add column if not exists tq_date date,
  add column if not exists freight_first numeric, add column if not exists est_by text,   -- ước tính lúc đặt
  add column if not exists freight_bill bigint, add column if not exists freight_cny numeric, add column if not exists freight_prev jsonb,
  add column if not exists cbm_real numeric, add column if not exists cartons_real numeric;

-- ---------- hoá đơn cước ----------
create table if not exists public.po_ship_bills (
  id bigint generated always as identity primary key,
  carrier text not null references public.po_carriers (id), cur text not null check (cur in ('VND', 'CNY')),
  bill_date date not null, ref text not null default '', file_name text not null default '',
  total numeric,                                                           -- tổng ghi trên hoá đơn (nếu có)
  status text not null default 'mo' check (status in ('mo', 'chot', 'huy')),
  locked_at timestamptz, locked_by text, reopen_note text not null default '',
  created_at timestamptz not null default now(), created_by_name text, updated_at timestamptz not null default now(), updated_by_name text
);
create table if not exists public.po_ship_lines (
  id bigint generated always as identity primary key,
  bill_id bigint not null references public.po_ship_bills (id),
  n int not null, name text not null default '', code text not null default '', bill_no text not null default '',
  qty numeric, cartons numeric, cbm numeric, price numeric,
  amount numeric not null check (amount >= 0),
  order_id bigint references public.po_orders (id),
  decision text not null default '' check (decision in ('', 'theo_hang', 'khieu_nai', 'mot_phan', 'chi_phi')),
  accept numeric check (accept >= 0),                                      -- khiếu nại: số mình đồng ý trả
  claim_done boolean not null default false, note text not null default '',
  updated_at timestamptz not null default now(), updated_by_name text
);
create index if not exists po_ship_lines_b on public.po_ship_lines (bill_id);
create index if not exists po_ship_lines_o on public.po_ship_lines (order_id) where order_id is not null;

create table if not exists public.po_ship_pays (
  id bigint generated always as identity primary key,
  carrier text not null references public.po_carriers (id), day date not null,
  amount numeric not null check (amount > 0),                              -- theo loại tiền của hãng
  kind text not null default 'tra' check (kind in ('tra', 'can_tru')), note text not null default '', off boolean not null default false,
  updated_at timestamptz not null default now(), updated_by_name text
);

do $$ declare t text; begin
  foreach t in array array['po_carriers', 'po_ship_rates', 'po_ship_bills', 'po_ship_lines', 'po_ship_pays'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('drop policy if exists %1$s_read on public.%1$s', t);
    execute format('create policy %1$s_read on public.%1$s for select to authenticated using ((select public.po_can()))', t);
    if t in ('po_carriers', 'po_ship_rates', 'po_ship_pays') then          -- hoá đơn chỉ sửa qua hàm bên dưới
      execute format('grant insert, update on public.%I to authenticated', t);
      execute format('drop policy if exists %1$s_ins on public.%1$s', t);
      execute format('create policy %1$s_ins on public.%1$s for insert to authenticated with check ((select public.po_can()))', t);
      execute format('drop policy if exists %1$s_upd on public.%1$s', t);
      execute format('create policy %1$s_upd on public.%1$s for update to authenticated using ((select public.po_can())) with check ((select public.po_can()))', t);
    end if;
    execute format('drop trigger if exists %1$s_stamp on public.%1$s', t);
    execute format('create trigger %1$s_stamp before insert or update on public.%1$s for each row execute function public.po_items_trg()', t);
    execute format('drop trigger if exists %1$s_log on public.%1$s', t);
    execute format('create trigger %1$s_log after %2$s on public.%1$s for each row execute function public.po_log_trg()', t, case t when 'po_ship_lines' then 'update' else 'insert or update' end);
  end loop;
end $$;

-- ---------- cước trên đơn: tính lại, giữ số ước tính, khoá sau khi chốt ----------
create or replace function public.po_orders_cuoc_trg() returns trigger
language plpgsql security definer set search_path = public as $$
declare imp boolean := coalesce(current_setting('po.import', true), '') = '1'; sys boolean := coalesce(current_setting('po.cuoc', true), '') = '1'; v numeric; b jsonb;
begin
  if tg_op = 'UPDATE' and not sys then
    new.freight_bill := old.freight_bill; new.freight_cny := old.freight_cny; new.freight_prev := old.freight_prev; new.cbm_real := old.cbm_real; new.cartons_real := old.cartons_real;
    if old.freight_bill is not null then
      if not imp and ((new.freight_real, new.freight_ref, new.freight_date) is distinct from (old.freight_real, old.freight_ref, old.freight_date)
          or new.boxes is distinct from old.boxes or new.shipper is distinct from old.shipper or new.code is distinct from old.code or new.status = 'huy') then
        raise exception 'Cước của đơn này đã chốt theo hoá đơn của hãng. Muốn đổi thì vào Cước vận chuyển, mở lại hoá đơn đó trước.'; end if;
      new.freight_real := old.freight_real; new.freight_ref := old.freight_ref; new.freight_date := old.freight_date; new.shipper := old.shipper; new.boxes := old.boxes;
      if new.status = 'huy' then new.status := old.status; end if;
    end if;
  elsif tg_op = 'INSERT' then new.freight_bill := null; new.freight_cny := null; new.freight_prev := null; new.cbm_real := null; new.cartons_real := null; end if;

  -- số khối từ kích thước thùng
  new.cbm := null; new.cartons := null;
  if jsonb_typeof(new.boxes) is distinct from 'array' then raise exception 'Kích thước thùng không đúng dạng.'; end if;
  if jsonb_array_length(new.boxes) > 0 then
    if jsonb_array_length(new.boxes) > 100 then raise exception 'Tối đa 100 dòng kích thước.'; end if;
    for b in select value from jsonb_array_elements(new.boxes) loop
      if coalesce((b ->> 'd')::numeric, 0) not between 0.1 and 1000 or coalesce((b ->> 'r')::numeric, 0) not between 0.1 and 1000 or coalesce((b ->> 'c')::numeric, 0) not between 0.1 and 1000
        or coalesce((b ->> 'n')::numeric, 0) not between 1 and 100000 then raise exception 'Kích thước thùng phải từ 0,1 đến 1.000 cm, số thùng từ 1.'; end if;
    end loop;
    select sum((x ->> 'd')::numeric * (x ->> 'r')::numeric * (x ->> 'c')::numeric * (x ->> 'n')::numeric) / 1000000, sum((x ->> 'n')::numeric) into new.cbm, new.cartons from jsonb_array_elements(new.boxes) x;
  end if;
  v := coalesce(new.cbm, new.cbm_est);
  if new.ship_price is not null and v is not null then new.freight_est := round(v * new.ship_price * case new.ship_cur when 'CNY' then new.rate else 1 end); end if;
  if new.freight_cny is not null then new.freight_real := round(new.freight_cny * new.rate); end if;

  if tg_op = 'INSERT' then new.freight_first := new.freight_est; new.est_by := case when imp then 'File Excel' else public.po_who() end;
  else
    -- có kích thước thật thì bỏ số cước chưa đối chiếu
    if new.boxes is distinct from old.boxes and new.freight_date is null and new.freight_bill is null then new.freight_real := null; end if;
    new.freight_first := old.freight_first; new.est_by := old.est_by;
    if new.freight_est is distinct from old.freight_est and new.cbm is null and old.cbm is null and new.freight_bill is null and new.freight_date is null and old.status in ('cho_dat', 'da_dat') then
      new.freight_first := new.freight_est; new.est_by := case when imp then 'File Excel' else public.po_who() end; end if;
  end if;
  return new;
end $$;
revoke all on function public.po_orders_cuoc_trg() from public, anon, authenticated;

-- Đơn đang có: số cước hiện tại là số ước tính. Không đụng giờ sửa, không ghi lịch sử.
alter table public.po_orders disable trigger user;
update public.po_orders set freight_first = freight_est, est_by = case when src_key is not null then 'File Excel' else created_by_name end where freight_first is null;
alter table public.po_orders enable trigger user;

-- Tên trigger xếp sau po_orders_src, trước po_orders_trg (PostgreSQL chạy theo thứ tự tên).
drop trigger if exists po_orders_src2 on public.po_orders;
create trigger po_orders_src2 before insert or update on public.po_orders for each row execute function public.po_orders_cuoc_trg();

-- Vá trên bản đang chạy; khác bản đã kiểm tra thì dừng, không đổi gì.
do $$
declare d text; a text;
begin
  d := pg_get_functiondef('public.po_orders_trg()'::regprocedure);
  if strpos(d, 'new.freight_date is not null') = 0 then
    a := 'coalesce(case when new.status = ''da_ve'' then new.freight_real end, new.freight_est)';
    if strpos(d, a) = 0 then raise exception 'Hàm po_orders_trg khác bản đã kiểm tra, dừng lại, chưa đổi gì.'; end if;
    execute replace(d, a, 'coalesce(case when new.status = ''da_ve'' or new.freight_date is not null then new.freight_real end, new.freight_est)');
  end if;
  d := pg_get_functiondef('public.po_orders_src_trg()'::regprocedure);
  if strpos(d, 'po.cuoc') = 0 then
    a := 'if coalesce(current_setting(''po.import'', true), '''') = ''1'' then return new; end if;';
    if strpos(d, a) = 0 or strpos(d, '''src_key'', ''src_edited'',') = 0 then raise exception 'Hàm po_orders_src_trg khác bản đã kiểm tra, dừng lại, chưa đổi gì.'; end if;
    d := replace(d, a, a || ' if coalesce(current_setting(''po.cuoc'', true), '''') = ''1'' then return new; end if;');
    execute replace(d, '''src_key'', ''src_edited'',', '''src_key'', ''src_edited'', ''boxes'', ''tq_date'', ''cbm'', ''cartons'', ''freight_first'', ''est_by'', ''ship_kind'', ''ship_price'', ''ship_cur'', ''cbm_est'',');
  end if;
end $$;

-- ---------- đối chiếu ----------
-- Phần cước đã tính ở nơi khác trước hoá đơn này (đồng): hoá đơn đã chốt trên web + số đã xác nhận trong file cũ.
create or replace function public.po_ship_file(o public.po_orders, p_day date) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(case when x.d is not null and x.d < p_day - 3 then x.r end, 0)
  from (select case when o.freight_bill is null then o.freight_date else (o.freight_prev ->> 'date')::date end d,
               case when o.freight_bill is null then o.freight_real else (o.freight_prev ->> 'real')::numeric end r) x $$;

create or replace function public.po_ship_check(p_bill bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  with b as (select * from public.po_ship_bills where id = p_bill and (select public.po_can())),
  g as (
    select l.order_id, min(l.n) n, array_agg(l.id order by l.n) ids, sum(l.amount) amt, sum(l.cbm) cbm, sum(l.cartons) cartons, max(l.price) price, min(l.price) price_min,
      max(l.decision) decision, sum(l.accept) accept, bool_or(l.claim_done) claim_done, max(l.note) note
    from public.po_ship_lines l join b on b.id = l.bill_id group by l.order_id, case when l.order_id is null then l.id end),
  x as (
    select g.*, b.cur, case b.cur when 'CNY' then o.rate else 1 end f, o.id is not null has,
      case when o.ship_price is not null and coalesce(o.cbm, o.cbm_est) is not null then coalesce(o.cbm, o.cbm_est) * o.ship_price * case o.ship_cur when 'CNY' then o.rate else 1 end else o.freight_est end web,
      public.po_ship_file(o, least(b.bill_date, (select min(b3.bill_date) from public.po_ship_lines l3 join public.po_ship_bills b3 on b3.id = l3.bill_id where l3.order_id = o.id and b3.status = 'chot' and l3.decision <> 'chi_phi'))) + coalesce((select sum(case l2.decision when 'khieu_nai' then coalesce(l2.accept, 0) else l2.amount end * case b2.cur when 'CNY' then o.rate else 1 end)
        from public.po_ship_lines l2 join public.po_ship_bills b2 on b2.id = l2.bill_id
        where l2.order_id = o.id and b2.id <> b.id and b2.status = 'chot' and l2.decision <> 'chi_phi'), 0) prior
    from g cross join b left join public.po_orders o on o.id = g.order_id)
  select coalesce(jsonb_agg(jsonb_build_object('order_id', order_id, 'ids', ids, 'n', n, 'amount', amt, 'cbm', cbm, 'cartons', cartons, 'price', price, 'price_min', price_min,
      'decision', decision, 'accept', accept, 'claim_done', claim_done, 'note', note,
      'web', case when has then round(web / f, 2) end, 'prior', case when has then round(prior / f, 2) end, 'diff', case when has then round(amt + (prior - web) / f, 2) end,
      'ok', has and abs(amt * f + prior - web) <= 1000,
      'need', decision = '' and not (has and abs(amt * f + prior - web) <= 1000)) order by n), '[]') from x $$;

-- Ghi cước của các hoá đơn đã chốt vào đơn; không còn hoá đơn nào thì trả về số trước khi chốt.
create or replace function public.po_ship_apply(p_order bigint) returns void
language plpgsql security definer set search_path = public as $$
declare o public.po_orders; s record; last record; pv numeric;
begin
  select * into o from public.po_orders where id = p_order for update; if not found then return; end if;
  select count(*) k, bool_and(b.cur = 'CNY') cny, sum(a.v) native, sum(a.v * case b.cur when 'CNY' then o.rate else 1 end) vnd, sum(l.cbm) cbm, sum(l.cartons) cartons, min(b.bill_date) d0 into s
    from public.po_ship_lines l join public.po_ship_bills b on b.id = l.bill_id cross join lateral (select case l.decision when 'khieu_nai' then coalesce(l.accept, 0) else l.amount end v) a
    where l.order_id = p_order and b.status = 'chot' and l.decision <> 'chi_phi';
  perform set_config('po.cuoc', '1', true);
  if s.k = 0 then
    if o.freight_bill is not null then
      update public.po_orders set freight_real = (o.freight_prev ->> 'real')::numeric, freight_ref = coalesce(o.freight_prev ->> 'ref', ''), freight_date = (o.freight_prev ->> 'date')::date,
        freight_bill = null, freight_cny = null, freight_prev = null, cbm_real = null, cartons_real = null where id = p_order;
    end if;
  else
    select b.id, b.bill_date, b.ref, bool_or(l.decision = 'mot_phan') part into last from public.po_ship_lines l join public.po_ship_bills b on b.id = l.bill_id
      where l.order_id = p_order and b.status = 'chot' and l.decision <> 'chi_phi' group by b.id order by b.bill_date desc, b.id desc limit 1;
    pv := public.po_ship_file(o, s.d0);
    update public.po_orders set freight_prev = case when o.freight_bill is null then jsonb_build_object('real', o.freight_real, 'ref', o.freight_ref, 'date', o.freight_date) else o.freight_prev end,
      freight_bill = last.id, freight_ref = last.ref, cbm_real = case when last.part or pv > 0 then null else s.cbm end, cartons_real = case when last.part or pv > 0 then null else s.cartons end,
      freight_cny = case when not last.part and s.cny and pv = 0 then s.native end,
      freight_real = case when not last.part then round(s.vnd + pv) end,       -- hãng mới tính một phần: giá vốn vẫn dùng số tạm tính
      freight_date = case when not last.part then last.bill_date end where id = p_order;
  end if;
  perform set_config('po.cuoc', '', true);
end $$;

create or replace function public.po_ship_save(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare c public.po_carriers; i bigint; d date := (p ->> 'bill_date')::date; k int;
begin
  if not public.po_can() then raise exception 'Tài khoản này không có quyền nhập hoá đơn cước.'; end if;
  select * into c from public.po_carriers where id = p ->> 'carrier' for update; if not found then raise exception 'Chưa chọn hãng vận chuyển.'; end if;
  if d is null then raise exception 'Chưa chọn ngày hoá đơn.'; end if;
  k := jsonb_array_length(coalesce(p -> 'lines', '[]')); if k = 0 then raise exception 'Hoá đơn chưa có dòng nào.'; end if; if k > 1000 then raise exception 'Mỗi hoá đơn tối đa 1.000 dòng.'; end if;
  if exists (select 1 from public.po_ship_bills b where b.carrier = c.id and b.bill_date = d and lower(btrim(b.ref)) = lower(btrim(coalesce(p ->> 'ref', ''))) and b.status <> 'huy') then
    raise exception 'Hoá đơn % ngày % đã có trên web. Nếu là hoá đơn khác cùng ngày, ghi thêm số hoá đơn để phân biệt.', c.id, to_char(d, 'DD/MM/YYYY'); end if;
  insert into public.po_ship_bills (carrier, cur, bill_date, ref, file_name, total, created_by_name)
    values (c.id, c.cur, d, btrim(coalesce(p ->> 'ref', '')), coalesce(p ->> 'file_name', ''), (p ->> 'total')::numeric, public.po_who()) returning id into i;
  insert into public.po_ship_lines (bill_id, n, name, code, bill_no, qty, cartons, cbm, price, amount, order_id)
    select i, x.ord, left(coalesce(x.v ->> 'name', ''), 300), left(coalesce(x.v ->> 'code', ''), 60), left(coalesce(x.v ->> 'bill_no', ''), 80), (x.v ->> 'qty')::numeric, (x.v ->> 'cartons')::numeric, (x.v ->> 'cbm')::numeric,
      (x.v ->> 'price')::numeric, (x.v ->> 'amount')::numeric, (x.v ->> 'order_id')::bigint
    from jsonb_array_elements(p -> 'lines') with ordinality x(v, ord);
  return i;
end $$;

-- Sửa dòng: ghép đơn, cách xử lý. Hoá đơn đã chốt chỉ được cập nhật kết quả khiếu nại.
create or replace function public.po_ship_line(p_ids bigint[], p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare b public.po_ship_bills; l public.po_ship_lines; first boolean := true; amt numeric; acc numeric := (p ->> 'accept')::numeric; od bigint;
begin
  if not public.po_can() then raise exception 'Tài khoản này không có quyền sửa hoá đơn cước.'; end if;
  if (select count(distinct bill_id) from public.po_ship_lines where id = any (p_ids)) <> 1 then raise exception 'Không thấy dòng hoá đơn này. Tải lại trang.'; end if;
  select * into b from public.po_ship_bills where id = (select bill_id from public.po_ship_lines where id = any (p_ids) limit 1) for update;
  select sum(amount), max(order_id) into amt, od from public.po_ship_lines where id = any (p_ids);
  if acc > amt then raise exception 'Số đồng ý trả đang lớn hơn số hãng báo.'; end if;
  if b.status = 'chot' then
    if not (p ? 'claim_done') or exists (select 1 from public.po_ship_lines where id = any (p_ids) and decision <> 'khieu_nai') then raise exception 'Hoá đơn này đã chốt. Mở lại hoá đơn rồi mới sửa được.'; end if;
  elsif b.status <> 'mo' then raise exception 'Hoá đơn này đã bỏ.'; end if;
  if p ->> 'decision' = 'khieu_nai' and acc is null then raise exception 'Chưa nhập số tiền mình đồng ý trả.'; end if;
  if p ->> 'decision' in ('theo_hang', 'mot_phan') and od is null then raise exception 'Dòng này chưa ghép với đơn nào.'; end if;
  for l in select * from public.po_ship_lines where id = any (p_ids) order by n loop
    update public.po_ship_lines set
      order_id = case when b.status = 'mo' and p ? 'order_id' then (p ->> 'order_id')::bigint else order_id end,
      decision = case when b.status = 'mo' and p ? 'order_id' then '' when b.status = 'mo' and p ? 'decision' then p ->> 'decision' else decision end,
      accept = case when acc is not null then case when first then acc else 0 end when p ? 'decision' or p ? 'order_id' then null else accept end,
      claim_done = coalesce((p ->> 'claim_done')::boolean, false), note = coalesce(p ->> 'note', note) where id = l.id;
    first := false;
  end loop;
  if b.status = 'chot' and od is not null then perform public.po_ship_apply(od); end if;
end $$;

create or replace function public.po_ship_state(p_id bigint, p_st text, p_reason text default '') returns void
language plpgsql security definer set search_path = public as $$
declare b public.po_ship_bills; k int; o bigint;
begin
  if not public.po_can() then raise exception 'Tài khoản này không có quyền chốt hoá đơn cước.'; end if;
  select * into b from public.po_ship_bills where id = p_id for update; if not found then raise exception 'Không thấy hoá đơn này.'; end if;
  if b.status = p_st then return; end if;
  if b.status = 'mo' and p_st = 'chot' then
    select count(*) into k from jsonb_array_elements(public.po_ship_check(p_id)) x where (x ->> 'need')::boolean;
    if k > 0 then raise exception 'Còn % dòng chưa xử lý, chưa chốt được.', k; end if;
    if b.total is not null and abs(b.total - (select sum(amount) from public.po_ship_lines where bill_id = p_id)) > 1 + 0.0001 * b.total then raise exception 'Cộng các dòng không khớp tổng ghi trên hoá đơn. Kiểm tra lại file.'; end if;
    update public.po_ship_bills set status = 'chot', locked_at = now(), locked_by = public.po_who() where id = p_id;
  elsif b.status = 'chot' and p_st = 'mo' then
    if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Cần ghi lý do mở lại hoá đơn đã chốt.'; end if;
    update public.po_ship_bills set status = 'mo', locked_at = null, locked_by = null, reopen_note = btrim(p_reason) where id = p_id;
  elsif b.status = 'mo' and p_st = 'huy' then update public.po_ship_bills set status = 'huy' where id = p_id;
  elsif b.status = 'huy' and p_st = 'mo' then
    if exists (select 1 from public.po_ship_bills x where x.id <> b.id and x.carrier = b.carrier and x.bill_date = b.bill_date and lower(x.ref) = lower(b.ref) and x.status <> 'huy') then raise exception 'Đã có hoá đơn khác cùng ngày, cùng số.'; end if;
    update public.po_ship_bills set status = 'mo' where id = p_id;
  else raise exception 'Hoá đơn đã chốt phải mở lại trước khi bỏ.'; end if;
  if 'chot' in (b.status, p_st) then
    for o in select distinct order_id from public.po_ship_lines where bill_id = p_id and order_id is not null order by 1 loop perform public.po_ship_apply(o); end loop;
  end if;
end $$;

-- Khoản chi trong Sổ thu chi khớp hãng. Chưa khai hạng mục hay từ khoá thì không lấy khoản nào.
create or replace function public.po_ship_cash(p_cur text, p_cat text, p_kw text, p_from date) returns table (day date, note text, cat text, vnd numeric, amt numeric)
language sql stable security definer set search_path = public as $$
  select t.day, t.note, t.cat, t.vnd,
    case when p_cur = 'VND' then t.vnd when t.currency = 'CNY' then t.amount else t.vnd / (select f.rate from public.fx_daily f where f.currency = 'CNY' and f.day <= t.day order by f.day desc limit 1) end
  from public.cash_txns t
  where (select public.po_can()) and t.kind = 'chi' and t.day >= coalesce(p_from, '2000-01-01')
    and (btrim(coalesce(p_cat, '')) <> '' or btrim(coalesce(p_kw, '')) <> '')
    and (btrim(coalesce(p_cat, '')) = '' or normalize(lower(btrim(t.cat)), NFC) = normalize(lower(btrim(p_cat)), NFC))
    and (btrim(coalesce(p_kw, '')) = '' or exists (select 1 from unnest(string_to_array(p_kw, ',')) w where btrim(w) <> '' and strpos(normalize(lower(t.note), NFC), normalize(lower(btrim(w)), NFC)) > 0)) $$;

create or replace function public.po_ship_try(p_cur text, p_cat text, p_kw text, p_from date) returns jsonb
language sql stable security definer set search_path = public as $$
  with c as materialized (select * from public.po_ship_cash(p_cur, p_cat, p_kw, p_from))
  select jsonb_build_object('n', count(*), 'amt', coalesce(round(sum(amt), 2), 0), 'rows', coalesce((select jsonb_agg(x) from (select * from c order by day desc limit 10) x), '[]')) from c $$;

create or replace function public.po_ship_debt() returns jsonb
language sql stable security definer set search_path = public as $$
  select case when public.po_can() then coalesce(jsonb_agg(to_jsonb(c) || jsonb_build_object(
      'billed', coalesce(b.v, 0), 'claim', coalesce(b.kn, 0), 'claim_n', coalesce(b.nkn, 0), 'cash', coalesce(m.v, 0), 'cash_n', m.n, 'manual', coalesce(p.v, 0),
      'due', c.open_amt + coalesce(b.v, 0) - coalesce(m.v, 0) - coalesce(p.v, 0), 'wait_n', w.n, 'wait_vnd', coalesce(w.v, 0)) order by array_position(array['TTH', 'HCE', 'AFG'], c.id), c.id), '[]') end
  from public.po_carriers c
  left join lateral (select sum(case l.decision when 'khieu_nai' then coalesce(l.accept, 0) else l.amount end) v,
      sum(l.amount - coalesce(l.accept, 0)) filter (where l.decision = 'khieu_nai' and not l.claim_done) kn, count(*) filter (where l.decision = 'khieu_nai' and not l.claim_done) nkn
    from public.po_ship_lines l join public.po_ship_bills x on x.id = l.bill_id where x.carrier = c.id and x.status = 'chot' and x.bill_date >= coalesce(c.open_date, '2000-01-01')) b on true
  left join lateral (select sum(amt) v, count(*) n from public.po_ship_cash(c.cur, c.pay_cat, c.pay_kw, c.open_date)) m on true
  left join lateral (select sum(amount) v from public.po_ship_pays y where y.carrier = c.id and not y.off and y.day >= coalesce(c.open_date, '2000-01-01')) p on true
  left join lateral (select count(*) n, sum(o.freight_est) v from public.po_orders o where o.shipper = c.id and o.status = 'da_ve' and o.freight_date is null and o.recv_date >= coalesce(c.open_date, '2000-01-01')
      and not exists (select 1 from public.po_ship_lines l join public.po_ship_bills x on x.id = l.bill_id where l.order_id = o.id and x.status <> 'huy')) w on true $$;

revoke all on function public.po_ship_file(public.po_orders, date), public.po_ship_apply(bigint), public.po_ship_cash(text, text, text, date) from public, anon, authenticated;
revoke all on function public.po_ship_check(bigint), public.po_ship_save(jsonb), public.po_ship_line(bigint[], jsonb), public.po_ship_state(bigint, text, text), public.po_ship_try(text, text, text, date), public.po_ship_debt() from public, anon;
grant execute on function public.po_ship_check(bigint), public.po_ship_save(jsonb), public.po_ship_line(bigint[], jsonb), public.po_ship_state(bigint, text, text), public.po_ship_try(text, text, text, date), public.po_ship_debt() to authenticated;

commit;
notify pgrst, 'reload schema';
select 'Đã bật phần Cước vận chuyển trong Mua hàng.' as ket_qua;
