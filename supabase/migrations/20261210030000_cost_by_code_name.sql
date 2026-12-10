-- Giá vốn: nhận thêm trường hợp MÃ hàng trong kho chính là tên tiếng Anh ở bảng giá vốn
-- (ví dụ kiểm kho theo file MISA: mã "Banana Cutter", tên "Dao cắt chuối").
-- Trước đây chỉ khớp mã = mã hoặc tên = tên tiếng Anh nên các mã này hiện "chưa có giá vốn".
-- Chạy lại nhiều lần không lỗi.
create or replace function public.cost_at(p_code text, p_name text, p_day date) returns numeric
language sql stable security definer set search_path = public as $$
  with k as (select coalesce((select cost_code from public.product_alias where pos_key = lower(p_code)), p_code) as code),
  m as (
    select p.unit_cost_vnd, p.purchase_date, p.id from public.purchases p, k
    where lower(p.code) = lower(k.code)
       or (p_name is not null and p_name <> '' and lower(p.name_en) = lower(p_name))
       or (k.code is not null and k.code <> '' and lower(p.name_en) = lower(k.code))
  )
  select coalesce(
    (select unit_cost_vnd from m where purchase_date <= p_day order by purchase_date desc, id desc limit 1),
    (select unit_cost_vnd from m order by purchase_date asc, id asc limit 1))
$$;
