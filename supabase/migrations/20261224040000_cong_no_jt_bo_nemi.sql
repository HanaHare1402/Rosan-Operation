-- Công nợ J&T - Phi: Chi phí vận chuyển = (1) cước vận chuyển theo file của hãng + (3) phí dịch vụ vận chuyển (1% doanh thu + VAT 12%)
-- của báo cáo KQKD — BỎ phí NEMI (chủ dự án chốt 21/12/2026).
-- Chạy SAU 20261224030000_cong_no_jt_phi_vc.sql (file đó cũng đã sửa cùng công thức; chạy file này để chắc chắn). Chạy lại nhiều lần không lỗi.
-- Tháng đã chốt giữ số đã chốt; muốn tính lại theo công thức mới thì kế toán Mở chốt rồi Chốt lại.

begin;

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

commit;
notify pgrst, 'reload schema';
