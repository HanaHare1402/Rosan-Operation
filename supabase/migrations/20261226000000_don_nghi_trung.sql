-- Kiểm tra đơn (chủ dự án chốt 25/12/2026): "Đơn nghi trùng" và "Khách hay hoàn". Chỉ cảnh báo: không sửa đơn, không đổi báo cáo.
--   * Đơn nghi trùng ('dup'): có đơn khác tạo trước, cùng thị trường, trùng số điện thoại, trùng TOÀN BỘ danh sách sản phẩm
--     (theo tên, bỏ hàng tặng, không xét số lượng), tạo cùng ngày hoặc trước 1-2 ngày (giờ thị trường), và cả hai đơn đều
--     chưa Đã nhận / Hoàn / Huỷ / Xoá. Đánh dấu đơn tạo SAU, chỉ khi đơn đó CHƯA GỬI (còn chặn được) và tạo trong 30 ngày.
--     Số điện thoại có từ 10 đơn trùng trở lên là số dùng chung / số điền tạm, không phải một khách: bỏ qua, chỉ báo số lượng
--     (đếm thử 25/12/2026: 1.511 / 2.122 đơn nghi trùng thuộc nhóm này).
--   * Khách hay hoàn ('risk'): đơn còn mở của số điện thoại đã có từ 3 đơn kết thúc trở lên mà KHÔNG nhận đơn nào
--     (đang hoàn, đã hoàn, hoàn 1 phần tính là hoàn; huỷ / xoá không tính). Xét toàn bộ lịch sử trên web.
--   * order_flags_refresh(): tính sẵn, chạy 30 phút / lần và chỉ khi có đơn mới đồng bộ. Lúc xem kiểm tra lại trạng thái hiện tại.
--   * Quyền xem theo đúng phạm vi xem đơn (my_scope); kế toán viên không xem được như trang Đơn hàng.
-- Số điện thoại bị sàn che (****12) hoặc quá ngắn thì bỏ qua. Lúc chạy tạo chỉ mục số điện thoại: khoá ghi đơn vài giây.
-- Chạy lại nhiều lần không lỗi.

begin;
set local statement_timeout = '3min';

-- Số điện thoại về một dạng: chỉ giữ chữ số, bỏ 0 đầu và mã nước 63 / 66 / 84. (Đổi hàm này thì phải REINDEX orders_phone_key.)
create or replace function public.order_phone_key(p text) returns text
language sql immutable parallel safe as $$
  select case when length(k) between 8 and 11 and k !~ '^(\d)\1+$' then k end
  from (select ltrim(case when d ~ '^63\d{10,11}$' or d ~ '^(66|84)0?\d{9}$' then substr(d, 3) else d end, '0') as k
        from (select ltrim(regexp_replace(coalesce(p, ''), '\D', '', 'g'), '0') as d) x) y
$$;

-- Danh sách sản phẩm của đơn để so trùng: tên (không có tên thì mã), bỏ hàng tặng, bỏ lặp, sắp thứ tự. Chỉ có hàng tặng: null.
create or replace function public.order_items_key(p jsonb) returns text
language sql immutable parallel safe as $$
  select string_agg(distinct k, ' | ' order by k) from (
    select lower(btrim(regexp_replace(coalesce(nullif(btrim(i->>'name'), ''), i->>'code', ''), '\s+', ' ', 'g'))) as k
    from jsonb_array_elements(case when jsonb_typeof(p) = 'array' then p else '[]'::jsonb end) i
    where not coalesce((i->>'bonus')::boolean, false)) x
  where k <> ''
$$;

create index if not exists orders_phone_key on public.orders (public.order_phone_key(bill_phone_number));

create table if not exists public.order_flags (
  kind text not null check (kind in ('dup', 'risk')),
  shop_id text not null,
  pos_order_id text not null,
  ref_shop text not null default '',    -- đơn trước bị trùng ('dup')
  ref_order text not null default '',
  n_ret int,                            -- số đơn khách đã hoàn ('risk')
  primary key (kind, shop_id, pos_order_id, ref_shop, ref_order)
);
create table if not exists public.order_flags_done (   -- "Đã kiểm tra": không hiện trong danh sách cần kiểm tra nữa
  kind text not null, shop_id text not null, pos_order_id text not null,
  by_id uuid default auth.uid(), by_name text, at timestamptz not null default now(),
  primary key (kind, shop_id, pos_order_id)
);
create table if not exists public.order_flags_meta (id int primary key default 1 check (id = 1), built_at timestamptz, n_shared int);
alter table public.order_flags_meta add column if not exists n_shared int;   -- số đơn bỏ qua vì dùng chung số điện thoại
insert into public.order_flags_meta (id) values (1) on conflict do nothing;
alter table public.order_flags enable row level security;
alter table public.order_flags_done enable row level security;
alter table public.order_flags_meta enable row level security;
revoke all on public.order_flags, public.order_flags_done, public.order_flags_meta from public, anon, authenticated;

-- Trạng thái còn mở: mọi trạng thái trước Đã nhận (3, 16) / Hoàn (4, 5, 15) / Huỷ (6) / Xoá (7).
create or replace function public.order_is_open(p int) returns boolean
language sql immutable parallel safe as $$ select coalesce(p, 0) not in (3, 16, 4, 5, 15, 6, 7) $$;

create or replace function public.order_flags_refresh(p_force boolean default false) returns text
language plpgsql security definer set search_path = public set statement_timeout = '2min' set jit = off as $$
declare t0 timestamptz := clock_timestamp(); last timestamptz; n1 int; n2 int; ns int;
begin
  if not pg_try_advisory_xact_lock(hashtext('order_flags_refresh')) then return 'Đang có lượt khác chạy'; end if;
  select built_at into last from public.order_flags_meta where id = 1;
  if not p_force and last is not null and not exists (
       select 1 from public.sync_runs r where coalesce(r.finished_at, r.started_at) > last and (r.finished_at is null or r.orders > 0)) then
    return 'Không có đơn mới';
  end if;
  delete from public.order_flags where true;

  with o as materialized (
    select x.shop_id, x.pos_order_id, x.market_id, x.inserted_at,
           coalesce(x.local_day, (x.inserted_at at time zone 'Asia/Ho_Chi_Minh')::date) as d,
           public.order_phone_key(x.bill_phone_number) as pk, public.order_items_key(x.items) as ik, coalesce(x.status, 0) as st
    from public.orders x
    where x.status in (0, 1, 2, 8, 9, 10, 11, 12, 13, 14, 17, 18, 19, 20) or x.status is null
  ), p as materialized (
    select b.shop_id, b.pos_order_id, b.pk, b.market_id, b.st, b.d, a.shop_id as ref_shop, a.pos_order_id as ref_order
    from o b join o a on a.pk = b.pk and a.ik = b.ik and a.market_id is not distinct from b.market_id
     and b.d - a.d between 0 and 2
     and (a.inserted_at, a.shop_id, a.pos_order_id) < (b.inserted_at, b.shop_id, b.pos_order_id)
  ), sh as materialized (   -- số dùng chung
    select pk, market_id from p group by 1, 2 having count(distinct (shop_id, pos_order_id)) >= 10
  ), q as materialized (
    select p.*, exists (select 1 from sh where sh.pk = p.pk and sh.market_id is not distinct from p.market_id) as chung
    from p where p.st <> 2 and p.d >= current_date - 30
  ), i as (
    insert into public.order_flags (kind, shop_id, pos_order_id, ref_shop, ref_order)
    select 'dup', shop_id, pos_order_id, ref_shop, ref_order from q where not chung returning shop_id, pos_order_id
  )
  select (select count(distinct (shop_id, pos_order_id)) from i), (select count(distinct (shop_id, pos_order_id)) from q where chung) into n1, ns;

  with o as materialized (
    select x.shop_id, x.pos_order_id, x.market_id, public.order_phone_key(x.bill_phone_number) as pk
    from public.orders x
    where x.status in (0, 1, 2, 8, 9, 10, 11, 12, 13, 14, 17, 18, 19, 20) or x.status is null
  ), h as (
    select k.pk, k.market_id, count(*) as n
    from (select distinct pk, market_id from o where pk is not null) k
    join public.orders y on public.order_phone_key(y.bill_phone_number) = k.pk and y.market_id is not distinct from k.market_id
    where y.status in (3, 16, 4, 5, 15)
    group by 1, 2 having count(*) >= 3 and count(*) filter (where y.status in (3, 16)) = 0
  )
  insert into public.order_flags (kind, shop_id, pos_order_id, n_ret)
  select 'risk', o.shop_id, o.pos_order_id, h.n from o join h on h.pk = o.pk and h.market_id is not distinct from o.market_id;
  get diagnostics n2 = row_count;

  -- Dấu "đã kiểm tra" của đơn không còn trên web thì dọn.
  delete from public.order_flags_done d where not exists (select 1 from public.orders o where o.shop_id = d.shop_id and o.pos_order_id = d.pos_order_id);
  update public.order_flags_meta set built_at = t0, n_shared = ns where id = 1;
  return format('%s đơn nghi trùng cần kiểm tra, %s đơn bỏ qua vì dùng chung số điện thoại, %s đơn của khách hay hoàn', n1, ns, n2);
end $$;
revoke all on function public.order_flags_refresh(boolean) from public, anon, authenticated;

-- Các đơn được cảnh báo mà người gọi được xem, đã kiểm tra lại trạng thái hiện tại. Nội bộ, dùng cho các hàm dưới.
create or replace function public.order_flags_vis(p_project text, p_market text, p_channel text, p_ids text[])
returns table (kind text, shop_id text, pos_order_id text, ref_shop text, ref_order text, n_ref bigint, n_ret int, done boolean)
language sql stable security definer set search_path = public as $$
  with sc as materialized (select * from public.my_scope() limit 1)
  select f.kind, f.shop_id, f.pos_order_id,
         (array_agg(f.ref_shop order by a.inserted_at desc nulls last))[1], (array_agg(f.ref_order order by a.inserted_at desc nulls last))[1],
         count(a.pos_order_id), max(f.n_ret), bool_or(d.kind is not null)
  from sc cross join public.order_flags f
  join public.orders o on o.shop_id = f.shop_id and o.pos_order_id = f.pos_order_id
  left join public.orders a on f.kind = 'dup' and a.shop_id = f.ref_shop and a.pos_order_id = f.ref_order and public.order_is_open(a.status)
  left join public.order_flags_done d on d.kind = f.kind and d.shop_id = f.shop_id and d.pos_order_id = f.pos_order_id
  where public.order_is_open(o.status) and (f.kind = 'risk' or (a.pos_order_id is not null and coalesce(o.status, 0) <> 2))
    and case sc.scope when 'all' then true when 'project' then array[o.project_id] <@ sc.project_ids
                      when 'team' then o.team_id = sc.team_id when 'self' then o.staff_id = sc.staff_id else false end
    and (p_ids is null or f.pos_order_id = any(p_ids))
    and (nullif(p_project, '') is null or o.project_id = p_project)
    and (nullif(p_market, '') is null or o.market_id = any(string_to_array(p_market, ',')))
    and (nullif(p_channel, '') is null or o.channel_id = any(string_to_array(p_channel, ',')) or ('__none' = any(string_to_array(p_channel, ',')) and o.channel_id is null))
  group by 1, 2, 3
$$;
revoke all on function public.order_flags_vis(text, text, text, text[]) from public, anon, authenticated;

create or replace function public.order_flags_count(p_project text default null, p_market text default null, p_channel text default null) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('dup', count(*) filter (where kind = 'dup'), 'risk', count(*) filter (where kind = 'risk'),
                            'built_at', (select built_at from public.order_flags_meta where id = 1))
  from public.order_flags_vis(p_project, p_market, p_channel, null) where not done
$$;

-- Nhãn cho các đơn đang hiện ở trang Đơn hàng.
create or replace function public.order_flags_of(p_ids text[]) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'shop', shop_id, 'id', pos_order_id, 'ref', ref_order, 'n_ret', n_ret)), '[]'::jsonb)
  from public.order_flags_vis(null, null, null, p_ids[1:200]) where not done
$$;

create or replace function public.order_flags_list(p_kind text, p_done boolean default false, p_q text default null, p_project text default null,
  p_market text default null, p_channel text default null, p_limit int default 50, p_offset int default 0) returns jsonb
language sql stable security definer set search_path = public as $$
  with sc as materialized (select * from public.my_scope() limit 1),
  v as materialized (
    select v.*, o.inserted_at from public.order_flags_vis(p_project, p_market, p_channel, null) v
    join public.orders o on o.shop_id = v.shop_id and o.pos_order_id = v.pos_order_id
    where v.kind = p_kind and v.done = coalesce(p_done, false)
      and (coalesce(btrim(p_q), '') = '' or position(lower(btrim(p_q)) in lower(concat_ws(' ', o.pos_order_id, v.ref_order, o.bill_phone_number, o.bill_full_name, o.tracking))) > 0)
  ), pg as (
    select * from v order by inserted_at desc, shop_id, pos_order_id limit greatest(1, least(coalesce(p_limit, 50), 200)) offset greatest(0, coalesce(p_offset, 0))
  )
  select jsonb_build_object('total', (select count(*) from v), 'n_shared', (select n_shared from public.order_flags_meta where id = 1), 'built_at', (select built_at from public.order_flags_meta where id = 1), 'rows',
    coalesce((select jsonb_agg(jsonb_build_object(
      'shop_id', o.shop_id, 'id', o.pos_order_id, 'status', o.status, 'status_name', o.status_name, 'at', o.inserted_at, 'cod', o.cod, 'tracking', o.tracking,
      'name', o.bill_full_name, 'phone', o.bill_phone_number, 'items', o.items, 'staff_id', o.staff_id, 'team_id', o.team_id, 'marketer', o.marketer_name,
      'channel_id', o.channel_id, 'shop', s.name, 'n_ref', pg.n_ref, 'n_ret', pg.n_ret, 'done_by', d.by_name, 'done_at', d.at,
      'ref', case when a.pos_order_id is not null then jsonb_build_object('id', a.pos_order_id, 'status', a.status, 'status_name', a.status_name, 'at', a.inserted_at,
        'cod', a.cod, 'tracking', a.tracking, 'shop', sa.name, 'staff_id', a.staff_id, 'marketer', a.marketer_name) end) order by pg.inserted_at desc, pg.shop_id, pg.pos_order_id)
     from pg join public.orders o on o.shop_id = pg.shop_id and o.pos_order_id = pg.pos_order_id
     left join public.pos_shops s on s.id = o.shop_id
     left join public.orders a on pg.kind = 'dup' and a.shop_id = pg.ref_shop and a.pos_order_id = pg.ref_order
     left join public.pos_shops sa on sa.id = a.shop_id
     left join public.order_flags_done d on d.kind = pg.kind and d.shop_id = pg.shop_id and d.pos_order_id = pg.pos_order_id), '[]'::jsonb))
$$;

create or replace function public.order_flag_done(p_shop text, p_order text, p_kind text, p_on boolean default true, p_by text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if coalesce((select public.my_role())::text, '') in ('', 'lanh_dao', 'ke_toan_vien')
     or not exists (select 1 from public.order_flags_vis(null, null, null, array[p_order]) v where v.shop_id = p_shop and v.kind = p_kind) then
    raise exception 'Không đánh dấu được: đơn không còn trong danh sách, hoặc tài khoản không có quyền với đơn này.' using errcode = '42501';
  end if;
  if p_on then
    insert into public.order_flags_done (kind, shop_id, pos_order_id, by_name) values (p_kind, p_shop, p_order, left(p_by, 120))
    on conflict (kind, shop_id, pos_order_id) do nothing;
  else
    delete from public.order_flags_done where kind = p_kind and shop_id = p_shop and pos_order_id = p_order;
  end if;
end $$;

revoke all on function public.order_flags_count(text, text, text), public.order_flags_of(text[]), public.order_flags_list(text, boolean, text, text, text, text, int, int),
  public.order_flag_done(text, text, text, boolean, text) from public, anon;
grant execute on function public.order_flags_count(text, text, text), public.order_flags_of(text[]), public.order_flags_list(text, boolean, text, text, text, text, int, int),
  public.order_flag_done(text, text, text, boolean, text) to authenticated;

-- Lịch: phút 5 và 35 mỗi giờ (tránh lúc đồng bộ POS); không có đơn mới thì bỏ qua ngay.
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('order-flags', '5,35 * * * *', 'select public.order_flags_refresh()');
  else raise notice 'Chưa bật pg_cron: danh sách chỉ tính một lần lúc chạy file này.'; end if;
end $$;

commit;
notify pgrst, 'reload schema';

select public.order_flags_refresh(true) as ket_qua;
