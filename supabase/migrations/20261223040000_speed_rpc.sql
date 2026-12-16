-- Tăng tốc các báo cáo (Tổng quan, KPI, Theo dõi theo ngày, Sản phẩm, KQKD, Tồn kho). Số liệu KHÔNG đổi: chỉ đổi cách tính.
--
-- Đo trên bản thử ~300.000 đơn / 600.000 dòng hàng (6,5 tháng), thấy 4 chỗ chậm:
--   1. Chia chi phí ads theo page ("shop:…", hàm ad_spend_alloc dùng cho KPI, Theo dõi theo ngày, Sản phẩm):
--      Postgres đoán sai số dòng nên nối 3 bảng theo kiểu so từng cặp (≈ 4 triệu lần so cho 3 tháng), chiếm
--      60% thời gian của team_daily / staff_daily / kpi_report. Nay tính sẵn tổng doanh số mỗi (ngày, page) ngay
--      trong bảng doanh số theo sản phẩm (hàm cửa sổ), chỉ còn nối 2 bảng. Công thức chia không đổi.
--   2. Bảng "Sản phẩm" (product_stats) và chi phí vận chuyển thật (ship_real_report) chưa có bản *_json: trang web
--      phải đọc từng trang 1.000 dòng, MỖI trang máy chủ tính lại cả báo cáo (sản phẩm mới theo ngày: 20–35 lần).
--      Thêm product_stats_json, ship_real_report_json (web đã tự gọi bản *_json trước, không cần sửa web).
--      Thêm sẵn team_daily_json, staff_daily_json để web chuyển sang một lần gọi khi cập nhật.
--   3. Tồn kho (stock_report): tách mã combo (stock_parts) cho TỪNG dòng hàng của mọi đơn từ ngày kiểm kho
--      (≈ 160.000 lần). Nay tách một lần cho mỗi MÃ khác nhau (vài trăm lần) rồi nối lại. Kết quả như cũ.
--   4. Trình biên dịch JIT của Postgres tự bật khi ước lượng chi phí lớn (thường do ước lượng sai), tốn 0,2–1,5 giây
--      mỗi lần gọi mà không giúp gì cho các báo cáo này (tồn kho: 1,5 s / 3,2 s; stock_flow: 0,8 s / 1 s).
--      Tắt JIT riêng trong các hàm báo cáo (không ảnh hưởng chỗ khác). Dữ liệu càng nhiều thì càng hay bị bật.
--
-- Không đổi tên / tham số / cột trả về / quyền của hàm nào. Chạy lại nhiều lần không lỗi.
-- Chạy sau 20261223030000_kpi_approval.sql.

begin;

-- ---------- 1. Chia chi phí ads theo page ----------
-- Giống hệt bản cũ (20261118000000_ad_shop.sql): ads gắn "shop:<page>" chia cho các sản phẩm theo doanh số của page
-- trong ngày (đơn chưa huỷ / chưa xoá); page không có doanh số trong ngày thì giữ nguyên dòng "shop:…".
-- Khác: tổng doanh số của (ngày, page) tính bằng hàm cửa sổ trong "o" thay cho bảng tổng riêng "ot".
create or replace function public.ad_spend_alloc(p_d1 date, p_d2 date)
returns table (day date, staff_id text, product_key text, product_name text, channel_id text, usd numeric)
language sql stable as $$  -- không đặt search_path để Postgres gộp được vào câu hỏi của báo cáo (tên bảng đã ghi đủ public.)
  with a as (
    select x.day, x.staff_id, x.product_key, x.product_name, x.channel_id, x.usd
    from public.ad_spend x where x.day >= p_d1 and x.day < p_d2
  ),
  sh as (select a.*, substr(a.product_key, 6) as shop from a where a.product_key like 'shop:%'),
  o as (
    select o.local_day as d, lower(btrim(o.page_name)) as shop,
           lower(coalesce(o.main_name, '(không rõ sản phẩm)')) as pk, max(coalesce(o.main_name, '(không rõ sản phẩm)')) as pname,
           sum(coalesce(o.cod, o.total_price, 0) + coalesce(o.platform_fee, 0)) as rev,
           sum(sum(coalesce(o.cod, o.total_price, 0) + coalesce(o.platform_fee, 0)))
             over (partition by o.local_day, lower(btrim(o.page_name))) as t   -- tổng của (ngày, page)
    from public.orders o
    where o.local_day >= p_d1 and o.local_day < p_d2 and coalesce(o.status, 0) not in (6, 7)
      and lower(btrim(o.page_name)) in (select distinct sh.shop from sh)
    group by 1, 2, 3
  )
  select a.day, a.staff_id, a.product_key, a.product_name, a.channel_id, a.usd from a where a.product_key not like 'shop:%'
  union all
  select sh.day, sh.staff_id, o.pk, o.pname, sh.channel_id, sh.usd * o.rev / o.t
  from sh join o on o.d = sh.day and o.shop = sh.shop
  where o.t > 0 and o.rev <> 0
  union all
  select sh.day, sh.staff_id, sh.product_key, sh.product_name, sh.channel_id, sh.usd
  from sh where not exists (select 1 from o where o.d = sh.day and o.shop = sh.shop and o.t > 0)
$$;
revoke all on function public.ad_spend_alloc(date, date) from public, anon, authenticated;

-- ---------- 2. Trả cả bảng trong một lần gọi ----------
-- Gọi đúng hàm cũ một lần rồi gói lại (như 20261112000000_speed_json.sql); quyền xem giữ nguyên như hàm cũ.
create or replace function public.product_stats_json(p_from timestamptz, p_to timestamptz, p_group text default 'all',
  p_project text default null, p_market text default null, p_channel text default null, p_pk text default null)
returns jsonb language sql stable security invoker set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.product_stats(p_from, p_to, p_group, p_project, p_market, p_channel, p_pk) t
$$;
create or replace function public.ship_real_report_json(p_from timestamptz, p_to timestamptz, p_project text default null,
  p_market text default null, p_channel text default null)
returns jsonb language sql stable security invoker set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.ship_real_report(p_from, p_to, p_project, p_market, p_channel) t
$$;
create or replace function public.team_daily_json(p_from timestamptz, p_to timestamptz, p_project text default null,
  p_team text default null, p_market text default null, p_channel text default null)
returns jsonb language sql stable security invoker set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.team_daily(p_from, p_to, p_project, p_team, p_market, p_channel) t
$$;
create or replace function public.staff_daily_json(p_from timestamptz, p_to timestamptz, p_staff text,
  p_market text default null, p_channel text default null)
returns jsonb language sql stable security invoker set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.staff_daily(p_from, p_to, p_staff, p_market, p_channel) t
$$;
revoke all on function public.product_stats_json(timestamptz, timestamptz, text, text, text, text, text) from public, anon;
revoke all on function public.ship_real_report_json(timestamptz, timestamptz, text, text, text) from public, anon;
revoke all on function public.team_daily_json(timestamptz, timestamptz, text, text, text, text) from public, anon;
revoke all on function public.staff_daily_json(timestamptz, timestamptz, text, text, text) from public, anon;
grant execute on function public.product_stats_json(timestamptz, timestamptz, text, text, text, text, text) to authenticated;
grant execute on function public.ship_real_report_json(timestamptz, timestamptz, text, text, text) to authenticated;
grant execute on function public.team_daily_json(timestamptz, timestamptz, text, text, text, text) to authenticated;
grant execute on function public.staff_daily_json(timestamptz, timestamptz, text, text, text) to authenticated;

-- ---------- 3. Tồn kho: tách mã combo một lần cho mỗi mã ----------
-- Giống hệt bản cũ (20261209030000_return_cutoff.sql), chỉ khác: dòng hàng của đơn (oi, pi) lấy ra trước,
-- stock_parts chạy trên các mã khác nhau (pp, ppe) rồi nối lại theo mã. Tắt JIT (xem đầu file).
create or replace function public.stock_report()
returns table (wh_id text, product_key text, code text, name text, as_of date, base numeric, nhap numeric, chuyen numeric,
               dieu_chinh numeric, ban numeric, hoan numeric, on_hand numeric, sold_30d numeric, last_sale date, unit_cost numeric,
               cho_gui numeric)
language sql stable security definer set search_path = public set jit = off as $$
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
  where (select public.has_role('admin','lanh_dao','quan_ly','ke_toan','kho','truong_team','marketing','truong_rd'))
$$;
revoke all on function public.stock_report() from public, anon;
grant execute on function public.stock_report() to authenticated;

-- ---------- 4. Tắt JIT trong các hàm báo cáo ----------
-- Chỉ thêm một thiết lập cho hàm (giống search_path), không đổi nội dung. Hàm nào chưa có trên database thì bỏ qua.
-- Lưu ý cho lần sửa sau: "create or replace" một hàm dưới đây thì ghi lại "set jit = off" (không thì mất thiết lập này).
do $$
declare f text;
begin
  foreach f in array array[
    'public.dash_orders(timestamptz, timestamptz, text, text, text)',
    'public.dash_products(timestamptz, timestamptz, text, text, text)',
    'public.kpi_report(timestamptz, timestamptz, text, text, text, text)',
    'public.team_daily(timestamptz, timestamptz, text, text, text, text)',
    'public.staff_daily(timestamptz, timestamptz, text, text, text)',
    'public.product_stats(timestamptz, timestamptz, text, text, text, text, text)',
    'public.ship_real_report(timestamptz, timestamptz, text, text, text)',
    'public.kpi_products(integer)',
    'public.product_first_seen(integer)',
    'public.ad_shops(integer)',
    'public.stock_report()',
    'public.stock_known_products()',
    'public.stock_since(text, date)',
    'public.stock_flow(text, date, date)',
    'public.stock_ledger(text, date, date)',
    'public.stock_ledger_orders(text, text, date, text)',
    'public.cash_summary(date, date)'
  ] loop
    if to_regprocedure(f) is not null then
      execute format('alter function %s set jit = off', f);
    end if;
  end loop;
end $$;

commit;
