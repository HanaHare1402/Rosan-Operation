-- So giá vốn đang dùng (bảng purchases: Google Sheet, file tải tay) với đơn giá ở Mua hàng.
-- Chỉ đọc: không đổi giá vốn, đơn hàng hay báo cáo nào. Cách tìm giá giống hàm cost_at (giá lần nhập gần nhất tính đến ngày tạo đơn).
-- Chạy lại nhiều lần không lỗi. Cần chạy trước: 20261226020000 → 20261226050000 (Mua hàng).
create or replace function public.po_cost_compare(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public set jit = off set plan_cache_mode = force_custom_plan as $$
#variable_conflict use_column
begin
  if not coalesce((select public.has_role('admin', 'ke_toan')), false) then raise exception 'Chỉ admin và kế toán xem được phần so giá vốn.'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 92 then raise exception 'Kỳ so sánh phải từ 1 ngày đến 3 tháng.'; end if;
  return (with
  sold as materialized (
    select lower(btrim(f.code)) k, max(f.code) code, coalesce(f.name, '') nm, f.day, sum(f.qty) q, sum(f.cost) c, bool_or(f.ucost is null) miss
    from public.product_facts(p_from, p_to + 1) f where f.status in (3, 16) and coalesce(btrim(f.code), '') <> '' group by 1, 3, 4),
  -- Lô hàng ở Mua hàng. multi: một lần đặt cùng mã nhưng nhiều phần hoặc nhiều cỡ, giá khác nhau.
  wl as materialized (
    select o.id, lower(btrim(o.code)) k, lower(btrim(nullif(i.name_en, ''))) en, lower(btrim(nullif(i.pos_code, ''))) pk, coalesce(o.recv_date, o.order_date) d, o.sell_cost v,
      o.qty, coalesce(o.qty_recv, o.qty) recv, o.total_vnd tot, coalesce(o.refund_cny, 0) * o.rate rf, o.unit, o.sell_unit su, o.set_size ss, o.order_date od, o.attr,
      max(o.unit_cost) over w > min(o.unit_cost) over w * 1.05 multi
    from public.po_orders o left join public.po_items i on i.code = o.code
    where o.status = 'da_ve' and o.sell_cost > 0 window w as (partition by lower(btrim(o.code)), o.order_date)),
  sl as materialized (select p.id, lower(btrim(p.code)) k, lower(btrim(nullif(p.name_en, ''))) en, p.purchase_date d, p.unit_cost_vnd v, p.qty, p.name, p.note from public.purchases p),
  ks0 as (select s.k, s.nm, lower(btrim(coalesce(a.cost_code, s.k))) ck, true sold from (select distinct k, nm from sold) s left join public.product_alias a on a.pos_key = s.k),
  ks as materialized (
    select * from ks0 union all
    select x.k, '', x.k, false from (select k from sl where k <> '' union select k from wl) x where not exists (select 1 from ks0 where ks0.ck = x.k or ks0.k = x.k)),
  sm as materialized (
    select ks.k, ks.nm, ks.sold, l.id, l.k lk, l.d, l.v from ks join sl l on l.k = ks.ck union
    select ks.k, ks.nm, ks.sold, l.id, l.k, l.d, l.v from ks join sl l on l.en = lower(ks.nm) where ks.nm <> '' union
    select ks.k, ks.nm, ks.sold, l.id, l.k, l.d, l.v from ks join sl l on l.en = ks.ck),
  wm as materialized (
    select ks.k, ks.nm, ks.sold, l.id, l.k lk, l.d, l.v, l.multi from ks join wl l on l.k = ks.ck union
    select ks.k, ks.nm, ks.sold, l.id, l.k, l.d, l.v, l.multi from ks join wl l on l.en = lower(ks.nm) where ks.nm <> '' union
    select ks.k, ks.nm, ks.sold, l.id, l.k, l.d, l.v, l.multi from ks join wl l on l.en = ks.ck union
    select ks.k, ks.nm, ks.sold, l.id, l.k, l.d, l.v, l.multi from ks join wl l on l.pk = ks.k),
  used as (select lk from sm where sold union select lk from wm where sold),
  wi as (select wm.*, lead(d) over g nd, row_number() over g = 1 f from wm window g as (partition by k, nm order by d, id)),
  imp as (
    select s.k, max(s.code) code, max(s.nm) nm, sum(s.q) q, sum(s.c) c,
      sum(s.c) filter (where not s.miss and w.id is not null and not w.multi) c0, sum(s.q * w.v) filter (where not s.miss and w.id is not null and not w.multi) c1,
      sum(s.c) filter (where w.id is null) lose, sum(s.q * w.v) filter (where s.miss and w.id is not null and not w.multi) add
    from sold s left join wi w on w.k = s.k and w.nm = s.nm and (w.f or w.d <= s.day) and (w.nd is null or w.nd > s.day) group by 1),
  sp as (select distinct on (k) k, id from sm order by k, (d <= p_to) desc, case when d <= p_to then d end desc, d, id desc),
  wp as (select distinct on (k) k, id from wm order by k, (d <= p_to) desc, case when d <= p_to then d end desc, d, id desc)
  select jsonb_build_object('rows', coalesce(jsonb_agg(jsonb_build_object(
    'code', coalesce(m.code, i.code, upper(u.k)), 'name', coalesce(nullif(i.name_vi, ''), nullif(m.nm, ''), s.name, ''), 'sold', m.k is not null, 'q', coalesce(m.q, 0), 'c', coalesce(m.c, 0),
    'c0', coalesce(m.c0, 0), 'c1', coalesce(m.c1, 0), 'lose', coalesce(m.lose, 0), 'add', coalesce(m.add, 0),
    's', case when s.id is not null then jsonb_build_object('v', s.v, 'd', s.d, 'qty', s.qty, 'gs', s.note = 'Google Sheet') end,
    'w', case when w.id is not null then jsonb_build_object('v', w.v, 'd', w.d, 'od', w.od, 'qty', w.qty, 'recv', w.recv, 'tot', w.tot, 'rf', w.rf, 'unit', w.unit, 'su', w.su, 'ss', w.ss, 'multi', w.multi,
      'parts', case when w.multi then (select jsonb_agg(jsonb_build_object('a', x.attr, 'v', x.v, 'qty', x.recv) order by x.id) from wl x where x.k = w.k and x.od = w.od) end) end)), '[]'))
  from (select distinct k, bool_or(sold) over (partition by k) sold from ks) u
  left join imp m on m.k = u.k left join sp on sp.k = u.k left join sl s on s.id = sp.id left join wp on wp.k = u.k left join wl w on w.id = wp.id
  left join public.po_items i on i.code = coalesce((select o.code from public.po_orders o where o.id = w.id), (select x.code from public.po_items x where lower(x.code) = u.k limit 1))
  where u.sold or not exists (select 1 from used where used.lk = u.k));
end $$;
revoke all on function public.po_cost_compare(date, date) from public, anon;
grant execute on function public.po_cost_compare(date, date) to authenticated;
notify pgrst, 'reload schema';
select 'Đã bật phần so giá vốn với Mua hàng. Chưa đổi số liệu nào.' as ket_qua;
