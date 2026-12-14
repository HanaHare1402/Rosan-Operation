-- Kế hoạch công việc: mỗi việc có MỤC TIÊU ĐO ĐƯỢC và KẾT QUẢ THỰC TẾ.
--   goal_metric : tên chỉ số, VD "Tỷ lệ hoàn"
--   goal_op     : 'ge' = tối thiểu (kết quả ≥ mục tiêu là đạt), 'le' = tối đa (≤ là đạt, VD tỷ lệ hoàn), 'eq' = đúng bằng
--   goal_value  : con số mục tiêu, VD 30
--   goal_unit   : đơn vị, VD "%", "đơn", "ngày"
--   actual      : kết quả thực tế người phụ trách điền cuối kỳ
-- Trigger kpi_tasks_guard không chặn các cột này: người phụ trách (đã gắn tài khoản) tự đặt mục tiêu và điền kết quả việc của mình.
-- Chạy lại nhiều lần không lỗi.
alter table public.kpi_tasks add column if not exists goal_metric text not null default '';
alter table public.kpi_tasks add column if not exists goal_op text not null default 'ge';
alter table public.kpi_tasks add column if not exists goal_value numeric;
alter table public.kpi_tasks add column if not exists goal_unit text not null default '';
alter table public.kpi_tasks add column if not exists actual numeric;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'kpi_tasks_goal_op_check') then
    alter table public.kpi_tasks add constraint kpi_tasks_goal_op_check check (goal_op in ('ge', 'le', 'eq'));
  end if;
end $$;
notify pgrst, 'reload schema';
