-- Mã giảm giá shop chịu của đơn Shopee, theo nhân sự: để hiện thêm ở bảng KPI "Doanh số trước mã giảm giá" và "Mã giảm giá shop chịu".
--   * Chỉ để xem thêm. KHÔNG đổi doanh số, KPI, lợi nhuận, không sửa bảng hay hàm nào đang có.
--   * Phạm vi xem giống bảng KPI: admin và người xem toàn công ty thấy hết, trưởng team thấy team mình, marketing chỉ thấy số của mình.
--   * Trước khi tạo, tự kiểm tra trên đơn thật: giá bán − mã giảm giá phải bằng COD + phí sàn + ví quảng cáo. Không khớp thì dừng, chưa đổi gì.
--   * Chạy lại nhiều lần không lỗi.
begin;
set local lock_timeout = '10s';

do $$
declare n int; ok int; mau text;
begin
  if to_regprocedure('public.shopee_topup(jsonb)') is null then
    raise exception 'Chưa có phần ví quảng cáo Shopee. Chạy file 20261227100000_vi_quang_cao_shopee.sql trước, rồi chạy lại file này.';
  end if;
  with o as (
    select o.pos_order_id, o.discount, o.raw, coalesce(o.cod, 0) + coalesce(o.platform_fee, 0) + coalesce(o.ads_topup_pos, public.shopee_topup(o.raw), 0) as thuan
    from public.orders o
    where o.local_day >= date '2026-12-01' and o.channel_id = 'shopee' and o.discount > 0 and o.status in (2, 3, 4, 5, 15, 16)
    order by o.local_day desc limit 1500
  ), x as (
    select o.*, i.ban from o cross join lateral (
      select sum(coalesce((i->>'retail_price')::numeric, (i->'variation_info'->>'retail_price')::numeric, 0) * coalesce((i->>'quantity')::numeric, 1)
               - coalesce((i->>'total_discount')::numeric, (i->>'discount_each_product')::numeric * coalesce((i->>'quantity')::numeric, 1), 0)) as ban
      from jsonb_array_elements(case when jsonb_typeof(o.raw->'items') = 'array' then o.raw->'items' else '[]' end) i) i
  )
  select count(*), count(*) filter (where abs(ban - discount - thuan) <= 3 + ban * 0.05),
         (select string_agg(format('%s: giá bán %s, giảm %s, COD + phí + ví %s', pos_order_id, ban, discount, thuan), ' | ')
          from (select * from x where (abs(ban - discount - thuan) <= 3 + ban * 0.05) is not true limit 5) s)
    into n, ok, mau from x;
  if n > 0 and ok < n * 0.8 then
    raise exception 'Chưa đổi gì: mới %/% đơn khớp giá bán − mã giảm giá. Chụp dòng này gửi người phát triển. Đơn mẫu: %', ok, n, mau;
  end if;
  raise notice 'Kiểm tra % đơn có mã giảm giá, % đơn khớp', n, ok;
end $$;

create index if not exists orders_shopee_sent on public.orders (local_day) include (staff_id, project_id, team_id, market_id, status, discount) where channel_id = 'shopee';

create or replace function public.shopee_discount(p_from date, p_to date, p_project text default null)
returns table (who text, orders bigint, orders_disc bigint, disc_vnd numeric)
language sql stable security definer set search_path = public set jit = off as $$
  with sc as (select s.*, (select public.my_role())::text as role from public.my_scope() s limit 1)
  select o.staff_id, count(*), count(*) filter (where o.discount > 0), coalesce(sum(greatest(o.discount, 0) * coalesce(m.rate_vnd, 1)), 0)
  from public.orders o cross join sc left join public.markets m on m.id = o.market_id
  where o.channel_id = 'shopee' and o.local_day >= p_from and o.local_day < p_to
    and o.status in (2, 3, 4, 5, 15, 16)   -- đã gửi hàng trở đi, giống "Doanh số gửi đi" của KPI
    and (p_project is null or o.project_id = p_project)
    and (sc.role = 'admin'                  -- admin là chủ sở hữu: luôn thấy hết
      or (sc.role <> 'van_don' and (sc.role <> 'rd' or o.staff_id = sc.staff_id)
        and (sc.scope = 'all'
          or (sc.scope = 'project' and o.project_id = any(sc.project_ids))
          or (sc.scope = 'team' and o.team_id = sc.team_id)
          or (sc.scope = 'self' and o.staff_id = sc.staff_id))))
  group by o.staff_id
$$;
revoke all on function public.shopee_discount(date, date, text) from public, anon;
grant execute on function public.shopee_discount(date, date, text) to authenticated;

commit;
notify pgrst, 'reload schema';
-- Kết quả: tháng 12 theo nhân sự, đơn vị đồng.
select coalesce(s.name, case when grouping(s.name) = 1 then 'TỔNG' else '(chưa gán nhân sự)' end) as nhan_su, count(*) as don_da_gui, count(*) filter (where o.discount > 0) as don_co_ma,
       round(sum((coalesce(o.cod, o.total_price, 0) + coalesce(o.platform_fee, 0) + coalesce(o.ads_topup, 0)) * coalesce(m.rate_vnd, 1))) as doanh_so_tren_web,
       round(sum(greatest(coalesce(o.discount, 0), 0) * coalesce(m.rate_vnd, 1))) as ma_giam_gia_shop_chiu,
       (select max(discount) from public.orders where pos_order_id = '2612308FT5HQ42') as giam_don_mau_phai_la_33
from public.orders o left join public.staff s on s.id = o.staff_id left join public.markets m on m.id = o.market_id
where o.channel_id = 'shopee' and o.local_day >= date '2026-12-01' and o.local_day < date '2027-01-01' and o.status in (2, 3, 4, 5, 15, 16)
group by grouping sets ((s.name), ()) order by grouping(s.name) desc, 2 desc;
