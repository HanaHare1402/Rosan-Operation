-- Đối soát COD: tài khoản kế toán viên đã được cấp toàn quyền (bảng cod_full_users) xem được đơn của mọi team ở riêng màn này.
--   * Trước đây kế toán viên không có phạm vi xem đơn nào nên màn Đối soát COD mở ra mà trống.
--   * Kế toán viên chưa được cấp, các vai trò khác và mọi màn khác giữ nguyên. Chạy lại nhiều lần không lỗi.
begin;
do $$ declare src text; a text := 'from public.my_scope() z;'; begin
  if to_regprocedure('public.cod_full()') is null then raise exception 'Chạy file 20261231020000_doi_soat_toan_quyen.sql trước rồi chạy lại file này.'; end if;
  if to_regprocedure('public.cod_recon_fast(date,date,text)') is null then raise exception 'Chạy file 20261229050000_doi_soat_cod_bang_gon.sql trước rồi chạy lại file này.'; end if;
  src := pg_get_functiondef('public.cod_recon_fast(date,date,text)'::regprocedure);
  if position('public.cod_full()' in src) = 0 then
    if (length(src) - length(replace(src, a, ''))) / length(a) <> 1 then raise exception 'Hàm đối soát khác bản đã biết, dừng lại, không sửa gì.'; end if;
    execute replace(src, a, a || E'\n  if (select public.cod_full()) then v_scope := ''all''; end if;');
  end if;
end $$;
commit;
select 'Đã mở xem đơn ở Đối soát COD cho tài khoản được cấp toàn quyền' as ket_qua, count(*) as so_tai_khoan_duoc_cap
from public.cod_full_users u join public.profiles p on p.id = u.user_id where p.role::text = 'ke_toan_vien';
