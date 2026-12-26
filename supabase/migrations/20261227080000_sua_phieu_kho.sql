-- Sửa phiếu kho (nhập kho, chuyển kho, điều chỉnh / kiểm lẻ) ngay trên web: ngày, số lượng, ghi chú. Không phải xoá rồi nhập lại.
--   * stock_move_edits: nhật ký sửa - ai sửa, lúc nào, số cũ, số mới. Chỉ thêm bằng hàm dưới, không ai sửa / xoá được trên web.
--   * stock_move_edit(): ai đang được XOÁ phiếu thì được sửa (admin, quản lý, kế toán, kế toán viên; vai trò Kho chỉ phiếu mình nhập
--     trong 24 giờ). Phiếu lấy từ POS không sửa ở đây. Phiếu chuyển kho sửa cả hai kho cùng lúc.
-- Không đổi cách tính tồn, không đổi số của phiếu nào khi chạy file này. Chạy lại nhiều lần không lỗi.
begin;

create table if not exists public.stock_move_edits (
  id bigint generated always as identity primary key,
  move_id bigint not null,
  transfer_id uuid,
  at timestamptz not null default now(),
  by_id uuid default auth.uid(),
  by_name text,
  old_day date, new_day date,
  old_qty numeric, new_qty numeric,
  old_note text, new_note text
);
create index if not exists stock_move_edits_move on public.stock_move_edits (move_id);
alter table public.stock_move_edits enable row level security;
revoke all on public.stock_move_edits from public, anon, authenticated;
grant select on public.stock_move_edits to authenticated;
drop policy if exists stock_move_edits_read on public.stock_move_edits;
create policy stock_move_edits_read on public.stock_move_edits for select to authenticated
  using ((select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien', 'kho')));

-- p_qty: phiếu nhập / chuyển là số lượng (> 0); phiếu điều chỉnh là chênh lệch (âm = giảm tồn, khác 0).
-- p_old_day, p_old_qty: số người sửa đang nhìn thấy; phiếu vừa bị người khác đổi thì báo để tải lại, không ghi đè.
create or replace function public.stock_move_edit(p_id bigint, p_day date, p_qty numeric, p_note text, p_old_day date, p_old_qty numeric, p_by text default null)
returns void language plpgsql security definer set search_path = public as $$
declare m public.stock_moves; q numeric; nt text := nullif(btrim(p_note), '');
begin
  select * into m from public.stock_moves where id = p_id for update;
  if not found then raise exception 'Phiếu không còn trên web. Tải lại trang để xem danh sách mới.'; end if;
  if not coalesce((select public.has_role('admin', 'quan_ly', 'ke_toan', 'ke_toan_vien')), false)
     and not (coalesce((select public.has_role('kho')), false) and m.created_by = auth.uid() and m.created_at > now() - interval '24 hours') then
    raise exception 'Tài khoản này không được sửa phiếu.' using errcode = '42501';
  end if;
  if m.source_id is not null then raise exception 'Phiếu này lấy từ POS: sửa trên POS, web tự cập nhật theo.'; end if;
  if p_day is null or p_day < date '2020-01-01' or p_day > (now() at time zone 'Asia/Ho_Chi_Minh')::date + 1 then raise exception 'Ngày không hợp lệ.'; end if;
  if p_qty is null or p_qty = 0 or p_qty = 'NaN'::numeric or abs(p_qty) > 1e9 then raise exception 'Số lượng không hợp lệ.'; end if;
  if m.kind <> 'dieu_chinh' and p_qty < 0 then raise exception 'Số lượng phải lớn hơn 0.'; end if;
  q := case when m.kind = 'chuyen_di' then -p_qty else p_qty end;
  if m.day is distinct from p_old_day or m.qty is distinct from p_old_qty then
    raise exception 'Phiếu vừa được người khác sửa. Tải lại trang rồi sửa lại.';
  end if;
  if m.day = p_day and m.qty = q and m.note is not distinct from nt then return; end if;

  if m.transfer_id is not null and m.kind in ('chuyen_di', 'chuyen_den') then
    perform 1 from public.stock_moves where transfer_id = m.transfer_id for update;
    -- Một lần chuyển có thể gồm nhiều sản phẩm: ngày và ghi chú là của cả lần chuyển, số lượng chỉ đổi của sản phẩm này.
    update public.stock_moves set day = p_day, note = nt,
           qty = case when product_key = m.product_key then case when kind = 'chuyen_di' then -abs(p_qty) else abs(p_qty) end else qty end
     where transfer_id = m.transfer_id;
  else
    update public.stock_moves set day = p_day, qty = q, note = nt where id = p_id;
  end if;
  insert into public.stock_move_edits (move_id, transfer_id, by_name, old_day, new_day, old_qty, new_qty, old_note, new_note)
  values (m.id, m.transfer_id, left(p_by, 120), m.day, p_day, m.qty, q, m.note, nt);
end $$;
revoke all on function public.stock_move_edit(bigint, date, numeric, text, date, numeric, text) from public, anon;
grant execute on function public.stock_move_edit(bigint, date, numeric, text, date, numeric, text) to authenticated;

commit;
notify pgrst, 'reload schema';
select 'Đã bật nút Sửa phiếu kho' as ket_qua, (select count(*) from public.stock_moves) as so_phieu, (select count(*) from public.stock_move_edits) as so_lan_sua;
