-- Kiểm lẻ vài mã theo "đầu ngày / cuối ngày": cần biết tồn của một mã TẠI thời điểm đếm, không phải tồn lúc nhập số.
-- stock_since(kho, từ ngày): mỗi mã của kho đó, từ đầu ngày p_from tới giờ đã cộng / trừ bao nhiêu
--   (moves = phiếu nhập, chuyển, điều chỉnh; ban = đơn gửi đi; hoan = hàng hoàn về). Cách tính đơn giống stock_report().
-- Web lấy: tồn đầu ngày p_from = tồn hiện tại − moves + ban − hoan.
-- Chạy sau 20261209010000_merge_codes.sql. Chạy lại nhiều lần không lỗi.

create or replace function public.stock_since(p_wh text, p_from date) returns jsonb
language sql stable security definer set search_path = public as $$
  with w as (
    select w.id, array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
    from public.warehouses w where w.id = p_wh
      and (select public.my_role())::text in ('admin','lanh_dao','quan_ly','ke_toan','kho','truong_team','marketing','truong_rd')
  ),
  m as (
    select m.product_key as pk, sum(m.qty) as moves
    from public.stock_moves m join w on w.id = m.wh_id where m.day >= p_from group by 1
  ),
  li as (
    select lower(btrim(p.code)) as pk,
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
    where (o.shipped_at >= p_from::timestamp - interval '1 day' or o.returned_at >= p_from::timestamp - interval '1 day')
      and o.status in (2,3,4,5,15,16) and coalesce(btrim(i->>'code'), '') <> ''
  ),
  s as (
    select pk, coalesce(sum(q) filter (where sd >= p_from), 0) as ban, coalesce(sum(rq) filter (where rd >= p_from), 0) as hoan
    from li group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object('product_key', coalesce(m.pk, s.pk), 'moves', coalesce(m.moves, 0),
                                               'ban', coalesce(s.ban, 0), 'hoan', coalesce(s.hoan, 0))), '[]'::jsonb)
  from m full join s on s.pk = m.pk
$$;
revoke all on function public.stock_since(text, date) from public, anon;
grant execute on function public.stock_since(text, date) to authenticated;
