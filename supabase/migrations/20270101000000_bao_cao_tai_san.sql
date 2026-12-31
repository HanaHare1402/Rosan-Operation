-- Báo cáo tài sản theo tháng (trang taisan.html).
--   * Admin là chủ sở hữu: luôn xem, nhập số, khoá tháng được, không cần có tên trong bảng nào.
--   * Tạm thời mở cho phòng kế toán (vai trò kế toán, kế toán viên) với đủ quyền: bảng asset_roles.
--     Đóng lại: delete from public.asset_roles where true;
--   * Người khác chỉ xem được khi có tên trong bảng asset_users; can_edit = true mới nhập số, lấy số từ web, khoá tháng.
--     Danh sách chỉ sửa bằng SQL Editor, không ai tự thêm mình trên web.
--   * Không ai đọc / ghi thẳng được các bảng này, chỉ qua các hàm bên dưới. Mọi lần sửa, khoá, mở khoá đều ghi nhật ký.
--   * Không sửa bảng hay hàm nào đang có. Chạy lại nhiều lần không lỗi, không mất số đã nhập.
begin;
create table if not exists public.asset_users (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  can_edit boolean not null default false,
  created_at timestamptz not null default now());
-- Chỉ mở cho phòng kế toán ở lần tạo bảng đầu tiên: đã đóng lại rồi thì chạy lại file này không tự mở ra.
do $$ begin
  if to_regclass('public.asset_roles') is null then
    create table public.asset_roles (role text primary key, can_edit boolean not null default false);
    insert into public.asset_roles (role, can_edit) values ('ke_toan', true), ('ke_toan_vien', true);
  end if;
end $$;
create table if not exists public.asset_months (
  month date primary key check (extract(day from month) = 1 and month >= date '2026-11-01'),
  manual jsonb not null default '{}'::jsonb,   -- { mã khoản: số đồng }
  auto jsonb not null default '{}'::jsonb,     -- { mã khoản: { v: số đồng, at: lúc lấy, note: [ghi chú] } }
  locked boolean not null default false,
  locked_at timestamptz, locked_by text,
  updated_at timestamptz not null default now(), updated_by text);
create table if not exists public.asset_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(), by_id uuid, by_name text, month date not null, act text not null, old jsonb, new jsonb);
alter table public.asset_users enable row level security;
alter table public.asset_roles enable row level security;
alter table public.asset_months enable row level security;
alter table public.asset_log enable row level security;
revoke all on public.asset_users, public.asset_roles, public.asset_months, public.asset_log from public, anon, authenticated;

create or replace function public.asset_me() returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('see', count(*) > 0, 'edit', coalesce(bool_or(x.can_edit), false))
  from public.profiles p cross join lateral (
    select a.can_edit from public.asset_users a where a.user_id = p.id
    union all select r.can_edit from public.asset_roles r where r.role = p.role::text
    union all select true where p.role::text = 'admin') x   -- admin là chủ sở hữu: luôn đủ quyền, không phụ thuộc hai bảng trên
  where p.id = auth.uid() and p.role is not null
$$;

create or replace function public.asset_get() returns jsonb language sql stable security definer set search_path = public as $$
  select case when (public.asset_me()->>'see')::boolean then
    (select coalesce(jsonb_agg(jsonb_build_object('month', m.month, 'manual', m.manual, 'auto', m.auto, 'locked', m.locked, 'locked_at', m.locked_at, 'locked_by', m.locked_by,
       'updated_at', m.updated_at, 'updated_by', m.updated_by) order by m.month), '[]'::jsonb) from public.asset_months m) end
$$;

-- p_act: 'manual' (thay toàn bộ số nhập tay), 'auto' (ghi các khoản vừa lấy được, khoản khác giữ nguyên), 'lock', 'unlock'.
create or replace function public.asset_save(p_month date, p_act text, p_data jsonb default null) returns void
language plpgsql security definer set search_path = public as $$
declare o public.asset_months; n public.asset_months; who text; bad text;
begin
  if not coalesce((public.asset_me()->>'edit')::boolean, false) then raise exception 'Tài khoản này không được sửa báo cáo tài sản.'; end if;
  if p_month is null or extract(day from p_month) <> 1 or p_month < date '2026-11-01' or p_month > (now() at time zone 'Asia/Ho_Chi_Minh')::date then raise exception 'Tháng không hợp lệ.'; end if;
  if p_act not in ('manual', 'auto', 'lock', 'unlock') or p_act is null then raise exception 'Thao tác không hợp lệ.'; end if;
  select coalesce(nullif(btrim(full_name), ''), email) into who from public.profiles where id = auth.uid();
  insert into public.asset_months (month) values (p_month) on conflict (month) do nothing;
  select * into o from public.asset_months where month = p_month for update;
  if o.locked and p_act <> 'unlock' then raise exception 'Tháng này đã khoá. Mở khoá trước khi sửa.'; end if;
  if p_act in ('manual', 'auto') then
    if p_data is null or jsonb_typeof(p_data) <> 'object' then raise exception 'Số liệu không hợp lệ.'; end if;
    select e.key into bad from jsonb_each(p_data) e
    where e.key not in ('quy','quykhac','thu','ung','thukhac','ton','giao','duong','tonkhac','tscd','khac','ncc','khachdu','luong','thue','vay','nokhac','von','ln')
       or p_act = 'auto' and e.key not in ('quy','thu','ung','ton','giao','duong','ncc','khachdu')
       or p_act = 'manual' and (jsonb_typeof(e.value) <> 'number' or case when jsonb_typeof(e.value) = 'number' then abs((e.value #>> '{}')::numeric) >= 1e15 or (e.value #>> '{}')::numeric <> trunc((e.value #>> '{}')::numeric) end)
       or p_act = 'auto' and (jsonb_typeof(e.value) <> 'object' or coalesce(jsonb_typeof(e.value->'v'), 'null') not in ('number', 'null')) limit 1;
    if bad is not null then raise exception 'Số ở khoản "%" không hợp lệ.', bad; end if;
  end if;
  update public.asset_months m set
    manual = case when p_act = 'manual' then p_data else m.manual end,
    auto = case when p_act = 'auto' then m.auto || (select coalesce(jsonb_object_agg(e.key, e.value || jsonb_build_object('at', now())), '{}'::jsonb) from jsonb_each(p_data) e) else m.auto end,
    locked = case p_act when 'lock' then true when 'unlock' then false else m.locked end,
    locked_at = case p_act when 'lock' then now() when 'unlock' then null else m.locked_at end,
    locked_by = case p_act when 'lock' then who when 'unlock' then null else m.locked_by end,
    updated_at = now(), updated_by = who
  where m.month = p_month returning * into n;
  insert into public.asset_log (by_id, by_name, month, act, old, new)
  values (auth.uid(), who, p_month, p_act, case p_act when 'manual' then o.manual when 'auto' then o.auto end, case p_act when 'manual' then n.manual when 'auto' then n.auto end);
end $$;

-- Hàng đã rời kho nhưng chưa tới khách hoặc chưa hoàn về kho tính đến hết ngày p_to, theo giá vốn trên đơn.
create or replace function public.asset_ship(p_to date) returns jsonb language sql stable security definer set search_path = public set jit = off as $$
  with ok as (select p_to d where (public.asset_me()->>'edit')::boolean)
  select jsonb_build_object('v', coalesce(round(sum(o.cogs_vnd)), 0), 'n', count(*), 'thieu', count(*) filter (where o.cogs_missing > 0))
  from ok join public.orders o on o.status in (2, 4, 5) and o.shipped_at < (ok.d + 2)::timestamp at time zone 'UTC'
  left join public.markets k on k.id = o.market_id cross join lateral (select coalesce(k.timezone, 'Asia/Ho_Chi_Minh') tz) z
  where (o.shipped_at at time zone z.tz)::date <= ok.d and (o.status in (2, 4) or (o.returned_at at time zone z.tz)::date > ok.d)
$$;
revoke all on function public.asset_me(), public.asset_get(), public.asset_save(date, text, jsonb), public.asset_ship(date) from public, anon;
grant execute on function public.asset_me(), public.asset_get(), public.asset_save(date, text, jsonb), public.asset_ship(date) to authenticated;
commit;
notify pgrst, 'reload schema';
select p.email as tai_khoan, p.role::text as vai_tro, 'Xem, nhập số, khoá tháng' as quyen_bao_cao_tai_san
from public.profiles p where p.role::text = 'admin' or exists (select 1 from public.asset_roles r where r.role = p.role::text and r.can_edit)
union select p.email, p.role::text, case when a.can_edit then 'Xem, nhập số, khoá tháng' else 'Chỉ xem' end
from public.asset_users a join public.profiles p on p.id = a.user_id where p.role::text is distinct from 'admin' order by 2, 1;
