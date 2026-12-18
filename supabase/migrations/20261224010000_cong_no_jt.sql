-- Công nợ J&T - Phi tự tính + Chốt tháng. Chạy SAU 20261224000000_cong_no.sql. Chạy lại nhiều lần không lỗi.
--
-- Công thức (chủ dự án chốt ngày 18/12/2026):
--   * Phải thu trong kỳ (phát sinh Nợ) = doanh thu đơn đã giao (trạng thái Đã giao / Đã đối soát — giống dòng
--     "I. Doanh thu (đơn đã giao)" của báo cáo KQKD), đơn TẠO trong tháng, thị trường Philippines, kênh Facebook/Mess,
--     mọi dự án. Tiền Peso đổi ra VNĐ theo tỷ giá PHP bình quân tháng ở trang Tỷ giá (đã chốt); tháng chưa chốt tỷ giá
--     thì tạm tính = trung bình các ngày đã nhập (không có ngày nào thì tỷ giá của thị trường).
--   * Đã trả trong kỳ (phát sinh Có) = tổng giao dịch Thu, hạng mục "Thu tiền COD từ J&T", quỹ "J&T - Phi" trên sổ thu chi,
--     theo ngày giao dịch trong tháng (số VNĐ đã quy đổi trên sổ).
--   * Chốt tháng (admin, kế toán): lưu cố định 2 số trên vào bảng cong_no; sau đó đơn đổi trạng thái hay sổ thu chi sửa
--     cũng không làm số tháng đã chốt thay đổi. Chỉ chốt được khi tỷ giá PHP tháng đó đã chốt. Mở chốt được.
--   * Tháng đã chốt: kế toán viên không sửa được (database chặn); chỉ admin / kế toán sửa hoặc mở chốt.
-- Ai xem được số tự tính: admin, ban lãnh đạo, kế toán (có doanh thu bán hàng). Kế toán viên chỉ thấy số đã chốt.

begin;

alter table public.cong_no add column if not exists locked boolean not null default false;
alter table public.cong_no add column if not exists auto jsonb;   -- lúc chốt: { php, rate, n_don, n_txn } để đối chiếu

-- Tháng đã chốt / chốt, mở chốt: chỉ admin, kế toán.
create or replace function public.cong_no_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if ((tg_op = 'UPDATE' and (old.locked or new.locked is distinct from old.locked)) or (tg_op = 'INSERT' and new.locked))
     and auth.uid() is not null and not public.has_role('admin', 'ke_toan') then
    raise exception 'Tháng %/% đã chốt: chỉ kế toán hoặc admin được sửa / mở chốt.', to_char(new.month, 'MM'), to_char(new.month, 'YYYY') using errcode = '42501';
  end if;
  new.updated_by := auth.uid();
  new.updated_by_name := coalesce((select coalesce(nullif(p.full_name, ''), p.email) from public.profiles p where p.id = auth.uid()), 'Hệ thống');
  new.updated_at := now();
  return new;
end $$;
revoke all on function public.cong_no_stamp() from public, anon, authenticated;

-- Lịch sử: ghi thêm việc chốt / mở chốt.
create or replace function public.cong_no_log_trg() returns trigger
language plpgsql security definer set search_path = public as $$
declare o jsonb := '{}'::jsonb; n jsonb := '{}'::jsonb; k text;
  a jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end; b jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  who text := coalesce((select coalesce(nullif(p.full_name, ''), p.email) from public.profiles p where p.id = auth.uid()), 'Hệ thống');
begin
  foreach k in array array['dau_ky', 'ps_no', 'ps_co', 'note', 'locked'] loop
    if (a -> k) is distinct from (b -> k) then
      if a is not null then o := o || jsonb_build_object(k, a -> k); end if;
      if b is not null then n := n || jsonb_build_object(k, b -> k); end if;
    end if;
  end loop;
  if tg_op = 'UPDATE' and n = '{}'::jsonb then return null; end if;
  insert into public.cong_no_log (by_name, op, kind, partner, month, old, new)
  values (who, case tg_op when 'INSERT' then 'them' when 'UPDATE' then 'sua' else 'xoa' end,
          coalesce(new.kind, old.kind), coalesce(new.partner, old.partner), coalesce(new.month, old.month),
          nullif(o, '{}'::jsonb), nullif(n, '{}'::jsonb));
  return null;
end $$;
revoke all on function public.cong_no_log_trg() from public, anon, authenticated;

-- Số tự tính theo tháng trong [p_from, p_to). Chỉ J&T - Phi; đối tác khác không trả dòng nào.
create or replace function public.cong_no_auto_range(p_partner text, p_from date, p_to date)
returns table (month date, ps_no numeric, ps_co numeric, php numeric, rate numeric, rate_closed boolean, n_don bigint, n_txn bigint)
language sql stable security definer set search_path = public set jit = off as $$
  with ok as (select (select public.has_role('admin', 'lanh_dao', 'ke_toan')) as v),
  mm as (
    select g::date as m from ok, generate_series(date_trunc('month', p_from)::date, (date_trunc('month', p_to) - interval '1 day')::date, interval '1 month') g
    where ok.v and p_partner = 'jt-phi' and p_to > p_from and p_to <= p_from + 1200
  ),
  rev as (
    select date_trunc('month', f.day)::date as m, sum(f.rev) as php, sum(f.n)::bigint as n
    from public.order_facts((select min(m) from mm), (select (max(m) + interval '1 month')::date from mm)) f
    where f.market_id = 'ph' and f.channel_id = 'fb' and f.status in (3, 16)
    group by 1
  ),
  cod as (
    select date_trunc('month', t.day)::date as m, sum(t.vnd) as vnd, count(*)::bigint as n
    from public.cash_txns t join public.cash_funds fu on fu.id = t.fund_id
    where t.kind = 'thu' and t.day >= (select min(m) from mm) and t.day < (select (max(m) + interval '1 month')::date from mm)
      and normalize(lower(btrim(fu.name)), NFC) = normalize('j&t - phi', NFC)
      and normalize(lower(btrim(t.cat)), NFC) = normalize('thu tiền cod từ j&t', NFC)
    group by 1
  ),
  rt as (
    select mm.m, c.rate as closed_rate,
           (select avg(d.rate) from public.fx_daily d where d.currency = 'PHP' and d.day >= mm.m and d.day < (mm.m + interval '1 month')::date) as avg_rate,
           (select k.rate_vnd from public.markets k where k.id = 'ph') as mk_rate
    from mm left join public.fx_month_close c on c.currency = 'PHP' and c.month = mm.m
  )
  select mm.m, round(coalesce(rev.php, 0) * coalesce(rt.closed_rate, rt.avg_rate, rt.mk_rate, 1), 2), coalesce(cod.vnd, 0),
         coalesce(rev.php, 0), round(coalesce(rt.closed_rate, rt.avg_rate, rt.mk_rate, 1), 4), rt.closed_rate is not null,
         coalesce(rev.n, 0), coalesce(cod.n, 0)
  from mm join rt on rt.m = mm.m left join rev on rev.m = mm.m left join cod on cod.m = mm.m
  order by 1
$$;
revoke all on function public.cong_no_auto_range(text, date, date) from public, anon;
grant execute on function public.cong_no_auto_range(text, date, date) to authenticated;

-- Chốt / mở chốt một tháng.
create or replace function public.cong_no_chot(p_partner text, p_month date, p_lock boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare m date := date_trunc('month', p_month)::date; a record;
begin
  if not public.has_role('admin', 'ke_toan') then raise exception 'Chỉ kế toán hoặc admin được chốt / mở chốt công nợ.' using errcode = '42501'; end if;
  if p_partner !~ '^[a-z0-9-]{1,40}$' then raise exception 'Mã đối tác không hợp lệ.'; end if;
  if not p_lock then
    update public.cong_no set locked = false where kind = 'ban' and partner = p_partner and month = m;
    return jsonb_build_object('locked', false);
  end if;
  if m > date_trunc('month', current_date)::date then raise exception 'Chưa tới tháng %/%, chưa chốt được.', to_char(m, 'MM'), to_char(m, 'YYYY'); end if;
  if p_partner = 'jt-phi' then
    select * into a from public.cong_no_auto_range(p_partner, m, (m + interval '1 month')::date) limit 1;
    if a is null then raise exception 'Không tính được số tự động của tháng này.'; end if;
    if not a.rate_closed then
      raise exception 'Tỷ giá PHP tháng %/% chưa chốt. Vào trang Tỷ giá chốt tỷ giá tháng này trước, rồi chốt công nợ.', to_char(m, 'MM'), to_char(m, 'YYYY');
    end if;
    insert into public.cong_no (kind, partner, month, ps_no, ps_co, locked, auto)
    values ('ban', p_partner, m, a.ps_no, a.ps_co, true, jsonb_build_object('php', a.php, 'rate', a.rate, 'n_don', a.n_don, 'n_txn', a.n_txn))
    on conflict (kind, partner, month) do update set ps_no = excluded.ps_no, ps_co = excluded.ps_co, locked = true, auto = excluded.auto;
    return jsonb_build_object('locked', true, 'ps_no', a.ps_no, 'ps_co', a.ps_co);
  end if;
  -- Đối tác nhập tay: chốt để giữ nguyên số đã nhập.
  insert into public.cong_no (kind, partner, month, locked) values ('ban', p_partner, m, true)
  on conflict (kind, partner, month) do update set locked = true;
  return jsonb_build_object('locked', true);
end $$;
revoke all on function public.cong_no_chot(text, date, boolean) from public, anon;
grant execute on function public.cong_no_chot(text, date, boolean) to authenticated;

commit;
notify pgrst, 'reload schema';
