-- Sổ chi tiết vật tư hàng hoá (giống MISA) cho báo cáo Nhập xuất tồn.
-- stock_ledger(kho, từ ngày, tới ngày): từng dòng phát sinh của từng mã trong [p_from, p_to):
--   * phiếu kho (nhập, chuyển đến / đi, điều chỉnh kiểm kho): mỗi phiếu một dòng;
--   * đơn POS gửi đi / hoàn về: gom theo ngày (một dòng mỗi ngày, kèm số đơn) để sổ không quá dài.
-- stock_ledger_orders(kho, mã, ngày, loại): danh sách đơn POS của một dòng gom (bấm "n đơn" trên web).
-- Cùng cách tính với stock_flow() nên cộng các dòng ra đúng số của bảng Tổng hợp tồn kho.
-- Chạy sau 20261210020000_stock_flow.sql. Chạy lại nhiều lần không lỗi.

create or replace function public.stock_ledger(p_wh text, p_from date, p_to date) returns jsonb
language sql stable security definer set search_path = public as $$
  with w as (
    select w.id, w.ret_from, array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
    from public.warehouses w where w.id = p_wh
      and (select public.my_role())::text in ('admin', 'lanh_dao', 'quan_ly', 'ke_toan')
  ),
  mv as (
    select m.product_key as pk, m.code, m.name, m.day,
           case when m.kind = 'dieu_chinh' then case when m.qty >= 0 then 'dc_cong' else 'dc_tru' end else m.kind end as kind,
           abs(m.qty) as qty, 1 as n, m.id, m.note, m.created_by_name as by,
           (select w2.name from public.stock_moves m2 join public.warehouses w2 on w2.id = m2.wh_id
             where m.transfer_id is not null and m2.transfer_id = m.transfer_id and m2.id <> m.id limit 1) as other
    from public.stock_moves m join w on w.id = m.wh_id
    where m.day >= p_from and m.day < p_to and m.qty <> 0
  ),
  li as (
    select lower(btrim(p.code)) as pk, p.code as code,
           case when lower(btrim(p.code)) = lower(btrim(i->>'code')) then i->>'name' end as name,
           o.shop_id || ':' || o.pos_order_id as oid,
           coalesce((i->>'quantity')::numeric, 1) * p.qty as q,
           p.qty * case when o.status = 5 then coalesce(nullif((i->>'ret')::numeric, 0), coalesce((i->>'quantity')::numeric, 1))
                when o.status = 15 then coalesce((i->>'ret')::numeric, 0) else 0 end as rq,
           (o.shipped_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date as sd,
           (o.returned_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date as rd
    from public.orders o
    join w on lower(btrim(o.warehouse)) = any(w.names)
    left join public.markets mk on mk.id = o.market_id
    cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
    cross join lateral public.stock_parts(i->>'code') p
    where ((o.shipped_at >= p_from::timestamp - interval '1 day' and o.shipped_at < p_to::timestamp + interval '1 day')
        or (o.returned_at >= p_from::timestamp - interval '1 day' and o.returned_at < p_to::timestamp + interval '1 day'))
      and o.status in (2,3,4,5,15,16) and coalesce(btrim(i->>'code'), '') <> ''
  ),
  s as (
    select pk, max(code) as code, max(name) as name, sd as day, 'ban' as kind, sum(q) as qty, count(distinct oid) as n
    from li where sd >= p_from and sd < p_to group by pk, sd
    union all
    select pk, max(code), max(name), rd, 'hoan', sum(rq), count(distinct oid) filter (where rq <> 0)
    from li where rq <> 0 and rd >= greatest(p_from, coalesce((select ret_from from w), p_from)) and rd < p_to group by pk, rd
  )
  select coalesce(jsonb_agg(x order by x->>'day'), '[]'::jsonb) from (
    select jsonb_build_object('pk', pk, 'code', code, 'name', name, 'day', day, 'kind', kind, 'qty', qty, 'n', n,
                              'id', id, 'note', note, 'by', by, 'other', other) as x from mv
    union all
    select jsonb_build_object('pk', pk, 'code', code, 'name', name, 'day', day, 'kind', kind, 'qty', qty, 'n', n) from s where qty <> 0
  ) t
$$;
revoke all on function public.stock_ledger(text, date, date) from public, anon;
grant execute on function public.stock_ledger(text, date, date) to authenticated;

-- Đơn POS của một dòng gom trong sổ: p_kind = 'ban' (gửi đi trong ngày) hoặc 'hoan' (bấm hoàn trong ngày).
create or replace function public.stock_ledger_orders(p_wh text, p_pk text, p_day date, p_kind text) returns jsonb
language sql stable security definer set search_path = public as $$
  with w as (
    select w.id, w.ret_from, array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
    from public.warehouses w where w.id = p_wh
      and (select public.my_role())::text in ('admin', 'lanh_dao', 'quan_ly', 'ke_toan')
  ),
  li as (
    select o.pos_order_id as id, o.tracking, o.status,
           coalesce((i->>'quantity')::numeric, 1) * p.qty as q,
           p.qty * case when o.status = 5 then coalesce(nullif((i->>'ret')::numeric, 0), coalesce((i->>'quantity')::numeric, 1))
                when o.status = 15 then coalesce((i->>'ret')::numeric, 0) else 0 end as rq,
           (o.shipped_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date as sd,
           (o.returned_at at time zone coalesce(mk.timezone, 'Asia/Ho_Chi_Minh'))::date as rd
    from public.orders o
    join w on lower(btrim(o.warehouse)) = any(w.names)
    left join public.markets mk on mk.id = o.market_id
    cross join lateral jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
    cross join lateral public.stock_parts(i->>'code') p
    where lower(btrim(p.code)) = lower(btrim(p_pk))
      and o.status in (2,3,4,5,15,16) and coalesce(btrim(i->>'code'), '') <> ''
      and case when p_kind = 'hoan'
               then o.returned_at >= p_day::timestamp - interval '1 day' and o.returned_at < p_day::timestamp + interval '2 day'
               else o.shipped_at >= p_day::timestamp - interval '1 day' and o.shipped_at < p_day::timestamp + interval '2 day' end
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'tracking', tracking, 'status', status, 'qty', qty) order by id), '[]'::jsonb) from (
    select id, max(tracking) as tracking, max(status) as status, sum(case when p_kind = 'hoan' then rq else q end) as qty
    from li
    where case when p_kind = 'hoan' then rd = p_day and rq <> 0 and rd >= coalesce((select ret_from from w), rd) else sd = p_day end
    group by id
  ) t
$$;
revoke all on function public.stock_ledger_orders(text, text, date, text) from public, anon;
grant execute on function public.stock_ledger_orders(text, text, date, text) to authenticated;
