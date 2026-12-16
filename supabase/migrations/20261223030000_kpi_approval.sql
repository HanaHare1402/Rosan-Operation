-- Kế hoạch công việc: QUẢN LÝ DUYỆT KPI THÁNG.
--   Sau khi hết tháng và chấm xong, quản lý bấm "Duyệt" cho từng người: lưu lại KPI %, hệ số KPI lúc duyệt (dùng để tính lương).
--   Đã duyệt thì việc của người đó trong tháng đó bị chốt: không ai thêm, sửa, xoá được (kể cả quản lý) cho tới khi bỏ duyệt.
-- Cần chạy sau các file 20261214000000_work_kpi.sql và 20261222000000_kpi_lock.sql. Chạy lại nhiều lần không lỗi.
create table if not exists public.kpi_approvals (
  id bigint generated always as identity primary key,
  month date not null,                                  -- ngày đầu tháng
  person_id uuid not null references public.kpi_people(id) on delete cascade,
  kpi numeric,                                          -- KPI % lúc duyệt (0–1,1); null = chưa có việc được chấm
  coef numeric,                                         -- hệ số KPI lúc duyệt
  n_scored int not null default 0,                      -- số việc được chấm
  tmp boolean not null default false,                   -- dưới số việc tối thiểu → hệ số tạm tính
  note text not null default '',
  approved_by uuid default auth.uid(),
  approved_name text not null default '',
  approved_at timestamptz not null default now(),
  unique (month, person_id)
);

-- Tên người duyệt lấy từ hồ sơ đăng nhập, không tin số liệu trình duyệt gửi lên.
create or replace function public.kpi_approvals_fill() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.month := date_trunc('month', new.month)::date;
  new.approved_by := coalesce(auth.uid(), new.approved_by);
  new.approved_at := now();
  new.approved_name := coalesce((select nullif(full_name, '') from public.profiles where id = auth.uid()),
                                (select email from auth.users where id = auth.uid()), nullif(new.approved_name, ''), 'Hệ thống');
  return new;
end $$;
drop trigger if exists kpi_approvals_fill on public.kpi_approvals;
create trigger kpi_approvals_fill before insert or update on public.kpi_approvals for each row execute function public.kpi_approvals_fill();

alter table public.kpi_approvals enable row level security;
revoke all on public.kpi_approvals from anon, authenticated;
grant select, insert, delete on public.kpi_approvals to authenticated;

drop policy if exists kpi_approvals_read on public.kpi_approvals;
create policy kpi_approvals_read on public.kpi_approvals for select to authenticated using ((select public.kpi_can_read()));
drop policy if exists kpi_approvals_ins on public.kpi_approvals;
create policy kpi_approvals_ins on public.kpi_approvals for insert to authenticated with check ((select public.kpi_is_manager()));
drop policy if exists kpi_approvals_del on public.kpi_approvals;
create policy kpi_approvals_del on public.kpi_approvals for delete to authenticated using ((select public.kpi_is_manager()));
-- Kế toán viên không được xoá dữ liệu (giống file 20261223010000_ke_toan_vien.sql); chưa có vai trò này thì bỏ qua.
do $$ begin
  if exists (select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid where t.typname = 'app_role' and e.enumlabel = 'ke_toan_vien') then
    execute 'drop policy if exists kpi_approvals_no_del_ktv on public.kpi_approvals';
    execute 'create policy kpi_approvals_no_del_ktv on public.kpi_approvals as restrictive for delete to authenticated using (not (select public.has_role(''ke_toan_vien'')))';
  end if;
end $$;

-- Việc của (tháng, người) đã duyệt thì bị chốt với mọi tài khoản đăng nhập. Chạy SQL trực tiếp (không đăng nhập) vẫn sửa được.
create or replace function public.kpi_tasks_approved_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare ms date[] := '{}'; ps uuid[] := '{}'; i int; a record;
begin
  if auth.uid() is null then return coalesce(new, old); end if;
  if tg_op in ('UPDATE', 'DELETE') then ms := ms || old.month; ps := ps || old.person_id; end if;
  if tg_op in ('UPDATE', 'INSERT') then ms := ms || new.month; ps := ps || new.person_id; end if;
  for i in 1 .. coalesce(array_length(ms, 1), 0) loop
    if ps[i] is null then continue; end if;
    select k.approved_name, k.approved_at, pp.name into a
      from public.kpi_approvals k join public.kpi_people pp on pp.id = k.person_id
     where k.month = date_trunc('month', ms[i])::date and k.person_id = ps[i];
    if found then
      raise exception 'KPI tháng % của % đã được % duyệt ngày %: kết quả đã chốt. Muốn sửa, quản lý vào tab Duyệt KPI bấm "Bỏ duyệt" trước.',
        to_char(ms[i], 'MM/YYYY'), a.name, a.approved_name, to_char(a.approved_at at time zone 'Asia/Ho_Chi_Minh', 'DD/MM/YYYY');
    end if;
  end loop;
  return coalesce(new, old);
end $$;
drop trigger if exists kpi_tasks_approved_guard on public.kpi_tasks;
create trigger kpi_tasks_approved_guard before insert or update or delete on public.kpi_tasks
  for each row execute function public.kpi_tasks_approved_guard();

notify pgrst, 'reload schema';
