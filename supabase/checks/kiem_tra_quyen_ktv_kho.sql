-- Kiểm tra quyền xem Nhập xuất tồn của kế toán viên (CHỈ ĐỌC). Mỗi dòng một hàm; cột co_ke_toan_vien phải là true hết.
select p.proname as ham, bool_and(position('ke_toan_vien' in pg_get_functiondef(p.oid)) > 0) as co_ke_toan_vien
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname in ('stock_flow_old', 'stock_flow_new', 'stock_ledger', 'stock_ledger_orders', 'stock_since', 'stock_report')
group by 1
union all
select 'Đã chạy file Kho sách (20261223230000)', to_regprocedure('public.stock_vkey(text)') is not null
order by 2, 1;
