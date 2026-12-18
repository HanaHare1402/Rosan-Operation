-- Đo xem tổng hợp 1 (ngày, shop) mất bao lâu ở từng phần. CHỈ ĐỌC (chỉ tính thử, không ghi gì vào bảng thật).
-- Kết quả: mỗi dòng một phần, cột ms = mili giây (1000 ms = 1 giây).
create temp table if not exists _do (stt int, phan text, ms numeric, so_don bigint);
truncate _do;
do $$
declare d date; s text; t timestamptz; n bigint;
begin
  select x.day, x.shop_id into d, s from (
    select day, shop_id from public.order_daily_dirty union all select day, shop_id from public.stock_ship_dirty
  ) x order by x.day desc limit 1;
  if d is null then insert into _do values (0, 'Không còn ngày nào chờ tổng hợp', null, null); return; end if;
  select count(*) into n from public.orders where local_day = d and shop_id = s;
  insert into _do values (0, 'Ngày ' || to_char(d, 'dd/mm/yyyy') || ', shop ' || s, null, n);
  t := clock_timestamp(); perform count(*) from public.order_daily_agg(d, d + 1, s);
  insert into _do values (1, 'Số đơn (order_daily)', round(extract(epoch from clock_timestamp() - t) * 1000), null);
  t := clock_timestamp(); perform count(*) from public.product_daily_agg(d, d + 1, s);
  insert into _do values (2, 'Sản phẩm (product_daily)', round(extract(epoch from clock_timestamp() - t) * 1000), null);
  t := clock_timestamp(); perform count(*) from public.page_daily_agg(d, d + 1, s);
  insert into _do values (3, 'Page (page_daily)', round(extract(epoch from clock_timestamp() - t) * 1000), null);
  t := clock_timestamp(); perform count(*) from public.stock_ship_agg(d, d + 1, s);
  insert into _do values (4, 'Tồn kho (stock_ship_daily)', round(extract(epoch from clock_timestamp() - t) * 1000), null);
  t := clock_timestamp(); perform count(*) from public.orders where local_day = d and shop_id = s and items is not null;
  insert into _do values (5, 'Chỉ đọc đơn của ngày đó', round(extract(epoch from clock_timestamp() - t) * 1000), null);
end $$;
select phan, ms, so_don from _do order by stt;
