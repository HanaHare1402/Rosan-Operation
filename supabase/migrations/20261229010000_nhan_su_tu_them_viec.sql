-- Kế hoạch công việc: NHÂN SỰ TỰ THÊM VIỆC CHO CHÍNH MÌNH và sửa việc mình đã thêm, tới ngày khoá tháng.
--   * Chỉ thêm việc đứng tên mình, từ tháng trước (nếu chưa khoá) tới 3 tháng sau.
--   * Việc mình thêm: sửa được tên, phần hành, tần suất, ưu tiên, hạn, kết quả cần đạt. Việc quản lý giao: vẫn chỉ ghi báo cáo.
--   * Không được: chấm điểm quản lý, đổi người phụ trách, chuyển tháng, huỷ, xoá việc.
--   * Tháng đã khoá hoặc KPI đã duyệt: không thêm, không sửa.
-- Cần chạy sau 20261222000000_kpi_lock.sql và 20261223030000_kpi_approval.sql. Chạy lại nhiều lần không lỗi.
begin;

-- Ai thêm việc. Việc cũ để trống = do quản lý giao.
alter table public.kpi_tasks add column if not exists created_by uuid;
alter table public.kpi_tasks alter column created_by set default auth.uid();

create or replace function public.kpi_tasks_ins_fill() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or public.kpi_is_manager() then
    new.created_by := coalesce(new.created_by, auth.uid());
    return new;
  end if;
  new.created_by := auth.uid();
  new.quality := null;
  new.created_at := now();
  new.updated_at := now();
  new.updated_by_name := (select nullif(full_name, '') from public.profiles where id = auth.uid());
  if new.person_id is distinct from public.kpi_my_person() then
    raise exception 'Bạn chỉ thêm được việc cho chính mình.';
  end if;
  if new.month is distinct from date_trunc('month', new.month)::date
     or new.month < (date_trunc('month', now() at time zone 'Asia/Ho_Chi_Minh') - interval '1 month')::date
     or new.month > (date_trunc('month', now() at time zone 'Asia/Ho_Chi_Minh') + interval '3 months')::date then
    raise exception 'Chỉ thêm được việc từ tháng trước tới 3 tháng sau.';
  end if;
  if public.kpi_month_locked(new.month) then
    raise exception 'Kế hoạch tháng % đã khoá: chỉ quản lý thêm được việc.', to_char(new.month, 'MM/YYYY');
  end if;
  if new.status = 'cancel' then raise exception 'Không thêm được việc ở trạng thái Huỷ.'; end if;
  return new;
end $$;
drop trigger if exists kpi_tasks_ins_fill on public.kpi_tasks;
create trigger kpi_tasks_ins_fill before insert on public.kpi_tasks for each row execute function public.kpi_tasks_ins_fill();

drop policy if exists kpi_tasks_ins_own on public.kpi_tasks;
create policy kpi_tasks_ins_own on public.kpi_tasks for insert to authenticated
  with check (person_id = (select public.kpi_my_person()) and created_by = (select auth.uid()));

-- Vá hàm đang chạy: việc mình tự thêm thì sửa được phần kế hoạch.
do $$
declare s text; a text := '  if new.month is distinct from old.month or new.section is distinct from old.section';
begin
  s := pg_get_functiondef('public.kpi_tasks_guard()'::regprocedure);
  if position('created_by' in s) = 0 then
    if position('kpi_month_locked' in s) = 0 or (length(s) - length(replace(s, a, ''))) <> length(a) then
      raise exception 'Hàm kpi_tasks_guard khác bản dự kiến nên chưa sửa gì. Gửi thông báo này cho người làm web.';
    end if;
    s := replace(s, a, $x$  if new.created_by is distinct from old.created_by then
    raise exception 'Không đổi được người thêm việc.';
  end if;
  if old.created_by = auth.uid() and old.person_id = public.kpi_my_person() then
    if new.month is distinct from old.month or new.person_id is distinct from old.person_id or new.quality is distinct from old.quality
       or new.sort is distinct from old.sort or (new.status = 'cancel' and old.status <> 'cancel') then
      raise exception 'Bạn sửa được nội dung việc mình thêm, nhưng đổi tháng, người làm, điểm quản lý chấm hay huỷ việc thì nhờ quản lý.';
    end if;
    return new;
  end if;
$x$ || a);
    execute s;
  end if;
end $$;

notify pgrst, 'reload schema';
commit;
select 'Nhân sự đã tự thêm và sửa được việc của mình tới ngày khoá tháng' as ket_qua;
