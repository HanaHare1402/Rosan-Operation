-- Công nợ J&T - Phi: phải thu trong kỳ lấy ĐÚNG như ô "I. Doanh thu (đơn đã giao)" của báo cáo KQKD lọc kênh "Facebook, Mess"
-- (chủ dự án chốt ngày 18/12/2026). Sửa so với 20261224010000_cong_no_jt.sql:
--   * Kênh: Facebook VÀ "Mess" — trên bộ lọc KQKD, "Mess" là các đơn chưa gắn kênh (trước đây bị bỏ sót).
--   * Tỷ giá: tỷ giá của thị trường Philippines (403) như KQKD, thay cho tỷ giá bình quân tháng; chốt tháng không còn
--     phải chờ chốt tỷ giá.
-- Đã trả trong kỳ giữ nguyên (Thu "Thu tiền COD từ J&T" của quỹ J&T - Phi). Tháng đã chốt giữ nguyên số đã chốt;
-- muốn tính lại theo cách mới thì kế toán Mở chốt rồi Chốt lại.
-- Chạy SAU 20261224010000_cong_no_jt.sql. Chạy lại nhiều lần không lỗi.

begin;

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
    where f.market_id = 'ph' and (f.channel_id = 'fb' or f.channel_id is null) and f.status in (3, 16)   -- "Facebook, Mess" như bộ lọc KQKD (Mess = đơn chưa gắn kênh)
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
  rt as (   -- tỷ giá thị trường Philippines (như báo cáo KQKD)
    select mm.m, (select k.rate_vnd from public.markets k where k.id = 'ph') as rate from mm
  )
  select mm.m, round(coalesce(rev.php, 0) * coalesce(rt.rate, 1), 2), coalesce(cod.vnd, 0),
         coalesce(rev.php, 0), round(coalesce(rt.rate, 1), 4), true,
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
