-- Tăng tốc Tồn kho: tổng hợp sẵn theo ngày phần hàng đã gửi / hoàn của đơn (stock_ship_daily) + chỉ mục cho đơn chờ gửi.
--
-- Vì sao chậm: mỗi lần mở Tồn kho (và các trang có cảnh báo tồn), máy chủ đọc lại TỪNG ĐƠN đã gửi kể từ ngày kiểm kho
-- cùng mọi đơn 60 ngày gần đây (để tìm đơn chờ gửi). Bảng đơn rất nặng nên tốn nhiều lượt đọc ổ đĩa.
--
-- Cách làm - giữ đúng số, không bao giờ hiện số cũ:
--   * stock_ship_daily: mỗi dòng = tổng số lượng / số lượng hoàn theo ngày tạo đơn × cửa hàng × kho POS × trạng thái ×
--     ngày gửi × ngày hoàn × mã hàng. Chỉ lưu dữ liệu của đơn; cấu hình kho (tên kho POS, ngày kiểm kho, combo) vẫn áp lúc xem,
--     nên sửa cấu hình kho / combo không cần tổng hợp lại.
--   * Dùng chung cơ chế đánh dấu với số đơn (order_daily_dirty): đơn thêm / sửa / xoá / đổi trạng thái / đổi kho / đổi ngày gửi,
--     ngày hoàn → ngày đó tính thẳng từ đơn ngay lập tức, rồi được tổng hợp lại sau mỗi lần đồng bộ POS.
--   * Đổi múi giờ của thị trường → đánh dấu mọi ngày của thị trường đó để tổng hợp lại.
--   * File này nhẹ (vài giây): chỉ đánh dấu mọi ngày là "chưa tổng hợp" (stock_ship_dirty); máy chủ tổng hợp dần sau mỗi lần
--     đồng bộ POS. CHỪNG NÀO còn ngày chưa tổng hợp, Tồn kho vẫn tính theo cách cũ (đọc thẳng từ đơn) - số luôn đúng.
--   * Đơn chờ gửi: chỉ mục riêng ở file 20261223191000_chi_muc_cho_gui.sql (chạy riêng, không khoá ghi đơn).
--   * Thêm lại thiết lập tắt JIT cho bảng sản phẩm.
-- Kiểm tra sau khi tổng hợp xong: chạy supabase/checks/kiem_tra_tong_hop.sql (chỉ đọc, so cách mới với cách cũ).
-- Chạy sau 20261223180000_bo_ghi_don_trung.sql. Chạy lại nhiều lần không lỗi.

begin;
set local statement_timeout = '2min';

-- ---------- 0. Bảng sản phẩm: thêm lại thiết lập của bản cũ ----------
alter function public.dash_products(timestamptz, timestamptz, text, text, text) set jit = off;
alter function public.dash_products(timestamptz, timestamptz, text, text, text) set enable_sort = off;

-- ---------- 1. Bảng tổng hợp ----------
create table if not exists public.stock_ship_daily (
  day date not null,        -- ngày tạo đơn (local_day) - khoá đánh dấu chung với order_daily
  shop_id text not null,
  wh text,                  -- lower(btrim(kho trên POS))
  status int not null,
  shd date not null,        -- ngày gửi theo giờ UTC (để lọc "gửi từ ngày ..." đúng như cũ)
  sd date,                  -- ngày gửi theo giờ thị trường
  rd date,                  -- ngày hoàn theo giờ thị trường
  code text not null,
  name text,
  q numeric not null,       -- số lượng
  rq numeric not null       -- số lượng hoàn (Đã hoàn: số trả về, không có thì cả dòng; Hoàn một phần: số trả về)
);
create index if not exists stock_ship_daily_shd on public.stock_ship_daily (shd);
create index if not exists stock_ship_daily_shop_day on public.stock_ship_daily (shop_id, day);
alter table public.stock_ship_daily enable row level security;
revoke all on public.stock_ship_daily from public, anon, authenticated;
drop policy if exists stock_ship_daily_no_ktv on public.stock_ship_daily;
create policy stock_ship_daily_no_ktv on public.stock_ship_daily as restrictive for all to authenticated
  using (not (select public.has_role('ke_toan_vien'))) with check (not (select public.has_role('ke_toan_vien')));

-- (ngày, cửa hàng) chưa tổng hợp lần đầu vào stock_ship_daily.
create table if not exists public.stock_ship_dirty (
  day date not null,
  shop_id text not null,
  primary key (day, shop_id)
);
alter table public.stock_ship_dirty enable row level security;
revoke all on public.stock_ship_dirty from public, anon, authenticated;
drop policy if exists stock_ship_dirty_no_ktv on public.stock_ship_dirty;
create policy stock_ship_dirty_no_ktv on public.stock_ship_dirty as restrictive for all to authenticated
  using (not (select public.has_role('ke_toan_vien'))) with check (not (select public.has_role('ke_toan_vien')));

-- ---------- 2. Cách tổng hợp (một cửa hàng, ngày tạo đơn [p_d1, p_d2)) - công thức giống hệt Tồn kho cũ ----------
create or replace function public.stock_ship_agg(p_d1 date, p_d2 date, p_shop text)
returns setof public.stock_ship_daily
language sql stable as $$  -- không đặt search_path để Postgres gộp được vào câu hỏi của báo cáo (tên bảng đã ghi đủ public.)
  select o.local_day, o.shop_id, lower(btrim(o.warehouse)), o.status,
         (o.shipped_at at time zone 'UTC')::date,
         (o.shipped_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date,
         (o.returned_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date,
         i->>'code', max(i->>'name'),
         sum(coalesce((i->>'quantity')::numeric, 1)),
         sum(case when o.status = 5 then coalesce(nullif((i->>'ret')::numeric, 0), coalesce((i->>'quantity')::numeric, 1))
                  when o.status = 15 then coalesce((i->>'ret')::numeric, 0) else 0 end)
  from public.orders o
  left join public.markets mk on mk.id = o.market_id
  cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
  where o.local_day >= p_d1 and o.local_day < p_d2 and o.shop_id = p_shop
    and o.shipped_at is not null and o.status in (2,3,4,5,15,16) and coalesce(btrim(i->>'code'), '') <> ''
  group by 1, 2, 3, 4, 5, 6, 7, 8
$$;
revoke all on function public.stock_ship_agg(date, date, text) from public, anon, authenticated;

-- Hàng gửi từ ngày p_since (giờ UTC, như cũ): phần đã tổng hợp đọc bảng, (ngày, cửa hàng) vừa đổi tính thẳng từ đơn.
create or replace function public.stock_ship_facts(p_since date)
returns setof public.stock_ship_daily
language sql stable as $$
  select r.* from public.stock_ship_daily r
  where r.shd >= p_since
    and not exists (select 1 from public.order_daily_dirty d where d.day = r.day and d.shop_id = r.shop_id)
  union all
  select a.* from public.order_daily_dirty d
  cross join lateral public.stock_ship_agg(d.day, d.day + 1, d.shop_id) a
  where a.shd >= p_since
$$;
revoke all on function public.stock_ship_facts(date) from public, anon, authenticated;

-- ---------- 3. Đánh dấu thêm: đổi kho / ngày gửi / ngày hoàn (giữ nguyên mọi điều kiện cũ) ----------
create or replace function public.order_daily_mark() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into public.order_daily_dirty (day, shop_id)
    select distinct n.local_day, n.shop_id from new_rows n where n.local_day is not null
    order by 1, 2   -- luôn khoá theo cùng một thứ tự: hai lần ghi song song không chặn chéo nhau
    on conflict (day, shop_id) do update set seq = nextval('public.order_daily_seq');
  elsif tg_op = 'DELETE' then
    insert into public.order_daily_dirty (day, shop_id)
    select distinct o.local_day, o.shop_id from old_rows o where o.local_day is not null
    order by 1, 2
    on conflict (day, shop_id) do update set seq = nextval('public.order_daily_seq');
  else
    insert into public.order_daily_dirty (day, shop_id)
    select distinct x.day, x.shop_id from (
      select n.local_day as day, n.shop_id, o.local_day as oday, o.shop_id as oshop
      from new_rows n join old_rows o on o.shop_id = n.shop_id and o.pos_order_id = n.pos_order_id
      where (n.local_day, n.shop_id, n.project_id, n.team_id, n.staff_id, n.marketer_name, n.seller_name, n.channel_id,
             n.market_id, n.status, n.main_pk, n.main_name, n.cod, n.total_price, n.platform_fee, n.cogs_vnd, n.cogs_missing,
             n.inserted_at, n.page_name, n.warehouse, n.shipped_at, n.returned_at)
            is distinct from
            (o.local_day, o.shop_id, o.project_id, o.team_id, o.staff_id, o.marketer_name, o.seller_name, o.channel_id,
             o.market_id, o.status, o.main_pk, o.main_name, o.cod, o.total_price, o.platform_fee, o.cogs_vnd, o.cogs_missing,
             o.inserted_at, o.page_name, o.warehouse, o.shipped_at, o.returned_at)
         or n.items is distinct from o.items
    ) c cross join lateral (values (c.day, c.shop_id), (c.oday, c.oshop)) x(day, shop_id)
    where x.day is not null
    order by 1, 2
    on conflict (day, shop_id) do update set seq = nextval('public.order_daily_seq');
  end if;
  return null;
end $$;
revoke all on function public.order_daily_mark() from public, anon, authenticated;

-- Đổi múi giờ của thị trường: ngày gửi / hoàn theo giờ thị trường đổi → tổng hợp lại mọi ngày của thị trường đó.
create or replace function public.markets_tz_mark() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.order_daily_dirty (day, shop_id)
  select distinct o.local_day, o.shop_id from public.orders o
  join new_rows n on n.id = o.market_id join old_rows p on p.id = n.id
  where n.timezone is distinct from p.timezone and o.local_day is not null
  order by 1, 2
  on conflict (day, shop_id) do update set seq = nextval('public.order_daily_seq');
  return null;
end $$;
revoke all on function public.markets_tz_mark() from public, anon, authenticated;
drop trigger if exists markets_tz_mark on public.markets;
create trigger markets_tz_mark after update on public.markets referencing old table as old_rows new table as new_rows
  for each statement execute function public.markets_tz_mark();

-- ---------- 4. Tổng hợp lại: số đơn + sản phẩm + page + tồn kho ----------
-- Lượt 1: các (ngày, cửa hàng) vừa đổi - làm cả bốn bảng. Lượt 2, 3: còn thời gian thì tổng hợp lần đầu các ngày cũ (mới nhất trước).
-- Khoá dòng đánh dấu khi đang làm: đơn đổi trong lúc đó sẽ đánh dấu lại sau, không bị sót.
create or replace function public.order_daily_refresh(p_ms int default 3000, p_since date default null)
returns table (done int, remaining bigint)
language plpgsql security definer set search_path = public as $$
declare r record; k int := 0; t0 timestamptz := clock_timestamp(); lim interval := make_interval(secs => greatest(p_ms, 200) / 1000.0);
begin
  if auth.uid() is not null and not public.has_role('admin', 'quan_ly', 'ke_toan') then
    raise exception 'Không có quyền' using errcode = '42501';
  end if;
  for r in
    select d.day, d.shop_id, d.seq from public.order_daily_dirty d
    where p_since is null or d.day >= p_since
    order by d.day desc
    for update skip locked
  loop
    delete from public.order_daily where day = r.day and shop_id = r.shop_id;
    insert into public.order_daily select * from public.order_daily_agg(r.day, r.day + 1, r.shop_id);
    delete from public.product_daily where day = r.day and shop_id = r.shop_id;
    insert into public.product_daily select * from public.product_daily_agg(r.day, r.day + 1, r.shop_id);
    delete from public.page_daily where day = r.day and shop_id = r.shop_id;
    insert into public.page_daily select * from public.page_daily_agg(r.day, r.day + 1, r.shop_id);
    delete from public.stock_ship_daily where day = r.day and shop_id = r.shop_id;
    insert into public.stock_ship_daily select * from public.stock_ship_agg(r.day, r.day + 1, r.shop_id);
    delete from public.product_daily_dirty where day = r.day and shop_id = r.shop_id;
    delete from public.stock_ship_dirty where day = r.day and shop_id = r.shop_id;
    delete from public.order_daily_dirty where day = r.day and shop_id = r.shop_id and seq = r.seq;
    k := k + 1;
    exit when clock_timestamp() - t0 > lim;
  end loop;
  if clock_timestamp() - t0 <= lim then
    for r in
      select d.day, d.shop_id from public.product_daily_dirty d
      where p_since is null or d.day >= p_since
      order by d.day desc
      for update skip locked
    loop
      delete from public.product_daily where day = r.day and shop_id = r.shop_id;
      insert into public.product_daily select * from public.product_daily_agg(r.day, r.day + 1, r.shop_id);
      delete from public.page_daily where day = r.day and shop_id = r.shop_id;
      insert into public.page_daily select * from public.page_daily_agg(r.day, r.day + 1, r.shop_id);
      delete from public.product_daily_dirty where day = r.day and shop_id = r.shop_id;
      k := k + 1;
      exit when clock_timestamp() - t0 > lim;
    end loop;
  end if;
  if clock_timestamp() - t0 <= lim then
    for r in
      select d.day, d.shop_id from public.stock_ship_dirty d
      where p_since is null or d.day >= p_since
      order by d.day desc
      for update skip locked
    loop
      delete from public.stock_ship_daily where day = r.day and shop_id = r.shop_id;
      insert into public.stock_ship_daily select * from public.stock_ship_agg(r.day, r.day + 1, r.shop_id);
      delete from public.stock_ship_dirty where day = r.day and shop_id = r.shop_id;
      k := k + 1;
      exit when clock_timestamp() - t0 > lim;
    end loop;
  end if;
  return query select k, (select count(*) from public.order_daily_dirty) + (select count(*) from public.product_daily_dirty)
                         + (select count(*) from public.stock_ship_dirty);
end $$;
revoke all on function public.order_daily_refresh(int, date) from public, anon;
grant execute on function public.order_daily_refresh(int, date) to authenticated, service_role;

-- ---------- 5. Đánh dấu mọi ngày có đơn đã gửi là "chưa tổng hợp" (nhẹ) ----------
-- Chạy lại file: ngày đã tổng hợp giữ nguyên, chỉ thêm ngày còn thiếu.
insert into public.stock_ship_dirty (day, shop_id)
select p.day, p.shop_id from (select distinct local_day as day, shop_id from public.orders where local_day is not null) p
where not exists (select 1 from public.stock_ship_daily x where x.day = p.day and x.shop_id = p.shop_id)
on conflict (day, shop_id) do nothing;

-- ---------- 6. Bảng tồn kho ----------
-- Cách cũ (đọc thẳng từ đơn) - giữ nguyên, dùng khi còn ngày chưa tổng hợp.
create or replace function public.stock_report_old()
returns table (wh_id text, product_key text, code text, name text, as_of date, base numeric, nhap numeric, chuyen numeric,
               dieu_chinh numeric, ban numeric, hoan numeric, on_hand numeric, sold_30d numeric, last_sale date, unit_cost numeric,
               cho_gui numeric)
language sql stable security definer set search_path = public set jit = off set work_mem = '32MB' as $$
  with w as (
    select w.id, w.ret_from, (select max(c.as_of) from public.stock_counts c where c.wh_id = w.id) as as_of,
           array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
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
  -- Dòng hàng của các đơn đã rời kho từ mốc cần xem.
  oi as materialized (
    select w.id as wid, w.as_of, greatest(w.as_of, coalesce(w.ret_from, w.as_of)) as rfrom, o.status, i,
           (o.shipped_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date as sd,
           (o.returned_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date as rd
    from public.orders o
    join w on lower(btrim(o.warehouse)) = any(w.names)
    left join public.markets mk on mk.id = o.market_id
    cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
    where o.shipped_at >= (select d from since) and o.status in (2,3,4,5,15,16) and coalesce(btrim(i->>'code'), '') <> ''
  ),
  pp as (select k.c, p.code, p.qty from (select distinct oi.i->>'code' as c from oi) k cross join lateral public.stock_parts(k.c) p),
  li as (
    select oi.wid, oi.as_of, oi.rfrom, lower(btrim(p.code)) as pk, p.code as code,
           case when lower(btrim(p.code)) = lower(btrim(i->>'code')) then i->>'name' end as name,
           coalesce((i->>'quantity')::numeric, 1) * p.qty as q,
           p.qty * case when oi.status = 5 then coalesce(nullif((i->>'ret')::numeric, 0), coalesce((i->>'quantity')::numeric, 1))
                when oi.status = 15 then coalesce((i->>'ret')::numeric, 0) else 0 end as rq,
           oi.sd, oi.rd
    from oi join pp p on p.c = oi.i->>'code'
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
    join w on lower(btrim(o.warehouse)) = any(w.names)
    cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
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
revoke all on function public.stock_report_old() from public, anon, authenticated;

-- Cách mới: đọc bảng tổng hợp sẵn (ngày vừa đổi vẫn tính thẳng từ đơn).
create or replace function public.stock_report_new()
returns table (wh_id text, product_key text, code text, name text, as_of date, base numeric, nhap numeric, chuyen numeric,
               dieu_chinh numeric, ban numeric, hoan numeric, on_hand numeric, sold_30d numeric, last_sale date, unit_cost numeric,
               cho_gui numeric)
language sql stable security definer set search_path = public set jit = off set work_mem = '32MB' as $$
  with w as (
    select w.id, w.ret_from, (select max(c.as_of) from public.stock_counts c where c.wh_id = w.id) as as_of,
           array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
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
  oi as materialized (
    select w.id as wid, w.as_of, greatest(w.as_of, coalesce(w.ret_from, w.as_of)) as rfrom, f.status, f.code, f.name, f.q, f.rq,
           f.sd, f.rd
    from public.stock_ship_facts((select d from since)) f
    join w on f.wh = any(w.names)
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
    join w on lower(btrim(o.warehouse)) = any(w.names)
    cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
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

-- Còn ngày chưa tổng hợp lần đầu → cách cũ; tổng hợp xong hết → cách mới. Chỉ một trong hai được chạy.
create or replace function public.stock_report_core()
returns table (wh_id text, product_key text, code text, name text, as_of date, base numeric, nhap numeric, chuyen numeric,
               dieu_chinh numeric, ban numeric, hoan numeric, on_hand numeric, sold_30d numeric, last_sale date, unit_cost numeric,
               cho_gui numeric)
language sql stable security definer set search_path = public set jit = off as $$
  select * from public.stock_report_new() where not exists (select 1 from public.stock_ship_dirty)
  union all
  select * from public.stock_report_old() where exists (select 1 from public.stock_ship_dirty)
$$;
revoke all on function public.stock_report_core() from public, anon, authenticated;

-- Quyền xem giữ nguyên như cũ.
create or replace function public.stock_report()
returns table (wh_id text, product_key text, code text, name text, as_of date, base numeric, nhap numeric, chuyen numeric,
               dieu_chinh numeric, ban numeric, hoan numeric, on_hand numeric, sold_30d numeric, last_sale date, unit_cost numeric,
               cho_gui numeric)
language sql stable security definer set search_path = public set jit = off as $$
  select * from public.stock_report_core()
  where (select public.has_role('admin','lanh_dao','quan_ly','ke_toan','kho','truong_team','marketing','truong_rd'))
$$;
revoke all on function public.stock_report() from public, anon;
grant execute on function public.stock_report() to authenticated;

commit;
