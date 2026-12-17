-- Kiểm tra (chỉ đọc, không sửa gì): báo cáo nhập xuất tồn cách mới có khớp cách cũ không.
-- So mọi kho, 3 tháng gần nhất + tháng này + phần "sau kỳ". Có thể mất 1–2 phút.
-- Kết quả: mỗi dòng một kho / kỳ; cột lech phải bằng 0 hết.
with k as (
  select w.id as kho, v.a, v.b
  from public.warehouses w
  cross join (values
    ((date_trunc('month', current_date) - interval '3 months')::date, (date_trunc('month', current_date) - interval '2 months')::date),
    ((date_trunc('month', current_date) - interval '2 months')::date, (date_trunc('month', current_date) - interval '1 month')::date),
    (date_trunc('month', current_date)::date, (current_date + 1)),
    ((date_trunc('month', current_date) - interval '3 months')::date, null::date)
  ) v(a, b)
  where w.active
)
select k.kho, to_char(k.a, 'dd/mm/yyyy') as tu, coalesce(to_char(k.b, 'dd/mm/yyyy'), 'nay') as den, x.so_dong, x.lech
from k
cross join lateral (
  with o as materialized (select e from jsonb_array_elements(public.stock_flow_old(k.kho, k.a, k.b)) e),
       n as materialized (select e from jsonb_array_elements(public.stock_flow_new(k.kho, k.a, k.b)) e)
  select (select count(*) from n) as so_dong,
         (select count(*) from (select e from o except all select e from n) p) + (select count(*) from (select e from n except all select e from o) q) as lech
) x
order by x.lech desc, k.kho, k.a;
