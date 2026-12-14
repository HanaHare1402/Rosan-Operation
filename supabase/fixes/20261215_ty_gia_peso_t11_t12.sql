-- Nhập tỷ giá Peso (PHP) hằng ngày tháng 11–12/2026 theo bảng kế toán gửi ngày 15/12/2026.
-- Cần chạy file supabase/migrations/20261215000000_fx_rates.sql trước.
-- Ngày đã có tỷ giá PHP trên web thì ghi đè bằng số trong bảng này. Tháng đã chốt thì báo lỗi, không ghi gì.
-- Chạy lại nhiều lần không lỗi.
do $$ begin
  if to_regclass('public.fx_daily') is null then
    raise exception 'Chưa có phần Tỷ giá trên database. Chạy file 20261215000000_fx_rates.sql trước rồi chạy lại file này.';
  end if;
end $$;

insert into public.fx_currencies (code, name, sort) values ('PHP', 'Peso Philippines', 1) on conflict (code) do nothing;

insert into public.fx_daily (day, currency, rate, note, updated_by_name)
select d::date, 'PHP', r, 'Nhập từ bảng tỷ giá kế toán', 'Nhập từ file'
from (values
  ('2026-11-02', 401), ('2026-11-03', 402), ('2026-11-04', 405), ('2026-11-08', 405), ('2026-11-09', 403),
  ('2026-11-10', 403), ('2026-11-11', 403), ('2026-11-12', 401), ('2026-11-19', 403), ('2026-11-20', 403),
  ('2026-11-23', 403), ('2026-11-24', 403), ('2026-11-26', 403), ('2026-11-27', 403),
  ('2026-12-01', 403), ('2026-12-03', 403), ('2026-12-07', 403), ('2026-12-08', 403), ('2026-12-10', 402),
  ('2026-12-11', 401)
) v(d, r)
on conflict (day, currency) do update set rate = excluded.rate, note = excluded.note, updated_by_name = excluded.updated_by_name;

-- Kiểm tra: số ngày đã có tỷ giá PHP mỗi tháng và tỷ giá tạm tính
select to_char(m, 'MM/YYYY') as thang, count(*) as so_ngay_da_nhap,
       extract(day from m + interval '1 month' - interval '1 day')::int as so_ngay_trong_thang,
       round(avg(rate), 2) as tam_tinh
from (select date_trunc('month', day)::date as m, rate from public.fx_daily
      where currency = 'PHP' and day >= '2026-11-01' and day < '2027-01-01') x
group by m order by m;
