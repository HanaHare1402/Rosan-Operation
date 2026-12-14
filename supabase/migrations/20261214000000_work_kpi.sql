-- Kế hoạch công việc & KPI nhân sự (thay file "Monthly Plan & Report" của phòng Tài chính – Kế toán).
--   * kpi_people: người được giao việc (tên như cột PIC trong file), gắn được với tài khoản đăng nhập.
--     manager = được tạo / sửa việc, chấm chất lượng, đổi cách tính.
--   * kpi_tasks: mỗi việc của một tháng: kế hoạch (tên việc, tần suất, ưu tiên, người, hạn, kết quả cần đạt)
--     và báo cáo (kết quả từng tuần, kết quả tháng, ngày hoàn thành, trạng thái); quality = điểm chất lượng 1–5 quản lý chấm.
--   * kpi_config: trọng số điểm KPI (hoàn thành / đúng hạn / chất lượng) và hệ số theo mức ưu tiên.
-- Quyền: admin luôn là quản lý. Chưa có ai được đánh dấu quản lý thì tài khoản kế toán được coi là quản lý (để bắt đầu).
-- Ban lãnh đạo và người có tên trong danh sách được xem; mỗi người chỉ sửa được phần báo cáo của việc mình.
-- Chạy lại nhiều lần không lỗi.

create table if not exists public.kpi_people (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  user_id uuid references auth.users(id) on delete set null,
  manager boolean not null default false,
  active boolean not null default true,
  sort int not null default 0,
  created_at timestamptz not null default now()
);
create unique index if not exists kpi_people_user on public.kpi_people (user_id) where user_id is not null;

create table if not exists public.kpi_tasks (
  id bigint generated always as identity primary key,
  month date not null,                               -- ngày đầu tháng
  section text not null default '',                  -- phần hành (XỬ LÝ DỮ LIỆU, MUA HÀNG…)
  title text not null,
  freq text not null default 'Phát sinh',            -- Hàng ngày / Hàng tuần / Hàng tháng / Hàng quý / Phát sinh
  priority text not null default 'Trung bình',       -- Cao / Trung bình / Thấp
  person_id uuid references public.kpi_people(id) on delete set null,
  deadline date,
  target text not null default '',                   -- kết quả cần đạt
  note text not null default '',
  weeks text[] not null default '{}',                -- kết quả tuần 1..5
  result text not null default '',                   -- kết quả tháng
  link text not null default '',
  done_day date,
  status text not null default 'todo' check (status in ('todo', 'doing', 'done', 'cancel')),
  quality smallint check (quality between 1 and 5),
  sort int not null default 0,
  updated_at timestamptz not null default now(),
  updated_by_name text,
  created_at timestamptz not null default now()
);
create index if not exists kpi_tasks_month on public.kpi_tasks (month, sort);
create index if not exists kpi_tasks_person on public.kpi_tasks (person_id, month);

create table if not exists public.kpi_config (
  id int primary key default 1 check (id = 1),
  w_done numeric not null default 40,
  w_time numeric not null default 30,
  w_qual numeric not null default 30,
  p_high numeric not null default 2,
  p_mid numeric not null default 1,
  p_low numeric not null default 1,
  updated_at timestamptz not null default now()
);
insert into public.kpi_config (id) values (1) on conflict (id) do nothing;

-- ---------- quyền ----------
create or replace function public.kpi_is_manager() returns boolean
language sql stable security definer set search_path = public as $$
  select public.has_role('admin')
      or exists (select 1 from public.kpi_people where user_id = auth.uid() and manager and active)
      or (public.has_role('ke_toan') and not exists (select 1 from public.kpi_people where manager and active and user_id is not null))
$$;

create or replace function public.kpi_can_read() returns boolean
language sql stable security definer set search_path = public as $$
  select public.kpi_is_manager() or public.has_role('lanh_dao')
      or exists (select 1 from public.kpi_people where user_id = auth.uid() and active)
$$;

create or replace function public.kpi_my_person() returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.kpi_people where user_id = auth.uid() and active limit 1
$$;

alter table public.kpi_people enable row level security;
alter table public.kpi_tasks enable row level security;
alter table public.kpi_config enable row level security;
revoke all on public.kpi_people, public.kpi_tasks, public.kpi_config from anon, authenticated;
grant select, insert, update, delete on public.kpi_people, public.kpi_tasks to authenticated;
grant select, update on public.kpi_config to authenticated;

drop policy if exists kpi_people_read on public.kpi_people;
create policy kpi_people_read on public.kpi_people for select to authenticated using ((select public.kpi_can_read()));
drop policy if exists kpi_people_write on public.kpi_people;
create policy kpi_people_write on public.kpi_people for all to authenticated
  using ((select public.kpi_is_manager())) with check ((select public.kpi_is_manager()));

drop policy if exists kpi_config_read on public.kpi_config;
create policy kpi_config_read on public.kpi_config for select to authenticated using ((select public.kpi_can_read()));
drop policy if exists kpi_config_write on public.kpi_config;
create policy kpi_config_write on public.kpi_config for update to authenticated
  using ((select public.kpi_is_manager())) with check ((select public.kpi_is_manager()));

drop policy if exists kpi_tasks_read on public.kpi_tasks;
create policy kpi_tasks_read on public.kpi_tasks for select to authenticated using ((select public.kpi_can_read()));
drop policy if exists kpi_tasks_ins on public.kpi_tasks;
create policy kpi_tasks_ins on public.kpi_tasks for insert to authenticated with check ((select public.kpi_is_manager()));
drop policy if exists kpi_tasks_del on public.kpi_tasks;
create policy kpi_tasks_del on public.kpi_tasks for delete to authenticated using ((select public.kpi_is_manager()));
drop policy if exists kpi_tasks_upd on public.kpi_tasks;
create policy kpi_tasks_upd on public.kpi_tasks for update to authenticated
  using ((select public.kpi_is_manager()) or person_id = (select public.kpi_my_person()))
  with check ((select public.kpi_is_manager()) or person_id = (select public.kpi_my_person()));

-- Người không phải quản lý chỉ sửa được phần báo cáo: kết quả tuần / tháng, ghi chú, ngày xong, trạng thái (trừ Huỷ).
create or replace function public.kpi_tasks_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.updated_at := now();
  new.updated_by_name := coalesce((select nullif(full_name, '') from public.profiles where id = auth.uid()), new.updated_by_name);
  if auth.uid() is null or public.kpi_is_manager() then return new; end if;
  if new.month is distinct from old.month or new.section is distinct from old.section or new.title is distinct from old.title
     or new.freq is distinct from old.freq or new.priority is distinct from old.priority or new.person_id is distinct from old.person_id
     or new.deadline is distinct from old.deadline or new.target is distinct from old.target or new.quality is distinct from old.quality
     or new.sort is distinct from old.sort or (new.status = 'cancel' and old.status <> 'cancel') then
    raise exception 'Bạn chỉ được cập nhật phần báo cáo (kết quả, ngày hoàn thành, trạng thái) của việc mình phụ trách. Muốn đổi hạn, người làm hay huỷ việc, hãy nhờ quản lý.';
  end if;
  return new;
end $$;
drop trigger if exists kpi_tasks_guard on public.kpi_tasks;
create trigger kpi_tasks_guard before update on public.kpi_tasks for each row execute function public.kpi_tasks_guard();

-- Danh sách tài khoản đăng nhập để quản lý gắn với người trong danh sách (profiles chỉ admin xem được hết).
create or replace function public.kpi_accounts() returns table (id uuid, name text, email text, role text)
language sql stable security definer set search_path = public as $$
  select p.id, coalesce(nullif(p.full_name, ''), u.email::text), u.email::text, p.role::text
  from public.profiles p join auth.users u on u.id = p.id
  where public.kpi_is_manager()
  order by 2
$$;
revoke all on function public.kpi_accounts() from public, anon;
grant execute on function public.kpi_accounts() to authenticated;
grant execute on function public.kpi_is_manager(), public.kpi_can_read(), public.kpi_my_person() to authenticated;
