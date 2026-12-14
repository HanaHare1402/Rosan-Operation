-- Kế hoạch công việc: mục tiêu được ghi bằng CHỮ (VD "Nộp tờ khai thuế trước ngày 20"), không bắt buộc là con số.
--   Mục tiêu chữ: goal_metric = nội dung mục tiêu, goal_value để trống.
--   goal_met: người phụ trách / quản lý chọn Đạt (true) / Chưa đạt (false) cho mục tiêu chữ. Mục tiêu con số thì trang tự so, cột này để trống.
-- Cần chạy sau file 20261214020000_kpi_goal.sql. Chạy lại nhiều lần không lỗi.
alter table public.kpi_tasks add column if not exists goal_met boolean;
notify pgrst, 'reload schema';
