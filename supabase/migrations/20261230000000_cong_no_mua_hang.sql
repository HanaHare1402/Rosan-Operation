-- Công nợ → Công nợ mua hàng (tài khoản 331), theo mẫu báo cáo của MISA.
--   Phát sinh Có (phải trả thêm) = tiền hàng bên mua hộ đã mua (Mua hàng) + cước đã chốt (hoá đơn cước đã chốt, hoặc cước có ngày xác nhận trong file nhập) + khoản tăng nợ ghi tay.
--   Phát sinh Nợ (đã trả)        = khoản chi trong Sổ thu chi khớp thiết lập + khoản trả / cấn trừ ghi tay ở phần Cước + tiền hàng được hoàn + khoản giảm nợ ghi tay.
--   Số dư dương = công ty còn phải trả (dư Có); âm = đã trả trước / trả thừa (dư Nợ).
-- Phân quyền: xem = admin, lãnh đạo, kế toán, kế toán viên. Nhập / sửa = admin, kế toán, kế toán viên. Không ai xoá hẳn; bỏ khoản ghi tay chỉ admin và kế toán.
-- Chỉ đọc số liệu Mua hàng, Sổ thu chi; không sửa hai phần đó. Chạy sau 20261226050000_mua_hang_cuoc.sql. Chạy lại nhiều lần không lỗi.

begin;

do $$ begin
  if to_regprocedure('public.po_ship_debt()') is null then raise exception 'Cần chạy file 20261226050000_mua_hang_cuoc.sql trước, rồi chạy lại file này.'; end if;
end $$;

create or replace function public.ap_can(p_edit boolean default false) returns boolean
language sql stable security definer set search_path = public as $$
  select public.has_role('admin', 'ke_toan', 'ke_toan_vien') or (not p_edit and public.has_role('lanh_dao')) $$;

create table if not exists public.ap_partners (
  id text primary key check (id = upper(btrim(id)) and length(id) between 1 and 40),   -- mã, trùng tên Bên mua hộ / Bên vận chuyển trên đơn mua hàng
  name text not null check (length(btrim(name)) between 1 and 120),
  cur text not null default 'VND' check (cur in ('VND', 'CNY')),                        -- theo dõi nợ bằng đồng hay tệ
  open_date date, open_amt numeric not null default 0, open_vnd numeric not null default 0,   -- số dư đầu kỳ (dương = còn phải trả)
  goods_by text not null default 'dat' check (goods_by in ('dat', 've', 'khong')),      -- ghi nợ tiền hàng: ngày đặt / ngày hàng về / không tính
  pay_cat text not null default '', pay_kw text not null default '',                    -- tìm khoản đã trả trong Sổ thu chi
  pay_fund text references public.cash_funds (id) on delete set null,
  sort int not null default 0, off boolean not null default false,
  updated_at timestamptz not null default now(), updated_by_name text
);
insert into public.ap_partners (id, name, cur, pay_cat, pay_kw, sort)
  select v.id, v.name, c.cur, c.pay_cat, c.pay_kw, v.s from (values ('AFG', 'AFG - mua hàng', 1), ('HCE', 'HCE', 2), ('TTH', 'TTH', 3)) v(id, name, s) join public.po_carriers c on c.id = v.id
  on conflict (id) do nothing;

create table if not exists public.ap_vouchers (
  id bigint generated always as identity primary key,
  partner text not null references public.ap_partners (id),
  day date not null, kind text not null check (kind in ('tang', 'giam')),
  amount numeric not null check (amount > 0), vnd numeric not null check (vnd > 0),
  note text not null check (length(btrim(note)) between 1 and 500),
  off boolean not null default false, created_at timestamptz not null default now(), created_by_name text,
  updated_at timestamptz not null default now(), updated_by_name text
);
create index if not exists ap_vouchers_key on public.ap_vouchers (partner, day);

create or replace function public.ap_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.updated_at := clock_timestamp(); new.updated_by_name := public.po_who();
  if tg_table_name = 'ap_vouchers' and tg_op = 'INSERT' then new.created_at := now(); new.created_by_name := public.po_who(); end if;
  if tg_op = 'UPDATE' and new.off is distinct from old.off and auth.uid() is not null and not public.has_role('admin', 'ke_toan') then
    raise exception 'Chỉ admin và kế toán được bỏ hoặc khôi phục.'; end if;
  return new;
end $$;

do $$ declare t text; begin
  foreach t in array array['ap_partners', 'ap_vouchers'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select, insert, update on public.%I to authenticated', t);
    execute format('drop policy if exists %I on public.%I', t || '_read', t);
    execute format('create policy %I on public.%I for select to authenticated using ((select public.ap_can()))', t || '_read', t);
    execute format('drop policy if exists %I on public.%I', t || '_ins', t);
    execute format('create policy %I on public.%I for insert to authenticated with check ((select public.ap_can(true)))', t || '_ins', t);
    execute format('drop policy if exists %I on public.%I', t || '_upd', t);
    execute format('create policy %I on public.%I for update to authenticated using ((select public.ap_can(true))) with check ((select public.ap_can(true)))', t || '_upd', t);
    execute format('drop trigger if exists %I on public.%I', t || '_stamp', t);
    execute format('create trigger %I before insert or update on public.%I for each row execute function public.ap_stamp()', t || '_stamp', t);
    execute format('drop trigger if exists %I on public.%I', t || '_log', t);
    execute format('create trigger %I after insert or update on public.%I for each row execute function public.po_log_trg()', t || '_log', t);
  end loop;
end $$;

-- Tỷ giá tệ của một ngày: gần nhất trước đó, không có thì ngày sớm nhất sau đó, không có nữa thì tỷ giá đơn mua gần nhất.
create or replace function public.ap_cny(p_day date) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select f.rate from public.fx_daily f where f.currency = 'CNY' and f.day <= p_day and f.rate > 0 order by f.day desc limit 1),
                  (select f.rate from public.fx_daily f where f.currency = 'CNY' and f.rate > 0 order by f.day limit 1),
                  (select o.rate from public.po_orders o where o.order_date <= p_day order by o.order_date desc, o.id desc limit 1),
                  (select o.rate from public.po_orders o order by o.order_date limit 1)) $$;

-- Khoản chi trong Sổ thu chi khớp thiết lập (các điều kiện đã khai phải cùng đúng). Chưa khai gì thì không lấy khoản nào.
create or replace function public.ap_cash(p_cur text, p_cat text, p_kw text, p_fund text, p_from date)
returns table (id bigint, day date, note text, cat text, amt numeric, vnd numeric)
language sql stable security definer set search_path = public as $$
  select t.id, t.day, t.note, t.cat, case when p_cur = 'VND' then t.vnd when t.currency = 'CNY' then t.amount else round(t.vnd / public.ap_cny(t.day), 2) end, t.vnd
  from public.cash_txns t
  where t.kind = 'chi' and t.day >= coalesce(p_from, '2000-01-01')
    and (btrim(coalesce(p_cat, '')) <> '' or btrim(coalesce(p_kw, '')) <> '' or coalesce(p_fund, '') <> '')
    and (coalesce(p_fund, '') = '' or t.fund_id = p_fund)
    and (btrim(coalesce(p_cat, '')) = '' or normalize(lower(btrim(t.cat)), NFC) = normalize(lower(btrim(p_cat)), NFC))
    and (btrim(coalesce(p_kw, '')) = '' or exists (select 1 from unnest(string_to_array(p_kw, ',')) w where btrim(w) <> '' and strpos(normalize(lower(t.note), NFC), normalize(lower(btrim(w)), NFC)) > 0)) $$;

create or replace function public.ap_try(p_cur text, p_cat text, p_kw text, p_fund text, p_from date) returns jsonb
language sql stable security definer set search_path = public as $$
  with c as materialized (select * from public.ap_cash(p_cur, p_cat, p_kw, p_fund, p_from) where (select public.ap_can(true)))
  select jsonb_build_object('n', count(*), 'amt', coalesce(sum(amt), 0), 'vnd', coalesce(sum(vnd), 0),
    'rows', coalesce((select jsonb_agg(x) from (select * from c order by day desc, id desc limit 10) x), '[]')) from c $$;

-- Toàn bộ phát sinh từ ngày bắt đầu theo dõi. s = 1: phải trả thêm (Có), -1: đã trả / giảm nợ (Nợ). a: số theo tiền theo dõi (đồng / tệ), v: quy ra đồng.
create or replace function public.ap_report() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not public.ap_can() then raise exception 'Tài khoản này không có quyền xem công nợ mua hàng.'; end if;
  with p as materialized (select *, coalesce(open_date, '2000-01-01'::date) d0 from public.ap_partners where not off),
  o as materialized (
    select o.*, upper(btrim(o.buyer)) b, upper(btrim(o.shipper)) sh, (o.qty * o.price_cny + o.ship_cny + o.pack_cny + o.other_cny) goods, coalesce(nullif(i.name_vi, ''), nullif(i.name_en, ''), '') nm
    from public.po_orders o left join public.po_items i on i.code = o.code where o.status in ('da_dat', 'da_ve')
  ),
  e as (
    -- tiền hàng
    select p.id pid, case p.goods_by when 've' then o.recv_date else o.order_date end d, 1 s, 'hang' t, o.code doc, o.nm || ' · ' || trim_scale(o.qty)::text || ' ' || o.unit note,
      case p.cur when 'CNY' then round(o.goods, 2) else round(o.goods * o.rate) end a, round(o.goods * o.rate) v, o.id ref, o.status = 'da_dat' way
    from p join o on o.b = p.id where p.goods_by <> 'khong' and o.goods > 0 and (p.goods_by = 'dat' or o.status = 'da_ve')
    union all
    -- tiền hàng được hoàn
    select p.id, o.recv_date, -1, 'hoan', o.code, o.nm, case p.cur when 'CNY' then round(o.refund_cny, 2) else round(o.refund_cny * o.rate) end, round(o.refund_cny * o.rate), o.id, false
    from p join o on o.b = p.id where p.goods_by <> 'khong' and o.status = 'da_ve' and o.claim_done and o.claim_kind = 'hoan_tien' and o.refund_cny > 0
    union all
    -- hoá đơn cước đã chốt
    select p.id, x.bill_date, 1, 'cuoc', coalesce(nullif(x.ref, ''), 'Hoá đơn cước'), x.n || ' dòng cước', case p.cur when 'CNY' then round(x.cny, 2) else round(x.vnd) end, round(x.vnd), x.id, false
    from p join (
      select b.id, b.carrier, b.bill_date, b.ref, count(*) n, sum(z.v * case b.cur when 'CNY' then coalesce(po.rate, public.ap_cny(b.bill_date)) else 1 end) vnd,
        sum(z.v / case b.cur when 'CNY' then 1 else coalesce(po.rate, public.ap_cny(b.bill_date)) end) cny
      from public.po_ship_bills b join public.po_ship_lines l on l.bill_id = b.id left join public.po_orders po on po.id = l.order_id
        cross join lateral (select case l.decision when 'khieu_nai' then coalesce(l.accept, 0) else l.amount end v) z
      where b.status = 'chot' group by b.id) x on upper(x.carrier) = p.id where x.vnd > 0
    union all
    -- cước đã xác nhận trong file nhập (chưa qua hoá đơn trên web; nếu đơn có thêm hoá đơn sau thì giữ phần hãng tính trước đó)
    select p.id, y.d, 1, 'cuoc', o.code, 'Cước ' || o.nm, case p.cur when 'CNY' then round(y.v / o.rate, 2) else round(y.v) end, round(y.v), o.id, false
    from p join o on o.sh = p.id cross join lateral (
      select case when o.freight_bill is null then o.freight_date else (o.freight_prev ->> 'date')::date end d,
        case when o.freight_bill is null then o.freight_real
          else public.po_ship_file(o0, (select min(b.bill_date) from public.po_ship_lines l join public.po_ship_bills b on b.id = l.bill_id where l.order_id = o.id and b.status = 'chot' and l.decision <> 'chi_phi')) end v
      from public.po_orders o0 where o0.id = o.id) y
    where y.d is not null and y.v > 0
    union all
    -- đã trả: Sổ thu chi, khoản ghi ở phần Cước
    select p.id, c.day, -1, 'tra', 'Sổ thu chi', coalesce(nullif(c.note, ''), c.cat), c.amt, c.vnd, c.id, false from p cross join lateral public.ap_cash(p.cur, p.pay_cat, p.pay_kw, p.pay_fund, p.open_date) c
    union all
    select p.id, y.day, -1, 'tra', case y.kind when 'can_tru' then 'Cấn trừ' else 'Trả cước' end, y.note,
      case when p.cur = k.cur then y.amount when p.cur = 'CNY' then round(y.amount / public.ap_cny(y.day), 2) else round(y.amount * public.ap_cny(y.day)) end,
      case when k.cur = 'CNY' then round(y.amount * public.ap_cny(y.day)) else y.amount end, null, false
    from p join public.po_ship_pays y on upper(y.carrier) = p.id join public.po_carriers k on k.id = y.carrier where not y.off
    union all
    select p.id, y.day, case y.kind when 'tang' then 1 else -1 end, 'tay', 'Ghi tay', y.note, y.amount, y.vnd, y.id, false from p join public.ap_vouchers y on y.partner = p.id where not y.off
  )
  select jsonb_build_object(
    'partners', (select coalesce(jsonb_agg(to_jsonb(p) - 'd0' || jsonb_build_object('wait_n', w.n, 'wait_v', w.v, 'rate', case when p.cur = 'CNY' then public.ap_cny(current_date) end) order by p.sort, p.id), '[]')
      from p left join lateral (select count(*) n, coalesce(sum(coalesce(o.freight_real, o.freight_est)), 0) v from o
        where o.sh = p.id and o.status = 'da_ve' and o.freight_date is null and o.freight_bill is null and o.recv_date >= p.d0) w on true),
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('p', e.pid, 'd', e.d, 's', e.s, 't', e.t, 'doc', e.doc, 'n', e.note, 'a', e.a, 'v', e.v, 'ref', e.ref, 'way', e.way) order by e.d, e.s desc, e.t, e.ref), '[]')
      from e join p on p.id = e.pid where e.d >= p.d0),
    'funds', (select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'name', f.name) order by f.sort, f.name), '[]') from public.cash_funds f)) into r;
  return r;
end $$;

revoke all on function public.ap_can(boolean), public.ap_stamp(), public.ap_cny(date), public.ap_cash(text, text, text, text, date), public.ap_try(text, text, text, text, date), public.ap_report() from public, anon, authenticated;
grant execute on function public.ap_can(boolean), public.ap_try(text, text, text, text, date), public.ap_report() to authenticated;

commit;
notify pgrst, 'reload schema';
select 'Đã bật Công nợ mua hàng: ' || string_agg(id, ', ' order by sort) as ket_qua from public.ap_partners where not off;
