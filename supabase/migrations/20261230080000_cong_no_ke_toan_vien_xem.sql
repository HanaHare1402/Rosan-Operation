-- Kế toán viên xem được toàn bộ báo cáo Công nợ bán hàng: số J&T - Phi tự tính (cả tháng chưa chốt), hàng đang giao, hàng đang hoàn.
--   * Chỉ thêm quyền XEM. Chốt / mở chốt vẫn chỉ kế toán và admin; quyền nhập, sửa, xoá giữ nguyên như trước.
--   * Cước: thêm hàm chỉ trả TỔNG cước của J&T - Phi, không có chi tiết theo nhân sự / sản phẩm. Báo cáo KQKD vẫn chặn kế toán viên.
--   * Chạy sau 20261230020000, 20261230050000, 20261230060000. Chạy lại nhiều lần không lỗi.
begin;
do $$ declare s text; d text; a text := 'public.has_role(''admin'', ''lanh_dao'', ''ke_toan'')'; begin
  foreach s in array array['cong_no_auto_v2(text,date,date)|20261230020000_cong_no_ban_phi_vc.sql', 'cong_no_dang_giao()|20261230050000_cong_no_hang_dang_giao.sql', 'cong_no_dang_giao_don(text,text,integer,integer)|20261230050000_cong_no_hang_dang_giao.sql',
    'cong_no_dang_hoan()|20261230060000_cong_no_hang_dang_hoan.sql', 'cong_no_dang_hoan_don(text,text,integer,integer)|20261230060000_cong_no_hang_dang_hoan.sql'] loop
    if to_regprocedure('public.' || split_part(s, '|', 1)) is null then raise exception 'Hãy chạy file % trước, rồi chạy lại file này. Chưa thay đổi gì.', split_part(s, '|', 2); end if;
    d := pg_get_functiondef(to_regprocedure('public.' || split_part(s, '|', 1)));
    if strpos(d, a) > 0 then execute replace(d, a, 'public.has_role(''admin'', ''lanh_dao'', ''ke_toan'', ''ke_toan_vien'')');
    elsif strpos(d, 'public.has_role(''admin'', ''lanh_dao'', ''ke_toan'', ''ke_toan_vien'')') = 0 then raise exception 'Hàm % khác bản đã biết. Chưa thay đổi gì, gửi thông báo này cho người hỗ trợ.', split_part(s, '|', 1); end if;
  end loop;
end $$;

-- Tổng cước J&T - Phi theo ngày tạo đơn (p_to không gồm): cùng cách cộng dòng 1 của KQKD, thị trường Philippines, kênh Facebook + Mess.
create or replace function public.cong_no_cuoc(p_from date, p_to date) returns table (fee numeric, n_fee bigint, miss bigint)
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce(sum(sf.fee * coalesce(m.rate_vnd, 1)), 0), count(*) filter (where sf.tracking is not null), count(*) filter (where sf.tracking is null)
  from public.orders o left join public.markets m on m.id = o.market_id left join public.ship_fees sf on sf.tracking = upper(btrim(o.tracking))
  where (select public.has_role('admin', 'lanh_dao', 'ke_toan', 'ke_toan_vien')) and p_to <= p_from + 31
    and o.local_day >= p_from and o.local_day < p_to and coalesce(o.status, 0) in (2, 3, 4, 5, 15, 16) and o.market_id = 'ph' and (o.channel_id = 'fb' or o.channel_id is null) $$;
revoke all on function public.cong_no_cuoc(date, date) from public, anon;
grant execute on function public.cong_no_cuoc(date, date) to authenticated;
commit;
notify pgrst, 'reload schema';
select 'Kế toán viên đã xem được toàn bộ báo cáo Công nợ' as ket_qua;
