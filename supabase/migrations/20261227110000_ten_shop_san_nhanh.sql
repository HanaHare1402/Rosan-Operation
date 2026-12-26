-- Chi phí ads: danh sách tên shop sàn (Shopee, TikTok, Lazada) tải nhanh.
-- Trước đây hàm ad_shops đọc mọi đơn 60 ngày của mọi kênh nên dễ quá giờ, ô "Sản phẩm / Shop" không có gợi ý.
-- Nay chỉ đọc đơn của kênh sàn qua chỉ mục. Kết quả giữ nguyên. Không đổi số liệu nào. Chạy lại nhiều lần không lỗi.
set statement_timeout = '5min';
create index if not exists orders_channel_day_page on public.orders (channel_id, local_day) include (page_name);

create or replace function public.ad_shops(p_days int default 60)
returns table (shop text, channel_id text, orders bigint)
language sql stable security definer set search_path = public set jit = off as $$
  select max(btrim(o.page_name)), o.channel_id, count(*)
  from public.orders o
  where o.channel_id = any (array(select c.id from public.channels c where public.is_mkt_channel(c.id)))
    and o.local_day >= current_date - greatest(least(coalesce(p_days, 60), 400), 1)
    and coalesce(btrim(o.page_name), '') <> ''
    and (select public.my_role()) is not null
  group by lower(btrim(o.page_name)), o.channel_id
$$;
revoke all on function public.ad_shops(int) from public, anon;
grant execute on function public.ad_shops(int) to authenticated;
analyze public.orders (channel_id, local_day, page_name);
notify pgrst, 'reload schema';

-- Kết quả: các shop web nhận ra từ đơn 60 ngày gần đây.
select coalesce(c.name, o.channel_id) as kenh, coalesce(nullif(max(btrim(o.page_name)), ''), '(đơn không ghi tên shop)') as ten_shop, count(*) as so_don, max(o.local_day) as don_gan_nhat
from public.orders o left join public.channels c on c.id = o.channel_id
where o.channel_id = any (array(select k.id from public.channels k where public.is_mkt_channel(k.id))) and o.local_day >= current_date - 60
group by 1, o.channel_id, lower(btrim(coalesce(o.page_name, ''))) order by 3 desc limit 100;
