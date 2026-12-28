-- Gán shop / marketer cho nhân sự bị quá giờ ("statement timeout"): trước đây bấm Lưu là phải đánh dấu lại mọi đơn của
-- shop đó và mọi đơn của người đó ngay trong một lần lưu.
--   * Bấm Lưu giờ chỉ ghi một dòng vào hàng chờ staff_jobs nên xong ngay.
--   * recompute_batch() (web gọi sau khi lưu; lịch đồng bộ POS cũng gọi) tính lại đơn trong hàng chờ theo từng đợt nhỏ.
--   * Thêm một shop thì chỉ tính lại đơn của shop đó, không tính lại các đơn khác của người đó.
-- Không đổi quy tắc chia đơn. Chạy lại nhiều lần không lỗi.

set statement_timeout = '110s';

create index if not exists orders_page_name on public.orders (page_name) where page_name is not null;
create index if not exists orders_page_id on public.orders (page_id) where page_id is not null;
create index if not exists orders_seller_name_l on public.orders (lower(seller_name)) where seller_name is not null;

create table if not exists public.staff_jobs (
  id bigint generated always as identity primary key,
  at timestamptz not null default clock_timestamp(),
  staff_id text,            -- khác null: tính lại cả các đơn đang thuộc người này
  names text[] not null default '{}',
  pages text[] not null default '{}'
);
alter table public.staff_jobs enable row level security;   -- không có policy: chỉ các hàm bên dưới đọc / ghi
revoke all on public.staff_jobs from anon, authenticated;

-- Đơn của một việc trong hàng chờ mà chưa được tính lại kể từ lúc lưu.
create or replace function public.staff_job_orders(p_job bigint, p_limit int) returns table (shop_id text, pos_order_id text)
language plpgsql stable security definer set search_path = public set plan_cache_mode = force_custom_plan set jit = off as $$
declare j public.staff_jobs;
begin
  select * into j from public.staff_jobs where id = p_job;
  if not found then return; end if;
  return query
  select o.shop_id::text, o.pos_order_id::text from public.orders o
  where o.derived_at < j.at and (
        lower(o.marketer_id) = any(j.names) or lower(o.marketer_name) = any(j.names) or lower(o.utm_code) = any(j.names)
     or lower(o.seller_name) = any(j.names) or o.page_id = any(j.pages) or o.page_name = any(j.pages) or o.staff_id = j.staff_id)
  limit p_limit;
end $$;
revoke all on function public.staff_job_orders(bigint, int) from public, anon, authenticated;

-- Tính lại một đợt đơn trong hàng chờ. Trả về số đơn đã tính.
create or replace function public.staff_jobs_step(p_limit int) returns bigint
language plpgsql security definer set search_path = public as $$
declare k bigint; n bigint := 0; m bigint; seen bigint;
begin
  for k in select id from public.staff_jobs order by id for update skip locked loop
    with c as materialized (select * from public.staff_job_orders(k, greatest(1, least(p_limit, 20000)))),
    l as materialized (select o.shop_id, o.pos_order_id from public.orders o join c on c.shop_id = o.shop_id::text and c.pos_order_id = o.pos_order_id::text for update of o skip locked),
    u as (update public.orders o set synced_at = o.synced_at from l where o.shop_id = l.shop_id and o.pos_order_id = l.pos_order_id returning 1)
    select (select count(*) from u), (select count(*) from c) into m, seen;
    n := n + m;
    if seen = 0 then delete from public.staff_jobs where id = k; continue; end if;
    exit;   -- mỗi lượt làm một đợt của một việc
  end loop;
  return n;
end $$;
revoke all on function public.staff_jobs_step(int) from public, anon, authenticated;

create or replace function public.staff_jobs_left() returns bigint
language sql stable security definer set search_path = public as $$
  select coalesce(sum((select count(*) from public.staff_job_orders(j.id, 200000))), 0)::bigint from public.staff_jobs j
$$;
revoke all on function public.staff_jobs_left() from public, anon, authenticated;

create or replace function public.recompute_orders_staff() returns trigger
language plpgsql security definer set search_path = public as $$
declare o_n text[] := '{}'; n_n text[] := '{}'; o_p text[] := '{}'; n_p text[] := '{}'; k text[]; p text[]; allof boolean := tg_op <> 'UPDATE';
begin
  if tg_op <> 'INSERT' then
    o_n := array(select lower(btrim(x)) from unnest(old.pos_names || old.name) x where btrim(x) <> ''); o_p := coalesce(old.pages, '{}');
  end if;
  if tg_op <> 'DELETE' then
    n_n := array(select lower(btrim(x)) from unnest(new.pos_names || new.name) x where btrim(x) <> ''); n_p := coalesce(new.pages, '{}');
  end if;
  if tg_op = 'UPDATE' then
    allof := (old.team_id, old.project_id, old.active) is distinct from (new.team_id, new.project_id, new.active);
  end if;
  if allof then k := o_n || n_n; p := o_p || n_p;
  else   -- chỉ những mã / shop vừa thêm hoặc vừa bỏ
    k := array(select x from unnest(o_n || n_n) x where not (x = any(o_n) and x = any(n_n)));
    p := array(select x from unnest(o_p || n_p) x where not (x = any(o_p) and x = any(n_p)));
  end if;
  if cardinality(k) = 0 and cardinality(p) = 0 and not allof then return null; end if;
  insert into public.staff_jobs (staff_id, names, pages)
  values (case when allof and tg_op <> 'INSERT' then old.id end, k, p);
  return null;
end $$;

-- recompute_batch: chèn thêm bước xử lý hàng chờ vào bản đang chạy (không viết lại cả hàm).
do $do$
declare d text; a text; b text;
begin
  d := pg_get_functiondef('public.recompute_batch(integer)'::regprocedure);
  if d like '%staff_jobs_step%' then return; end if;
  a := '''recompute_after''), ''-infinity'');';
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 or d !~ 'n bigint' then
    raise exception 'Bản recompute_batch trên máy chủ khác bản dự kiến, chưa sửa gì. Gửi lại dòng này cho Claude.';
  end if;
  b := a || '
  n := public.staff_jobs_step(p_limit);
  if n > 0 then
    return query select n, public.staff_jobs_left() + (select count(*) from public.orders where derived_at is null or derived_at < since);
    return;
  end if;';
  execute replace(d, a, b);
end $do$;
notify pgrst, 'reload schema';

-- Kết quả: kiểm tra thật.
select 'Lưu nhân sự xong ngay' as viec, case when pg_get_functiondef('public.recompute_orders_staff()'::regprocedure) like '%staff_jobs%'
         and exists (select 1 from pg_trigger t where t.tgrelid = 'public.staff'::regclass and t.tgfoid = 'public.recompute_orders_staff()'::regprocedure and t.tgenabled <> 'D') then 'Đã xong' else 'CHƯA XONG' end as ket_qua
union all
select 'Tính lại đơn theo từng đợt', case when pg_get_functiondef('public.recompute_batch(integer)'::regprocedure) like '%staff_jobs_step%' then 'Đã xong' else 'CHƯA XONG' end
union all
select 'Chỉ mục tìm đơn theo shop', case when (select count(*) from pg_index i where i.indisvalid and i.indexrelid in (to_regclass('public.orders_page_name'), to_regclass('public.orders_page_id'), to_regclass('public.orders_seller_name_l'))) = 3 then 'Đã xong' else 'CHƯA XONG' end;
