-- Đối soát COD: TẢI NHANH HƠN, kết quả giữ nguyên.
--   * Quyền xem đơn được hỏi một lần cho cả lượt đối soát, thay vì hỏi lại ở từng đơn (phần chậm nhất).
--   * cod_recon_page: trả tổng theo nhóm và trang chi tiết đầu tiên trong một lần ghép (trước đây ghép hai lần).
-- Cần chạy sau 20261223160000_doi_soat_cod.sql. Chạy lại nhiều lần không lỗi. Hàm đang chạy khác bản dự kiến thì dừng, không đổi gì.
begin;
do $$
declare s text; cu text := 'public.can_see(o.project_id, o.team_id, o.staff_id)';
  moi text := $x$coalesce(case (select z.scope from public.my_scope() z)
             when 'all' then true
             when 'project' then array[o.project_id] <@ (select z.project_ids from public.my_scope() z)
             when 'team' then o.team_id = (select z.team_id from public.my_scope() z)
             when 'self' then o.staff_id = (select z.staff_id from public.my_scope() z)
             else false end, false)$x$;
begin
  if to_regprocedure('public.cod_recon_core(date,date,text)') is null then
    raise exception 'Chưa có phần Đối soát COD: chạy file 20261223160000_doi_soat_cod.sql trước.'; end if;
  s := pg_get_functiondef('public.cod_recon_core(date,date,text)'::regprocedure);
  if position('public.my_scope()' in s) = 0 then
    if length(s) - length(replace(s, cu, '')) <> 2 * length(cu) then
      raise exception 'Hàm cod_recon_core khác bản dự kiến nên chưa sửa gì. Gửi thông báo này cho người làm web.'; end if;
    execute replace(s, cu, moi);
  end if;
end $$;

-- Tổng theo nhóm + trang đầu của bảng chi tiết: {sum: [...], rows: [...]}
create or replace function public.cod_recon_page(p_from date, p_to date, p_file text default null, p_kind text default null, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not (select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien')) then raise exception 'Không có quyền xem đối soát'; end if;
  return (
    with c as materialized (select * from public.cod_recon_core(p_from, p_to, p_file)),
    r as (
      select c.*, row_number() over (order by array_position(array['lech', 'sai_tt', 'chua_tra', 'khong_don', 'khop'], c.kind), c.ship_day nulls last, c.paid_on, c.tracking) as stt
      from c where p_kind is null or c.kind = p_kind
      order by stt limit least(greatest(coalesce(p_limit, 50), 1), 5000)
    )
    select jsonb_build_object(
      'sum', (select coalesce(jsonb_agg(jsonb_build_object('kind', g.kind, 'n', g.n, 'order_cod', g.oc, 'jt_cod', g.jc)), '[]'::jsonb)
              from (select c.kind, count(*) as n, coalesce(sum(c.order_cod), 0) as oc, coalesce(sum(c.jt_cod), 0) as jc from c group by 1) g),
      'rows', (select coalesce(jsonb_agg(to_jsonb(r) - 'stt' order by r.stt), '[]'::jsonb) from r)));
end $$;
revoke all on function public.cod_recon_page(date, date, text, text, int) from public, anon;
grant execute on function public.cod_recon_page(date, date, text, text, int) to authenticated;
commit;
notify pgrst, 'reload schema';
select 'Đối soát COD đã chuyển sang cách tải nhanh' as ket_qua;
