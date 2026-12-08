-- Đơn của 62 ngày gần nhất luôn được đồng bộ (cập nhật trạng thái) và không bị xoá, dù "Khoảng đồng bộ" chọn gì.
--   Trước đây chọn "Tháng hiện tại": sang ngày 1 tháng mới, mốc nhảy lên đầu tháng, đơn tháng trước không còn được
--   cập nhật (đã nhận / hoàn…) nên tỷ lệ hoàn, lợi nhuận gộp tháng trước đứng yên; bật "xoá đơn cũ" thì còn bị xoá.
--   Nay mốc = mốc admin chọn, nhưng không muộn hơn 62 ngày trước (đủ để đơn COD giao / hoàn xong).
--   Hàm đồng bộ POS, xoá đơn cũ, kéo lại đều đọc mốc này nên không phải sửa chỗ khác.
-- Chạy lại nhiều lần không lỗi.

create or replace function public.sync_cutoff(p_shop text) returns timestamptz
language sql stable security definer set search_path = public as $$
  with cfg as (select coalesce((select value from public.app_settings where key = 'sync_range'), '{"mode":"month"}'::jsonb) v),
       tz as (select coalesce((select m.timezone from public.pos_shops s join public.markets m on m.id = s.market_id where s.id = p_shop), 'Asia/Ho_Chi_Minh') z),
       c as (
         select case cfg.v->>'mode'
           when 'months' then (date_trunc('month', now() at time zone tz.z) - make_interval(months => greatest(coalesce((cfg.v->>'n')::int, 1), 1) - 1)) at time zone tz.z
           when 'days' then (date_trunc('day', now() at time zone tz.z) - make_interval(days => greatest(coalesce((cfg.v->>'n')::int, 30), 1) - 1)) at time zone tz.z
           when 'date' then coalesce((cfg.v->>'date')::date::timestamp at time zone tz.z, date_trunc('month', now() at time zone tz.z) at time zone tz.z)
           else date_trunc('month', now() at time zone tz.z) at time zone tz.z
         end as cut, tz.z
         from cfg, tz
       )
  select least(c.cut, (date_trunc('day', now() at time zone c.z) - interval '61 days') at time zone c.z) from c
$$;
grant execute on function public.sync_cutoff(text) to authenticated, service_role;
