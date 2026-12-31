-- Mở Báo cáo tài sản cho admin (chủ sở hữu): xem, nhập số, khoá tháng, không cần có tên trong bảng nào.
--   * Chỉ thay hàm kiểm tra quyền asset_me. Quyền của người khác giữ nguyên; không đụng tới số liệu nào.
--   * Chạy lại nhiều lần không lỗi. Cần đã chạy 20270101000000_bao_cao_tai_san.sql trước.
begin;
do $$ begin
  if to_regclass('public.asset_users') is null or to_regclass('public.asset_roles') is null then
    raise exception 'Chưa có phần Báo cáo tài sản. Chạy file 20270101000000_bao_cao_tai_san.sql trước, rồi chạy lại file này.';
  end if;
end $$;
create or replace function public.asset_me() returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('see', count(*) > 0, 'edit', coalesce(bool_or(x.can_edit), false))
  from public.profiles p cross join lateral (
    select a.can_edit from public.asset_users a where a.user_id = p.id
    union all select r.can_edit from public.asset_roles r where r.role = p.role::text
    union all select true where p.role::text = 'admin') x   -- admin là chủ sở hữu: luôn đủ quyền, không phụ thuộc hai bảng trên
  where p.id = auth.uid() and p.role is not null
$$;
revoke all on function public.asset_me() from public, anon;
grant execute on function public.asset_me() to authenticated;
commit;
notify pgrst, 'reload schema';
-- Kết quả: danh sách tài khoản xem được báo cáo; phải thấy đủ các tài khoản admin.
select p.email as tai_khoan, p.role::text as vai_tro, 'Xem, nhập số, khoá tháng' as quyen_bao_cao_tai_san
from public.profiles p where p.role::text = 'admin' or exists (select 1 from public.asset_roles r where r.role = p.role::text and r.can_edit)
union select p.email, p.role::text, case when a.can_edit then 'Xem, nhập số, khoá tháng' else 'Chỉ xem' end
from public.asset_users a join public.profiles p on p.id = a.user_id where p.role::text is distinct from 'admin' order by 2, 1;
