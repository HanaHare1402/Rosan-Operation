-- Ảnh sản phẩm lấy từ POS (Pancake) để hiện trên web (Tồn kho…).
--   * product_images: mỗi khoá (mã sản phẩm hoặc tên sản phẩm, viết thường) một đường dẫn ảnh trên POS.
--     Web chỉ lưu đường dẫn, ảnh vẫn nằm trên máy chủ của POS.
--   * Dịch vụ đồng bộ POS (service_role) ghi; mọi tài khoản đăng nhập đọc qua product_images_all().
-- Chạy lại nhiều lần không lỗi.

create table if not exists public.product_images (
  product_key text primary key,
  image_url text not null,
  updated_at timestamptz not null default now()
);

alter table public.product_images enable row level security;
revoke all on public.product_images from anon;
grant select on public.product_images to authenticated;

drop policy if exists product_images_read on public.product_images;
create policy product_images_read on public.product_images for select to authenticated
  using ((select public.my_role()) is not null);

-- Trả về một object { khoá: đường dẫn ảnh } (một lần gọi, không bị giới hạn 1000 dòng).
create or replace function public.product_images_all() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(i.product_key, i.image_url), '{}'::jsonb)
  from public.product_images i
  where (select public.my_role()) is not null
$$;
revoke all on function public.product_images_all() from public, anon;
grant execute on function public.product_images_all() to authenticated;
