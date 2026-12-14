-- Kế hoạch công việc: thêm điểm nhân sự TỰ ĐÁNH GIÁ (1–5) cho từng việc, bên cạnh điểm QUẢN LÝ ĐÁNH GIÁ (cột quality có sẵn).
--   * self_quality: người phụ trách việc tự chấm (quản lý cũng sửa được). Trigger kpi_tasks_guard không chặn cột này,
--     nên nhân viên đã gắn tài khoản tự chấm được việc của mình; quality vẫn chỉ quản lý chấm.
--   * kpi_config.w_self: trọng số của điểm tự đánh giá trong điểm KPI (mặc định 0% = chỉ để đối chiếu, không tính điểm).
-- Chạy lại nhiều lần không lỗi.
alter table public.kpi_tasks add column if not exists self_quality smallint;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'kpi_tasks_self_quality_check') then
    alter table public.kpi_tasks add constraint kpi_tasks_self_quality_check check (self_quality between 1 and 5);
  end if;
end $$;
alter table public.kpi_config add column if not exists w_self numeric not null default 0;
