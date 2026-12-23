-- Chi phí Facebook: bước ghi vào chi phí ads (fb_apply) bị quá giờ từ 12/12/2026 ("ghi vào chi phí bị quá giờ") nên lịch
-- tự lấy không lưu được ngày nào. Nguyên nhân: fb_resolve đọc mọi dòng hàng của đơn 90 ngày gần nhất để dò tên sản phẩm.
--   * Dò tên / mã sản phẩm trong đơn 30 ngày gần nhất (thay vì 90) + danh mục sản phẩm POS (pos_products, rất nhẹ).
--     Sửa đúng đoạn đó trên bản đang chạy (không viết lại cả hàm).
--   * Function fb-ads ghi theo từng đợt 3 ngày (sửa ở supabase/functions/fb-ads, tự deploy).
--   * Phần chạy nền (service_role, chỉ Edge Functions dùng) được chạy tới 60 giây mỗi lệnh; người dùng đăng nhập vẫn ~8 giây.
-- Chạy lại nhiều lần không lỗi.

begin;

do $$
declare d text; d2 text;
begin
  d := pg_get_functiondef('public.fb_resolve(date,date)'::regprocedure);
  if position('pos_products' in d) > 0 then raise notice 'fb_resolve đã sửa trước đó - bỏ qua'; return; end if;
  d2 := replace(d, $r$      where o.inserted_at >= now() - interval '90 days' and coalesce(btrim(i->>'name'), '') <> ''
        and public.fb_norm(i->>'name') in (select distinct c.k2 from c)$r$,
  $r$      where o.inserted_at >= now() - interval '30 days' and coalesce(btrim(i->>'name'), '') <> ''
        and public.fb_norm(i->>'name') in (select distinct c.k2 from c)$r$);
  d2 := replace(d2, $r$      where o.inserted_at >= now() - interval '90 days' and coalesce(btrim(i->>'name'), '') <> ''
        and public.fb_norm(i->>'code') in (select distinct c.k2 from c)$r$,
  $r$      where o.inserted_at >= now() - interval '30 days' and coalesce(btrim(i->>'name'), '') <> ''
        and public.fb_norm(i->>'code') in (select distinct c.k2 from c)
      union   -- danh mục sản phẩm POS: tên / mã sản phẩm / mã mẫu mã
      select public.fb_norm(p.name), lower(btrim(p.name)) from public.pos_products p
      where coalesce(btrim(p.name), '') <> '' and public.fb_norm(p.name) in (select distinct c.k2 from c)
      union
      select public.fb_norm(p.code), lower(btrim(p.name)) from public.pos_products p
      where coalesce(btrim(p.name), '') <> '' and public.fb_norm(p.code) in (select distinct c.k2 from c)
      union
      select public.fb_norm(p.vcode), lower(btrim(p.name)) from public.pos_products p
      where coalesce(btrim(p.name), '') <> '' and p.vcode is not null and public.fb_norm(p.vcode) in (select distinct c.k2 from c)$r$);
  if d2 = d or position('30 days' in d2) = 0 or position('pos_products' in d2) = 0 then
    raise exception 'Hàm fb_resolve trên database khác bản dự kiến - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
  end if;
  execute d2;
end $$;

-- Chỉ mục cho phần dò theo danh mục.
create index if not exists pos_products_fbname on public.pos_products (public.fb_norm(name));

do $$ begin
  execute 'alter role service_role set statement_timeout = ''60s''';
exception when others then raise notice 'Không đổi được thời gian chờ của service_role (%), bỏ qua.', sqlerrm;
end $$;

commit;
notify pgrst, 'reload config';
