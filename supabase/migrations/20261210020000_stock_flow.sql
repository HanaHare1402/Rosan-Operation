-- Báo cáo tổng hợp tồn kho (đầu kỳ – nhập – xuất – cuối kỳ) cho kế toán.
-- stock_flow(kho, từ ngày, tới ngày): phát sinh của từng mã trong [p_from, p_to) (p_to null = tới hiện tại), tách theo loại:
--   nhap (phiếu nhập), chuyen_den, chuyen_di, dc_cong / dc_tru (điều chỉnh, kiểm lẻ), ban (gửi đi), hoan (hoàn về).
-- Trang web gọi theo từng tháng rồi cộng lại (mỗi lệnh phải xong trong ~8 giây), và lùi từ tồn hiện tại để ra đầu kỳ / cuối kỳ.
-- Cùng cách tính với stock_report() / stock_since(). Chạy sau 20261209030000_return_cutoff.sql. Chạy lại nhiều lần không lỗi.

create or replace function public.stock_flow(p_wh text, p_from date, p_to date default null) returns jsonb
language sql stable security definer set search_path = public as $$
  with w as (
    select w.id, w.ret_from, array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
    from public.warehouses w where w.id = p_wh
      and (select public.my_role())::text in ('admin', 'lanh_dao', 'quan_ly', 'ke_toan')
  ),
  m as (
    select m.product_key as pk, max(m.code) as code, max(m.name) as name,
           coalesce(sum(m.qty) filter (where m.kind = 'nhap'), 0) as nhap,
           coalesce(sum(m.qty) filter (where m.kind = 'chuyen_den'), 0) as chuyen_den,
           coalesce(-sum(m.qty) filter (where m.kind = 'chuyen_di'), 0) as chuyen_di,
           coalesce(sum(m.qty) filter (where m.kind = 'dieu_chinh' and m.qty > 0), 0) as dc_cong,
           coalesce(-sum(m.qty) filter (where m.kind = 'dieu_chinh' and m.qty < 0), 0) as dc_tru
    from public.stock_moves m join w on w.id = m.wh_id
    where m.day >= p_from and (p_to is null or m.day < p_to) group by 1
  ),
  li as (
    select lower(btrim(p.code)) as pk, p.code as code,
           case when lower(btrim(p.code)) = lower(btrim(i->>'code')) then i->>'name' end as name,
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
    where ((o.shipped_at >= p_from::timestamp - interval '1 day' and (p_to is null or o.shipped_at < p_to::timestamp + interval '1 day'))
        or (o.returned_at >= p_from::timestamp - interval '1 day' and (p_to is null or o.returned_at < p_to::timestamp + interval '1 day')))
      and o.status in (2,3,4,5,15,16) and coalesce(btrim(i->>'code'), '') <> ''
  ),
  s as (
    select pk, max(code) as code, max(name) as name,
           coalesce(sum(q) filter (where sd >= p_from and (p_to is null or sd < p_to)), 0) as ban,
           coalesce(sum(rq) filter (where rd >= greatest(p_from, coalesce((select ret_from from w), p_from)) and (p_to is null or rd < p_to)), 0) as hoan
    from li group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object('product_key', coalesce(m.pk, s.pk), 'code', coalesce(m.code, s.code), 'name', coalesce(m.name, s.name),
           'nhap', coalesce(m.nhap, 0), 'chuyen_den', coalesce(m.chuyen_den, 0), 'chuyen_di', coalesce(m.chuyen_di, 0),
           'dc_cong', coalesce(m.dc_cong, 0), 'dc_tru', coalesce(m.dc_tru, 0), 'ban', coalesce(s.ban, 0), 'hoan', coalesce(s.hoan, 0))), '[]'::jsonb)
  from m full join s on s.pk = m.pk
$$;
revoke all on function public.stock_flow(text, date, date) from public, anon;
grant execute on function public.stock_flow(text, date, date) to authenticated;
