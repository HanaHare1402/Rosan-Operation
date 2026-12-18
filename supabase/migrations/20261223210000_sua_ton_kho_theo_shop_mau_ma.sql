-- SỬA LỖI: bảng Tồn kho và báo cáo Nhập xuất tồn bị mất 3 phần đã làm trước đó.
--
-- Nguyên nhân: hai file tăng tốc 20261223190000_ton_kho_nhanh.sql và 20261223200000_nhap_xuat_ton_nhanh.sql viết lại
-- hàm stock_report / stock_flow từ bản cũ, làm mất:
--   * gán kho theo SHOP của POS (20261223080000_kho_theo_shop.sql, 20261223100000_kho_theo_shop_chat.sql);
--   * kho lấy mã hàng theo MÃ MẪU MÃ (20261223130000_ma_mau_ma.sql) - VD Kho sách;
--   * kế toán viên xem được tồn kho (20261223060000_ktv_ton_kho.sql).
-- (Sổ chi tiết, phiếu nhập, các hàm kho khác không bị ảnh hưởng.)
--
-- File này:
--   1. Trả lại ngay cách tính cũ ĐÚNG (đọc thẳng từ đơn, có đủ 3 phần trên) cho Tồn kho và Nhập xuất tồn.
--   2. Bảng tổng hợp hàng gửi / hoàn ghi thêm mã mẫu mã; tổng hợp lại từ đầu (dần dần, như lần trước).
--   3. Cách nhanh (đọc bảng tổng hợp) đã có đủ 3 phần trên, nhưng CHỈ được dùng sau khi admin chạy file kiểm tra
--      supabase/checks/kich_hoat_ton_kho_nhanh.sql và mọi số khớp cách cũ. Chưa kiểm tra → luôn dùng cách cũ.
-- Chạy sau 20261223200000_nhap_xuat_ton_nhanh.sql. Chạy lại nhiều lần không lỗi (mỗi lần chạy lại phải kiểm tra lại).
-- Lưu ý cho lần sửa sau: KHÔNG viết lại các hàm kho từ file cũ; lấy bản đang chạy (pg_get_functiondef) rồi sửa.

begin;
set local statement_timeout = '2min';

-- ---------- 0. Công tắc "cách nhanh đã kiểm tra" (mặc định tắt) ----------
create table if not exists public.stock_fast (
  id int primary key default 1 check (id = 1),
  ok boolean not null default false,
  checked_at timestamptz,
  note text
);
alter table public.stock_fast enable row level security;
revoke all on public.stock_fast from public, anon, authenticated;
insert into public.stock_fast (id, ok, note) values (1, false, 'Chưa kiểm tra')
on conflict (id) do update set ok = false, checked_at = null, note = 'Chưa kiểm tra';

-- ---------- 1. Cách cũ: thêm lại đủ phần gán kho theo shop + mã mẫu mã (y hệt các file trước đã sửa) ----------
do $$
declare f text; d text; d2 text;
begin
  foreach f in array array['public.stock_report_old()', 'public.stock_flow_old(text,date,date)'] loop
    if to_regprocedure(f) is null then
      raise exception 'Chưa có hàm % - chạy 20261223190000_ton_kho_nhanh.sql và 20261223200000_nhap_xuat_ton_nhanh.sql trước.', f;
    end if;
    d := pg_get_functiondef(f::regprocedure);
    d2 := d;
    if position('pos_shop_ids' in d2) = 0 then   -- 20261223080000_kho_theo_shop.sql
      d2 := replace(d2, 'where btrim(x) <> '''') as names', 'where btrim(x) <> '''') as names, coalesce(w.pos_shop_ids, ''{}''::text[]) as shops');
      d2 := replace(d2, 'lower(btrim(o.warehouse)) = any(w.names)',
                        '(case when cardinality(w.shops) > 0 then o.shop_id = any(w.shops) else lower(btrim(o.warehouse)) = any(w.names) end)');
    end if;
    if position('w2.pos_shop_ids' in d2) = 0 then   -- 20261223100000_kho_theo_shop_chat.sql
      d2 := replace(d2, 'lower(btrim(o.warehouse)) = any(w.names) end',
        'lower(btrim(o.warehouse)) = any(w.names) and coalesce(o.shop_id, '''') <> all(array(select s2 from public.warehouses w2, unnest(w2.pos_shop_ids) s2)) end');
    end if;
    if position('stock_items(' in d2) = 0 then   -- 20261223130000_ma_mau_ma.sql
      d2 := replace(d2, 'coalesce(w.pos_shop_ids, ''{}''::text[]) as shops', 'coalesce(w.pos_shop_ids, ''{}''::text[]) as shops, coalesce(w.code_variant, false) as cv');
      d2 := replace(d2, 'jsonb_array_elements(coalesce(o.items, ''[]''::jsonb)) i',
                    'jsonb_array_elements(case when w.cv then public.stock_items(o.items, true) else coalesce(o.items, ''[]''::jsonb) end) i');
    end if;
    if position('w2.pos_shop_ids' in d2) = 0 or position('stock_items(o.items, true)' in d2) = 0 or position('as cv' in d2) = 0
       or position('lower(btrim(o.warehouse)) = any(w.names) and coalesce(o.shop_id' in d2) = 0 then
      raise exception 'Hàm % có dạng khác dự kiến, chưa sửa được - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.', f;
    end if;
    if d2 <> d then execute d2; end if;
  end loop;
end $$;

-- ---------- 2. Bảng tổng hợp: ghi thêm mã mẫu mã ----------
alter table public.stock_ship_daily add column if not exists vc text;   -- mã mẫu mã (đã cắt khoảng trắng; trống = null)

create or replace function public.stock_ship_agg(p_d1 date, p_d2 date, p_shop text)
returns setof public.stock_ship_daily
language sql stable as $$  -- không đặt search_path để Postgres gộp được vào câu hỏi của báo cáo (tên bảng đã ghi đủ public.)
  select o.local_day, o.shop_id, lower(btrim(o.warehouse)), o.status,
         (o.shipped_at at time zone 'UTC')::date,
         (o.shipped_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date,
         (o.returned_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date,
         coalesce(i->>'code', ''), max(i->>'name'),
         sum(coalesce((i->>'quantity')::numeric, 1)),
         sum(case when o.status = 5 then coalesce(nullif((i->>'ret')::numeric, 0), coalesce((i->>'quantity')::numeric, 1))
                  when o.status = 15 then coalesce((i->>'ret')::numeric, 0) else 0 end),
         nullif(btrim(i->>'vcode'), '')
  from public.orders o
  left join public.markets mk on mk.id = o.market_id
  cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
  where o.local_day >= p_d1 and o.local_day < p_d2 and o.shop_id = p_shop
    and o.shipped_at is not null and o.status in (2,3,4,5,15,16)
    and (coalesce(btrim(i->>'code'), '') <> '' or coalesce(btrim(i->>'vcode'), '') <> '')
  group by 1, 2, 3, 4, 5, 6, 7, 8, 12
$$;
revoke all on function public.stock_ship_agg(date, date, text) from public, anon, authenticated;

-- Tổng hợp lại mọi ngày (dần dần qua order_daily_refresh). Trong lúc đó Tồn kho / Nhập xuất tồn dùng cách cũ.
insert into public.stock_ship_dirty (day, shop_id)
select distinct local_day, shop_id from public.orders where local_day is not null
on conflict (day, shop_id) do nothing;

-- ---------- 3. Cách nhanh: có gán kho theo shop + mã mẫu mã ----------
create or replace function public.stock_report_new()
returns table (wh_id text, product_key text, code text, name text, as_of date, base numeric, nhap numeric, chuyen numeric,
               dieu_chinh numeric, ban numeric, hoan numeric, on_hand numeric, sold_30d numeric, last_sale date, unit_cost numeric,
               cho_gui numeric)
language sql stable security definer set search_path = public set jit = off set work_mem = '32MB' as $$
  with w as (
    select w.id, w.ret_from, (select max(c.as_of) from public.stock_counts c where c.wh_id = w.id) as as_of,
           array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names,
           coalesce(w.pos_shop_ids, '{}'::text[]) as shops, coalesce(w.code_variant, false) as cv,
           array(select s2 from public.warehouses w2, unnest(w2.pos_shop_ids) s2) as taken
    from public.warehouses w where w.active
  ),
  since as (select least(coalesce(min(as_of), current_date), current_date - 31) - 1 as d from w),
  c as (
    select c.wh_id, c.product_key, max(c.code) as code, max(c.name) as name, sum(c.qty) as qty
    from public.stock_counts c join w on w.id = c.wh_id and c.as_of = w.as_of group by 1, 2
  ),
  m as (
    select m.wh_id, m.product_key, max(m.code) as code, max(m.name) as name,
           sum(m.qty) filter (where m.kind = 'nhap') as nhap,
           sum(m.qty) filter (where m.kind in ('chuyen_di', 'chuyen_den')) as chuyen,
           sum(m.qty) filter (where m.kind = 'dieu_chinh') as dc
    from public.stock_moves m join w on w.id = m.wh_id and m.day >= w.as_of group by 1, 2
  ),
  -- Hàng đã rời kho / hoàn về từ mốc cần xem: đọc bảng tổng hợp sẵn (stock_ship_facts) thay vì đọc lại từng đơn.
  -- q = số lượng, rq = số lượng hoàn (đã cộng sẵn theo đơn); nhân với số lượng thành phần của combo ở dưới, như cũ.
  -- Kho theo shop POS (nếu kho đã chọn shop), không thì theo tên kho trên đơn; kho bật "mã mẫu mã" dùng mã mẫu mã (như stock_items).
  oi as materialized (
    select * from (
      select w.id as wid, w.as_of, greatest(w.as_of, coalesce(w.ret_from, w.as_of)) as rfrom, f.status,
             case when w.cv and f.vc is not null then f.vc else f.code end as code, f.name, f.q, f.rq, f.sd, f.rd
      from public.stock_ship_facts((select d from since)) f
      join w on (case when cardinality(w.shops) > 0 then f.shop_id = any(w.shops) else f.wh = any(w.names) and coalesce(f.shop_id, '') <> all(w.taken) end)
    ) x where coalesce(btrim(x.code), '') <> ''
  ),
  pp as materialized (select k.c, p.code, p.qty from (select distinct oi.code as c from oi) k cross join lateral public.stock_parts(k.c) p),
  li as (
    select oi.wid, oi.as_of, oi.rfrom, lower(btrim(p.code)) as pk, p.code as code,
           case when lower(btrim(p.code)) = lower(btrim(oi.code)) then oi.name end as name,
           oi.q * p.qty as q,
           oi.rq * p.qty as rq,
           oi.sd, oi.rd
    from oi join pp p on p.c = oi.code
  ),
  s as (
    select wid as wh_id, pk as product_key, max(code) as code, max(name) as name,
           sum(q) filter (where sd >= as_of) as ban,
           sum(rq) filter (where rd >= rfrom) as hoan,
           sum(q) filter (where sd >= current_date - 30) as sold_30d,
           max(sd) as last_sale
    from li group by 1, 2
  ),
  -- Chờ gửi: hàng của đơn đã lên nhưng chưa rời kho (mới, đã xác nhận, đóng gói, chờ lấy…), không tính đơn huỷ / xoá.
  pi as materialized (
    select w.id as wid, i
    from public.orders o
    join w on (case when cardinality(w.shops) > 0 then o.shop_id = any(w.shops) else lower(btrim(o.warehouse)) = any(w.names) and coalesce(o.shop_id, '') <> all(w.taken) end)
    cross join lateral jsonb_array_elements(case when w.cv then public.stock_items(o.items, true) else coalesce(o.items, '[]'::jsonb) end) i
    where o.inserted_at >= now() - interval '60 days' and coalesce(o.status, 0) not in (2,3,4,5,15,16,6,7)
      and coalesce(btrim(i->>'code'), '') <> ''
  ),
  ppe as (select k.c, p.code, p.qty from (select distinct pi.i->>'code' as c from pi) k cross join lateral public.stock_parts(k.c) p),
  pe as (
    select pi.wid as wh_id, lower(btrim(p.code)) as product_key, max(p.code) as code,
           max(case when lower(btrim(p.code)) = lower(btrim(i->>'code')) then i->>'name' end) as name,
           sum(coalesce((i->>'quantity')::numeric, 1) * p.qty) as q
    from pi join ppe p on p.c = pi.i->>'code'
    group by 1, 2
  ),
  k as (select wh_id, product_key from c union select wh_id, product_key from m union select wh_id, product_key from s
        union select wh_id, product_key from pe)
  select k.wh_id, k.product_key, coalesce(c.code, m.code, s.code, pe.code), coalesce(c.name, m.name, s.name, pe.name), w.as_of,
         coalesce(c.qty, 0), coalesce(m.nhap, 0), coalesce(m.chuyen, 0), coalesce(m.dc, 0), coalesce(s.ban, 0), coalesce(s.hoan, 0),
         case when w.as_of is not null then coalesce(c.qty, 0) + coalesce(m.nhap, 0) + coalesce(m.chuyen, 0) + coalesce(m.dc, 0) - coalesce(s.ban, 0) + coalesce(s.hoan, 0) end,
         coalesce(s.sold_30d, 0), s.last_sale,
         case when (select public.sees_cost()) then public.cost_at(coalesce(c.code, m.code, s.code, pe.code), coalesce(c.name, m.name, s.name, pe.name), current_date) end,
         coalesce(pe.q, 0)
  from k join w on w.id = k.wh_id
  left join c on c.wh_id = k.wh_id and c.product_key = k.product_key
  left join m on m.wh_id = k.wh_id and m.product_key = k.product_key
  left join s on s.wh_id = k.wh_id and s.product_key = k.product_key
  left join pe on pe.wh_id = k.wh_id and pe.product_key = k.product_key
$$;
revoke all on function public.stock_report_new() from public, anon, authenticated;

create or replace function public.stock_flow_new(p_wh text, p_from date, p_to date default null) returns jsonb
language sql stable security definer set search_path = public set jit = off as $$

  with w as (
    select w.id, w.ret_from, array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names,
           coalesce(w.pos_shop_ids, '{}'::text[]) as shops, coalesce(w.code_variant, false) as cv,
           array(select s2 from public.warehouses w2, unnest(w2.pos_shop_ids) s2) as taken
    from public.warehouses w where w.id = p_wh
      and (select public.my_role())::text in ('admin', 'lanh_dao', 'quan_ly', 'ke_toan')
  ),
  m as (
    select m.product_key as pk, max(m.code) as code, max(m.name) as name,
           coalesce(sum(m.qty) filter (where m.kind = 'nhap'), 0) as nhap,
           coalesce(sum(m.qty) filter (where m.kind = 'chuyen_den'), 0) as chuyen_den,
           coalesce(-sum(m.qty) filter (where m.kind = 'chuyen_di'), 0) as chuyen_di,
           coalesce(sum(m.qty) filter (where m.kind = 'dieu_chinh' and m.qty > 0), 0) as dc_cong,
           coalesce(-sum(m.qty) filter (where m.kind = 'dieu_chinh' and m.qty < 0), 0) as dc_tru
    from public.stock_moves m join w on w.id = m.wh_id
    where m.day >= p_from and (p_to is null or m.day < p_to) group by 1
  ),
  -- Hàng gửi / hoàn trong kỳ: đọc bảng tổng hợp sẵn (stock_ship_daily) thay vì đọc lại từng đơn; ngày vừa đổi vẫn tính thẳng từ đơn.
  fr as (
    select case when w.cv and f.vc is not null then f.vc else f.code end as code, f.name, f.q, f.rq, f.sd, f.rd
    from public.stock_ship_range(p_from, p_to) f
    join w on (case when cardinality(w.shops) > 0 then f.shop_id = any(w.shops) else f.wh = any(w.names) and coalesce(f.shop_id, '') <> all(w.taken) end)
  ),
  li as (
    select lower(btrim(p.code)) as pk, p.code as code,
           case when lower(btrim(p.code)) = lower(btrim(f.code)) then f.name end as name,
           f.q * p.qty as q,
           f.rq * p.qty as rq,
           f.sd, f.rd
    from fr f
    cross join lateral public.stock_parts(f.code) p
    where coalesce(btrim(f.code), '') <> ''
  ),
  s as (
    select pk, max(code) as code, max(name) as name,
           coalesce(sum(q) filter (where sd >= p_from and (p_to is null or sd < p_to)), 0) as ban,
           coalesce(sum(rq) filter (where rd >= greatest(p_from, coalesce((select ret_from from w), p_from)) and (p_to is null or rd < p_to)), 0) as hoan
    from li group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object('product_key', coalesce(m.pk, s.pk), 'code', coalesce(m.code, s.code), 'name', coalesce(m.name, s.name),
           'nhap', coalesce(m.nhap, 0), 'chuyen_den', coalesce(m.chuyen_den, 0), 'chuyen_di', coalesce(m.chuyen_di, 0),
           'dc_cong', coalesce(m.dc_cong, 0), 'dc_tru', coalesce(m.dc_tru, 0), 'ban', coalesce(s.ban, 0), 'hoan', coalesce(s.hoan, 0))), '[]'::jsonb)
  from m full join s on s.pk = m.pk
$$;
revoke all on function public.stock_flow_new(text, date, date) from public, anon, authenticated;

-- Chọn cách tính: cách nhanh chỉ khi đã kiểm tra khớp VÀ bảng tổng hợp đã xong hết.
create or replace function public.stock_fast_on() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select ok from public.stock_fast where id = 1), false) and not exists (select 1 from public.stock_ship_dirty)
$$;
revoke all on function public.stock_fast_on() from public, anon, authenticated;

create or replace function public.stock_report_core()
returns table (wh_id text, product_key text, code text, name text, as_of date, base numeric, nhap numeric, chuyen numeric,
               dieu_chinh numeric, ban numeric, hoan numeric, on_hand numeric, sold_30d numeric, last_sale date, unit_cost numeric,
               cho_gui numeric)
language sql stable security definer set search_path = public set jit = off as $$
  select * from public.stock_report_new() where public.stock_fast_on()
  union all
  select * from public.stock_report_old() where not public.stock_fast_on()
$$;
revoke all on function public.stock_report_core() from public, anon, authenticated;

-- Quyền xem như trước (có kế toán viên - 20261223060000_ktv_ton_kho.sql).
create or replace function public.stock_report()
returns table (wh_id text, product_key text, code text, name text, as_of date, base numeric, nhap numeric, chuyen numeric,
               dieu_chinh numeric, ban numeric, hoan numeric, on_hand numeric, sold_30d numeric, last_sale date, unit_cost numeric,
               cho_gui numeric)
language sql stable security definer set search_path = public set jit = off as $$
  select * from public.stock_report_core()
  where (select public.has_role('admin','lanh_dao','quan_ly','ke_toan','ke_toan_vien','kho','truong_team','marketing','truong_rd'))
$$;
revoke all on function public.stock_report() from public, anon;
grant execute on function public.stock_report() to authenticated;

create or replace function public.stock_flow(p_wh text, p_from date, p_to date default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if public.stock_fast_on() then return public.stock_flow_new(p_wh, p_from, p_to); end if;
  return public.stock_flow_old(p_wh, p_from, p_to);
end $$;
revoke all on function public.stock_flow(text, date, date) from public, anon;
grant execute on function public.stock_flow(text, date, date) to authenticated;

-- ---------- 4. Kiểm tra rồi bật cách nhanh (admin gọi qua file supabase/checks/kich_hoat_ton_kho_nhanh.sql) ----------
-- So cách nhanh với cách cũ: cả bảng Tồn kho (mọi cột) và Nhập xuất tồn tháng trước + tháng này của mọi kho.
-- Khớp hết mới bật; lệch dù 1 số thì để tắt và trả về chỗ lệch.
create or replace function public.stock_fast_check() returns text
language plpgsql security definer set search_path = public set statement_timeout = '5min' as $$
declare uid uuid; w record; bad bigint; tot bigint := 0; r text := ''; pa date; pb date;
        a date := (date_trunc('month', current_date) - interval '1 month')::date; b date := date_trunc('month', current_date)::date;
begin
  if auth.uid() is not null and not public.has_role('admin') then raise exception 'Chỉ admin.'; end if;
  if exists (select 1 from public.stock_ship_dirty) then
    return format('Chưa kiểm tra được: còn %s ngày chưa tổng hợp lại. Chạy  select * from public.order_daily_refresh(20000);  vài lần tới khi remaining = 0 rồi chạy lại file này.',
                  (select count(*) from public.stock_ship_dirty));
  end if;
  select p.id into uid from public.profiles p where p.role = 'admin' limit 1;
  perform set_config('request.jwt.claim.sub', uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true);
  perform set_config('t.uid', uid::text, true);
  -- Bảng Tồn kho: so mọi cột.
  with o as materialized (select * from public.stock_report_old()),
       n as materialized (select * from public.stock_report_new())
  select (select count(*) from (select * from o except all select * from n) x) + (select count(*) from (select * from n except all select * from o) y)
    into bad;
  if bad > 0 then
    update public.stock_fast set ok = false, checked_at = now(), note = format('Tồn kho lệch %s dòng', bad) where id = 1;
    return format('CHƯA BẬT: bảng Tồn kho cách nhanh lệch %s dòng so với cách cũ. Web vẫn dùng cách cũ (đúng). Gửi thông báo này cho người hỗ trợ.', bad);
  end if;
  -- Nhập xuất tồn: so từng mã, từng cột số (bỏ dòng toàn 0 và chữ mã / tên - xem 20261223200000_nhap_xuat_ton_nhanh.sql).
  for w in select id from public.warehouses where active loop
    for pa, pb in select x.a, x.b from (values (a, b), (b, null::date)) x(a, b) loop
      with o as materialized (select e - 'code' - 'name' as e from jsonb_array_elements(public.stock_flow_old(w.id, pa, pb)) e
                              where exists (select 1 from jsonb_each(e) k where k.key not in ('product_key', 'code', 'name') and (k.value)::numeric <> 0)),
           n as materialized (select e - 'code' - 'name' as e from jsonb_array_elements(public.stock_flow_new(w.id, pa, pb)) e
                              where exists (select 1 from jsonb_each(e) k where k.key not in ('product_key', 'code', 'name') and (k.value)::numeric <> 0))
      select (select count(*) from (select e from o except all select e from n) x) + (select count(*) from (select e from n except all select e from o) y),
             (select count(*) from n)
        into bad, tot;
      if bad > 0 then
        r := r || format('kho %s từ %s: lệch %s dòng; ', w.id, to_char(pa, 'dd/mm/yyyy'), bad);
      end if;
    end loop;
  end loop;
  if r <> '' then
    update public.stock_fast set ok = false, checked_at = now(), note = r where id = 1;
    return 'CHƯA BẬT: Nhập xuất tồn cách nhanh lệch so với cách cũ - ' || r || 'Web vẫn dùng cách cũ (đúng). Gửi thông báo này cho người hỗ trợ.';
  end if;
  update public.stock_fast set ok = true, checked_at = now(), note = 'Khớp' where id = 1;
  return 'ĐÃ BẬT: Tồn kho và Nhập xuất tồn cách nhanh khớp hoàn toàn với cách cũ.';
end $$;
revoke all on function public.stock_fast_check() from public, anon, authenticated;

commit;
