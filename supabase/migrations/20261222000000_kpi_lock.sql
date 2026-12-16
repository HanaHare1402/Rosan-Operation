-- Kế hoạch công việc: TỰ ĐỘNG KHOÁ kết quả tháng cũ.
--   kpi_config.lock_day: từ ngày này của tháng sau (giờ Việt Nam), nhân sự không sửa được việc của tháng trước nữa
--   (kết quả, trạng thái, mục tiêu, tự đánh giá…). Chỉ quản lý vẫn cập nhật được. Mặc định 2; đặt 0 = không khoá.
--   VD lock_day = 2: việc tháng 11/2026 khoá với nhân sự từ 00:00 ngày 02/12/2026.
-- Cần chạy sau file 20261214000000_work_kpi.sql. Chạy lại nhiều lần không lỗi.
alter table public.kpi_config add column if not exists lock_day int not null default 2;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'kpi_config_lock_day_check') then
    alter table public.kpi_config add constraint kpi_config_lock_day_check check (lock_day between 0 and 28);
  end if;
end $$;

-- Tháng p_month (ngày đầu tháng) đã khoá với nhân sự chưa.
create or replace function public.kpi_month_locked(p_month date) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select lock_day from public.kpi_config where id = 1), 0) > 0
     and (now() at time zone 'Asia/Ho_Chi_Minh')::date
         >= (date_trunc('month', p_month) + interval '1 month')::date + (select lock_day from public.kpi_config where id = 1) - 1
$$;
grant execute on function public.kpi_month_locked(date) to authenticated;

-- Người không phải quản lý: chỉ sửa phần báo cáo của việc mình, và chỉ khi tháng của việc chưa khoá.
create or replace function public.kpi_tasks_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare d int;
begin
  new.updated_at := now();
  new.updated_by_name := coalesce((select nullif(full_name, '') from public.profiles where id = auth.uid()), new.updated_by_name);
  if auth.uid() is null or public.kpi_is_manager() then return new; end if;
  if public.kpi_month_locked(old.month) then
    d := (select lock_day from public.kpi_config where id = 1);
    raise exception 'Kế hoạch tháng % đã khoá từ ngày %: chỉ quản lý được cập nhật. Cần sửa kết quả, hãy nhờ quản lý.',
      to_char(old.month, 'MM/YYYY'), to_char((date_trunc('month', old.month) + interval '1 month')::date + d - 1, 'DD/MM/YYYY');
  end if;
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
notify pgrst, 'reload schema';
