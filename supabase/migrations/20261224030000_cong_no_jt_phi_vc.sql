-- Công nợ J&T - Phi: thêm cột "Chi phí vận chuyển phải trả J&T" (J&T trừ vào tiền COD).
-- Chạy SAU 20261224020000_cong_no_jt_kenh.sql. Chạy lại nhiều lần không lỗi.
--
-- Chi phí vận chuyển = dòng 1 + 3 của báo cáo KQKD (lọc kênh "Facebook, Mess"), cùng cách tính (chủ dự án chốt 21/12/2026):
--   1. Chi phí vận chuyển: cước thật theo file của hãng (bảng ship_fees) của các đơn ĐÃ GỬI (tạo trong tháng); đơn chưa có
--      trong file tạm tính bằng cước trung bình của các đơn đã có. Tháng chưa có file cước nào: số đơn đã gửi × mức cước / đơn
--      trong Thông số KPI (mặc định 60 ₱). Tiền ₱ × tỷ giá thị trường.
--   3. Phí dịch vụ vận chuyển = 1,12% doanh thu đơn đã giao (1% + VAT 12%).
--   (Phí dịch vụ NEMI KHÔNG tính vào chi phí vận chuyển; cột nemi chỉ để tham khảo.)
-- Cuối kỳ = Đầu kỳ + Phải thu − Đã trả − Chi phí vận chuyển.
-- Đối tác nhập tay cũng có ô này (chi phí đối tác trừ vào công nợ), mặc định 0.

begin;

alter table public.cong_no add column if not exists ps_vc numeric not null default 0;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'cong_no_ps_vc_check') then
    alter table public.cong_no add constraint cong_no_ps_vc_check check (ps_vc >= 0);
  end if;
end $$;

-- Lịch sử: ghi thêm ô chi phí.
create or replace function public.cong_no_log_trg() returns trigger
language plpgsql security definer set search_path = public as $$
declare o jsonb := '{}'::jsonb; n jsonb := '{}'::jsonb; k text;
  a jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end; b jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  who text := coalesce((select coalesce(nullif(p.full_name, ''), p.email) from public.profiles p where p.id = auth.uid()), 'Hệ thống');
begin
  foreach k in array array['dau_ky', 'ps_no', 'ps_co', 'ps_vc', 'note', 'locked'] loop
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

-- Số tự tính: thêm chi phí vận chuyển (đổi cột trả về nên phải tạo lại hàm).
drop function if exists public.cong_no_auto_range(text, date, date);
create function public.cong_no_auto_range(p_partner text, p_from date, p_to date)
returns table (month date, ps_no numeric, ps_co numeric, ps_vc numeric, php numeric, rate numeric, rate_closed boolean, n_don bigint, n_txn bigint,
               ship numeric, dvvc numeric, nemi numeric, n_gui bigint, n_cuoc bigint, ship_uoc boolean)
language sql stable security definer set search_path = public set jit = off as $$
  with ok as (select (select public.has_role('admin', 'lanh_dao', 'ke_toan')) as v),
  mm as (
    select g::date as m from ok, generate_series(date_trunc('month', p_from)::date, (date_trunc('month', p_to) - interval '1 day')::date, interval '1 month') g
    where ok.v and p_partner = 'jt-phi' and p_to > p_from and p_to <= p_from + 1200
  ),
  rng as (select min(m) as a, (max(m) + interval '1 month')::date as b from mm),
  rev as (   -- doanh thu đơn đã giao ("Facebook, Mess" như bộ lọc KQKD: Mess = đơn chưa gắn kênh)
    select date_trunc('month', f.day)::date as m, sum(f.rev) as php, sum(f.n)::bigint as n
    from public.order_facts((select a from rng), (select b from rng)) f
    where f.market_id = 'ph' and (f.channel_id = 'fb' or f.channel_id is null) and f.status in (3, 16)
    group by 1
  ),
  gui as (   -- đơn đã gửi + cước thật theo file của hãng (như ship_real_report)
    select date_trunc('month', o.local_day)::date as m, count(*)::bigint as n, count(sf.tracking)::bigint as n_cuoc, coalesce(sum(sf.fee), 0) as fee
    from public.orders o
    left join public.ship_fees sf on sf.tracking = upper(btrim(o.tracking))
    where o.local_day >= (select a from rng) and o.local_day < (select b from rng)
      and o.market_id = 'ph' and (o.channel_id = 'fb' or o.channel_id is null) and coalesce(o.status, 0) in (2, 3, 4, 5, 15, 16)
    group by 1
  ),
  cod as (
    select date_trunc('month', t.day)::date as m, sum(t.vnd) as vnd, count(*)::bigint as n
    from public.cash_txns t join public.cash_funds fu on fu.id = t.fund_id
    where t.kind = 'thu' and t.day >= (select a from rng) and t.day < (select b from rng)
      and normalize(lower(btrim(fu.name)), NFC) = normalize('j&t - phi', NFC)
      and normalize(lower(btrim(t.cat)), NFC) = normalize('thu tiền cod từ j&t', NFC)
    group by 1
  ),
  x as (
    select mm.m, coalesce((select k.rate_vnd from public.markets k where k.id = 'ph'), 1) as rate,
           coalesce((select s.ship_local from public.kpi_settings s where s.month <= mm.m order by s.month desc limit 1), 60) as ship_local,
           coalesce(rev.php, 0) as php, coalesce(rev.n, 0) as n_don, coalesce(cod.vnd, 0) as co, coalesce(cod.n, 0) as n_txn,
           coalesce(gui.n, 0) as n_gui, coalesce(gui.n_cuoc, 0) as n_cuoc, coalesce(gui.fee, 0) as fee
    from mm left join rev on rev.m = mm.m left join cod on cod.m = mm.m left join gui on gui.m = mm.m
  ),
  y as (
    select x.*, round(x.php * x.rate, 2) as no,
           round(case when x.n_cuoc > 0 then x.fee * x.rate + (x.n_gui - x.n_cuoc) * (x.fee * x.rate / x.n_cuoc)   -- có file cước: số thật + đơn thiếu × cước trung bình
                      else x.n_gui * x.rate * x.ship_local end, 2) as ship                                          -- chưa có file: ước tính
    from x
  )
  select y.m, y.no, y.co, y.ship + round(y.no * 1.12 / 100, 2), y.php, round(y.rate, 4), true, y.n_don, y.n_txn,
         y.ship, round(y.no * 1.12 / 100, 2), round(y.no / 100, 2), y.n_gui, y.n_cuoc, y.n_cuoc = 0
  from y order by 1
$$;
revoke all on function public.cong_no_auto_range(text, date, date) from public, anon;
grant execute on function public.cong_no_auto_range(text, date, date) to authenticated;

-- Chốt: lưu thêm chi phí vận chuyển.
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
    insert into public.cong_no (kind, partner, month, ps_no, ps_co, ps_vc, locked, auto)
    values ('ban', p_partner, m, a.ps_no, a.ps_co, a.ps_vc, true,
            jsonb_build_object('php', a.php, 'rate', a.rate, 'n_don', a.n_don, 'n_txn', a.n_txn, 'ship', a.ship, 'dvvc', a.dvvc, 'nemi', a.nemi,
                               'n_gui', a.n_gui, 'n_cuoc', a.n_cuoc, 'ship_uoc', a.ship_uoc))
    on conflict (kind, partner, month) do update set ps_no = excluded.ps_no, ps_co = excluded.ps_co, ps_vc = excluded.ps_vc, locked = true, auto = excluded.auto;
    return jsonb_build_object('locked', true, 'ps_no', a.ps_no, 'ps_co', a.ps_co, 'ps_vc', a.ps_vc);
  end if;
  insert into public.cong_no (kind, partner, month, locked) values ('ban', p_partner, m, true)
  on conflict (kind, partner, month) do update set locked = true;
  return jsonb_build_object('locked', true);
end $$;
revoke all on function public.cong_no_chot(text, date, boolean) from public, anon;
grant execute on function public.cong_no_chot(text, date, boolean) to authenticated;

commit;
notify pgrst, 'reload schema';
