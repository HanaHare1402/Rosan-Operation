-- Chi phí Facebook vẫn "ghi vào chi phí bị quá giờ" sau 20261225090000: phần dò tên sản phẩm vẫn mở từng dòng hàng
-- của mọi đơn 30 ngày. Đổi sang đọc bảng tổng hợp sản phẩm theo ngày (product_daily: mỗi ngày × mã một dòng, nhỏ hơn
-- rất nhiều) cho 90 ngày gần nhất - cùng tên / mã như trong đơn. Danh mục POS (pos_products) giữ nguyên.
-- Sửa đúng đoạn đó trên bản đang chạy. Chạy sau 20261225090000_fb_ghi_nhanh.sql. Chạy lại nhiều lần không lỗi.

begin;

do $$
declare d text; d2 text; a text; b text;
begin
  d := pg_get_functiondef('public.fb_resolve(date,date)'::regprocedure);
  if position('product_daily' in d) > 0 then raise notice 'fb_resolve đã sửa trước đó - bỏ qua'; return; end if;
  a := $r$      select public.fb_norm(i->>'name') as k, lower(btrim(i->>'name')) as product_key
      from public.orders o cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
      where o.inserted_at >= now() - interval '30 days' and coalesce(btrim(i->>'name'), '') <> ''
        and public.fb_norm(i->>'name') in (select distinct c.k2 from c)
      union
      select public.fb_norm(i->>'code'), lower(btrim(i->>'name'))
      from public.orders o cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
      where o.inserted_at >= now() - interval '30 days' and coalesce(btrim(i->>'name'), '') <> ''
        and public.fb_norm(i->>'code') in (select distinct c.k2 from c)$r$;
  b := $r$      select public.fb_norm(pd.name) as k, lower(btrim(pd.name)) as product_key   -- bảng tổng hợp sản phẩm theo ngày, 90 ngày
      from (select distinct x.name, x.code from public.product_daily x where x.day >= current_date - 90) pd
      where coalesce(btrim(pd.name), '') <> '' and public.fb_norm(pd.name) in (select distinct c.k2 from c)
      union
      select public.fb_norm(pd.code), lower(btrim(pd.name))
      from (select distinct x.name, x.code from public.product_daily x where x.day >= current_date - 90) pd
      where coalesce(btrim(pd.name), '') <> '' and public.fb_norm(pd.code) in (select distinct c.k2 from c)$r$;
  if position(a in d) = 0 then
    raise exception 'Hàm fb_resolve trên database khác bản dự kiến (cần chạy 20261225090000_fb_ghi_nhanh.sql trước) - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
  end if;
  d2 := replace(d, a, b);
  execute d2;
end $$;

commit;
