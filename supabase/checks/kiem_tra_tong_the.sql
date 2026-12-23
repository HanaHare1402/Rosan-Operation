-- CHỈ ĐỌC. Đo các điểm nghi có vấn đề sau khi rà tổng thể web (24/12/2026). Không thay đổi gì.
with r as materialized (
  select * from public.fb_resolve(date_trunc('month', current_date)::date, current_date)
), un as (
  select * from r where not skip and (staff_id is null or product_key is null)
), usd as (
  select coalesce(sum(case when upper(currency) = 'USD' then spend
           else spend * public.ad_rate_vnd(currency, day) / nullif(public.ad_rate_vnd('USD', day), 0) end), 0) as chua_gan from un
)
select 1 as stt, 'Chi phí Facebook tháng này CHƯA gán (USD) - không nằm trong báo cáo lãi lỗ' as muc, (select round(chua_gan, 2)::text from usd) as ket_qua
union all select 2, 'Chi phí Facebook tháng này ĐÃ vào báo cáo (USD)', (select coalesce(round(sum(usd), 2), 0)::text from public.ad_spend where channel_id = 'fb' and day >= date_trunc('month', current_date)::date)
union all select 3, 'Số chiến dịch chưa gán (trên 1000 thì danh sách trên web bị cắt)', (select count(distinct campaign_id)::text from un)
union all select 4, 'Số mã hàng bán 30 ngày (trên 1000 thì bảng tự khớp giá vốn bị cắt)', (select count(distinct code)::text from public.product_daily where day >= current_date - 30)
union all select 5, 'Số dòng khớp mã giá vốn khai tay (trên 1000 thì bị cắt)', (select count(*)::text from public.product_alias)
union all select 6, 'Shop đồng bộ POS lỗi, hoặc quá 5 tiếng chưa xong',
  (select count(*)::text || coalesce(': ' || string_agg(name || ' (' || coalesce(last_sync_status, '?') || ')', ', '), '') from public.pos_shops
    where active and api_key_secret_id is not null and (last_sync_status = 'error' or last_synced_at is null or last_synced_at < now() - interval '5 hours'))
union all select 7, 'Ngày chưa tổng hợp (đơn / sản phẩm / kho)', (select count(*)::text from public.order_daily_dirty) || ' / ' || (select count(*)::text from public.product_daily_dirty) || ' / ' || (select count(*)::text from public.stock_ship_dirty)
union all select 8, 'Tồn kho cách nhanh đang bật', (select ok::text from public.stock_fast where id = 1)
union all select 9, 'Dung lượng database', pg_size_pretty(pg_database_size(current_database()))
union all select 10, 'Dung lượng bảng đơn (gồm bản gốc POS)', pg_size_pretty(pg_total_relation_size('public.orders'))
order by stt;
