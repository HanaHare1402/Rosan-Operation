-- Tỷ giá lấy tự động từ một quỹ (VD tỷ giá PHP lấy từ quỹ "J&T - Phi").
--   * fx_currencies.src_fund: quỹ dùng làm nguồn tỷ giá của loại tiền đó (trống = nhập tay / Vietcombank như cũ).
--   * Tỷ giá một ngày = tổng số VNĐ ÷ tổng số nguyên tệ của các khoản THU của quỹ đó trong ngày (bình quân theo số tiền;
--     không tính khoản chi, chuyển quỹ),
--     làm tròn 2 chữ số. Ngày quỹ không có giao dịch thì để trống (kế toán nhập / "Điền ngày còn trống").
--   * Tự cập nhật mỗi khi thêm / sửa / xoá giao dịch của quỹ đó trên trang Dòng tiền (kể cả nhập file).
--   * Không ghi đè: ô kế toán đã nhập tay, tháng đã chốt, ngày chưa tới.
--     Ô tự động được đánh dấu bằng ghi chú bắt đầu "Tự động – quỹ".
-- Chạy sau 20261215000000_fx_rates.sql và 20261211000000_cash_flow.sql. Chạy lại nhiều lần không lỗi.

begin;

alter table public.fx_currencies add column if not exists src_fund text references public.cash_funds (id) on delete set null;

-- Tính lại tỷ giá các ngày p_days của loại tiền p_cur từ quỹ nguồn. Trả số ô đã ghi / xoá.
create or replace function public.fx_fund_refresh(p_cur text, p_days date[]) returns int
language plpgsql security definer set search_path = public as $$
declare fid text; fname text; d date; r numeric; cur_note text; had boolean; n int := 0;
  tday date := (now() at time zone 'Asia/Ho_Chi_Minh')::date;
begin
  select c.src_fund, f.name into fid, fname from public.fx_currencies c join public.cash_funds f on f.id = c.src_fund where c.code = p_cur;
  if fid is null then return 0; end if;
  foreach d in array coalesce(p_days, '{}'::date[]) loop
    continue when d is null or d > tday;
    continue when exists (select 1 from public.fx_month_close m where m.month = date_trunc('month', d)::date and m.currency = p_cur);
    select note into cur_note from public.fx_daily where day = d and currency = p_cur;
    had := found;
    continue when had and coalesce(cur_note, '') not like 'Tự động – quỹ%';   -- ô nhập tay: giữ nguyên
    select round(sum(t.vnd) / nullif(sum(abs(t.amount)), 0), 2) into r
      from public.cash_txns t join public.cash_funds f on f.id = t.fund_id
     where t.fund_id = fid and t.kind = 'thu' and t.day = d and t.amount is not null and t.amount <> 0 and t.vnd > 0
       and upper(t.currency) = upper(f.currency);
    if r is null or r <= 0 then
      if had then delete from public.fx_daily where day = d and currency = p_cur; n := n + 1; end if;
    else
      insert into public.fx_daily (day, currency, rate, note) values (d, p_cur, r, 'Tự động – quỹ ' || fname)
      on conflict (day, currency) do update set rate = excluded.rate, note = excluded.note
        where fx_daily.rate is distinct from excluded.rate or fx_daily.note is distinct from excluded.note;
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;
revoke all on function public.fx_fund_refresh(text, date[]) from public, anon, authenticated;

-- Giao dịch của quỹ nguồn thay đổi → tính lại tỷ giá các ngày bị ảnh hưởng. Lỗi ở đây không chặn việc ghi sổ.
create or replace function public.fx_fund_on_cash() returns trigger
language plpgsql security definer set search_path = public as $$
declare c record; ds date[];
begin
  for c in select code, src_fund from public.fx_currencies where src_fund is not null loop
    if tg_op = 'INSERT' then
      select array_agg(distinct day) into ds from new_rows where fund_id = c.src_fund;
    elsif tg_op = 'DELETE' then
      select array_agg(distinct day) into ds from old_rows where fund_id = c.src_fund;
    else
      select array_agg(distinct day) into ds from (select day from new_rows where fund_id = c.src_fund
                                                   union select day from old_rows where fund_id = c.src_fund) x;
    end if;
    if ds is not null then
      begin perform public.fx_fund_refresh(c.code, ds);
      exception when others then raise warning 'Không cập nhật được tỷ giá % từ quỹ: %', c.code, sqlerrm; end;
    end if;
  end loop;
  return null;
end $$;
drop trigger if exists fx_fund_ins on public.cash_txns;
drop trigger if exists fx_fund_upd on public.cash_txns;
drop trigger if exists fx_fund_del on public.cash_txns;
create trigger fx_fund_ins after insert on public.cash_txns referencing new table as new_rows for each statement execute function public.fx_fund_on_cash();
create trigger fx_fund_upd after update on public.cash_txns referencing old table as old_rows new table as new_rows for each statement execute function public.fx_fund_on_cash();
create trigger fx_fund_del after delete on public.cash_txns referencing old table as old_rows for each statement execute function public.fx_fund_on_cash();

-- Chọn quỹ nguồn cho một loại tiền (null = bỏ) rồi lấy tỷ giá mọi ngày quỹ đó có giao dịch, trừ tháng đã chốt.
-- Bỏ quỹ nguồn thì xoá các ô tự động của tháng chưa chốt (ô nhập tay giữ nguyên). Trả số ô đã ghi / xoá.
create or replace function public.fx_fund_set(p_cur text, p_fund text) returns int
language plpgsql security definer set search_path = public as $$
declare ds date[]; n int;
begin
  if not public.fx_can_edit() then raise exception 'Chỉ kế toán hoặc admin được đổi nguồn tỷ giá.'; end if;
  update public.fx_currencies set src_fund = nullif(p_fund, '') where code = p_cur;
  if not found then raise exception 'Chưa có loại tiền %.', p_cur; end if;
  if nullif(p_fund, '') is null then
    delete from public.fx_daily x where x.currency = p_cur and x.note like 'Tự động – quỹ%'
      and not exists (select 1 from public.fx_month_close m where m.month = date_trunc('month', x.day)::date and m.currency = p_cur);
    get diagnostics n = row_count; return n;
  end if;
  select array_agg(distinct d) into ds from (
    select t.day as d from public.cash_txns t where t.fund_id = p_fund
    union select x.day from public.fx_daily x where x.currency = p_cur and x.note like 'Tự động – quỹ%') z;
  return public.fx_fund_refresh(p_cur, ds);
end $$;
revoke all on function public.fx_fund_set(text, text) from public, anon;
grant execute on function public.fx_fund_set(text, text) to authenticated;

commit;
notify pgrst, 'reload schema';
