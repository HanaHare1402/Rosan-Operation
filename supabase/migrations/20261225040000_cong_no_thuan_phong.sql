-- Công nợ Thuận Phong: "Đã trả trong kỳ" tự lấy từ sổ thu chi = các giao dịch Thu, hạng mục "Thu tiền COD từ Thuận Phong"
-- (quỹ nào cũng được), theo ngày giao dịch trong tháng (chủ dự án chốt 22/12/2026).
-- Phải thu trong kỳ, chi phí, số dư đầu kỳ của Thuận Phong: kế toán vẫn nhập tay.
-- Chốt tháng Thuận Phong: lưu cố định "Đã trả" tự tính; phải thu / chi phí đã nhập tay giữ nguyên.
-- Kế toán viên xem được số tự tính của Thuận Phong (chỉ là số sổ thu chi); của J&T - Phi vẫn chỉ admin, lãnh đạo, kế toán.
-- Chạy SAU 20261224040000_cong_no_jt_bo_nemi.sql. Chạy lại nhiều lần không lỗi.

begin;

create or replace function public.cong_no_auto_range(p_partner text, p_from date, p_to date)
returns table (month date, ps_no numeric, ps_co numeric, ps_vc numeric, php numeric, rate numeric, rate_closed boolean, n_don bigint, n_txn bigint,
               ship numeric, dvvc numeric, nemi numeric, n_gui bigint, n_cuoc bigint, ship_uoc boolean)
language sql stable security definer set search_path = public set jit = off as $$
  -- J&T - Phi có doanh thu bán hàng: admin, lãnh đạo, kế toán. Thuận Phong chỉ có số sổ thu chi: thêm kế toán viên.
  with ok as (select (select public.has_role('admin', 'lanh_dao', 'ke_toan'))
                     or (p_partner = 'thuan-phong' and (select public.has_role('ke_toan_vien'))) as v),
  mm as (
    select g::date as m from ok, generate_series(date_trunc('month', p_from)::date, (date_trunc('month', p_to) - interval '1 day')::date, interval '1 month') g
    where ok.v and p_partner in ('jt-phi', 'thuan-phong') and p_to > p_from and p_to <= p_from + 1200
  ),
  rng as (select min(m) as a, (max(m) + interval '1 month')::date as b from mm),
  rev as (   -- doanh thu đơn đã giao ("Facebook, Mess" như bộ lọc KQKD: Mess = đơn chưa gắn kênh)
    select date_trunc('month', f.day)::date as m, sum(f.rev) as php, sum(f.n)::bigint as n
    from public.order_facts((select a from rng), (select b from rng)) f
    where p_partner = 'jt-phi' and f.market_id = 'ph' and (f.channel_id = 'fb' or f.channel_id is null) and f.status in (3, 16)
    group by 1
  ),
  gui as (   -- đơn đã gửi + cước thật theo file của hãng (như ship_real_report)
    select date_trunc('month', o.local_day)::date as m, count(*)::bigint as n, count(sf.tracking)::bigint as n_cuoc, coalesce(sum(sf.fee), 0) as fee
    from public.orders o
    left join public.ship_fees sf on sf.tracking = upper(btrim(o.tracking))
    where p_partner = 'jt-phi' and o.local_day >= (select a from rng) and o.local_day < (select b from rng)
      and o.market_id = 'ph' and (o.channel_id = 'fb' or o.channel_id is null) and coalesce(o.status, 0) in (2, 3, 4, 5, 15, 16)
    group by 1
  ),
  cod as (
    select date_trunc('month', t.day)::date as m, sum(t.vnd) as vnd, count(*)::bigint as n
    from public.cash_txns t join public.cash_funds fu on fu.id = t.fund_id
    where t.kind = 'thu' and t.day >= (select a from rng) and t.day < (select b from rng)
      and case p_partner
            when 'jt-phi' then normalize(lower(btrim(fu.name)), NFC) = normalize('j&t - phi', NFC)
                               and normalize(lower(btrim(t.cat)), NFC) = normalize('thu tiền cod từ j&t', NFC)
            -- Thuận Phong: hạng mục "Thu tiền COD từ Thuận Phong", quỹ nào cũng được.
            else normalize(lower(btrim(t.cat)), NFC) = normalize('thu tiền cod từ thuận phong', NFC) end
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

-- Chốt: Thuận Phong lưu cố định "Đã trả" tự tính (phải thu, chi phí nhập tay giữ nguyên).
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
  if p_partner = 'thuan-phong' then
    select * into a from public.cong_no_auto_range(p_partner, m, (m + interval '1 month')::date) limit 1;
    if a is null then raise exception 'Không tính được số tự động của tháng này.'; end if;
    insert into public.cong_no (kind, partner, month, ps_co, locked, auto)
    values ('ban', p_partner, m, a.ps_co, true, jsonb_build_object('n_txn', a.n_txn))
    on conflict (kind, partner, month) do update set ps_co = excluded.ps_co, locked = true, auto = excluded.auto;
    return jsonb_build_object('locked', true, 'ps_co', a.ps_co);
  end if;
  insert into public.cong_no (kind, partner, month, locked) values ('ban', p_partner, m, true)
  on conflict (kind, partner, month) do update set locked = true;
  return jsonb_build_object('locked', true);
end $$;
revoke all on function public.cong_no_chot(text, date, boolean) from public, anon;
grant execute on function public.cong_no_chot(text, date, boolean) to authenticated;

commit;
notify pgrst, 'reload schema';
