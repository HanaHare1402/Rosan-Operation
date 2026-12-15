-- Bảng giá vốn theo tháng do kế toán tải lên từ file Excel (màn Báo cáo → Giá vốn).
-- Mỗi dòng: một SKU × một tháng. Tải lại file thì ghi đè giá của đúng SKU × tháng đó.
-- Màn Giá vốn ưu tiên số trong bảng này; SKU / tháng chưa có thì tạm tính từ giá nhập gần nhất.
-- Chạy lại nhiều lần không lỗi.

create table if not exists public.cost_monthly (
  sku_key text not null,                    -- lower(btrim(SKU))
  month date not null,                      -- ngày 1 của tháng
  sku text not null,
  name text,
  kind text,                                -- Phân loại trong file (Đơn lẻ / Combo …)
  grp text,                                 -- Nhóm hàng trong file
  cost_vnd numeric not null,
  updated_by_name text,
  updated_at timestamptz not null default now(),
  primary key (sku_key, month)
);
create index if not exists cost_monthly_month on public.cost_monthly (month);

alter table public.cost_monthly enable row level security;
grant select, insert, update, delete on public.cost_monthly to authenticated;
drop policy if exists cost_monthly_read on public.cost_monthly;
create policy cost_monthly_read on public.cost_monthly for select to authenticated
  using ((select public.has_role('admin','quan_ly','ke_toan','lanh_dao')));
drop policy if exists cost_monthly_write on public.cost_monthly;
create policy cost_monthly_write on public.cost_monthly for all to authenticated
  using ((select public.has_role('admin','ke_toan'))) with check ((select public.has_role('admin','ke_toan')));
