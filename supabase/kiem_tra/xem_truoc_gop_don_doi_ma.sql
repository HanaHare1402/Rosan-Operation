-- XEM TRƯỚC, KHÔNG SỬA GÌ: làm thử việc gộp rồi tự hoàn tác, chỉ trả về bảng so sánh.
set statement_timeout = '110s';
create or replace function pg_temp.xem_truoc() returns table (muc text, truoc text, sau text, chenh text) language plpgsql as $$
declare t0 jsonb; t1 jsonb; d0 jsonb; d1 jsonb; n int := 0; nc int := 0; nk int := 0; nt int := 0; loi text; cod_sai numeric := 0;
begin
  begin
    create temp table _g on commit drop as
    with k as materialized (select shop_id, inserted_at from public.orders where inserted_at is not null group by 1, 2 having count(*) > 1),
    x as (select o.shop_id, o.pos_order_id ma, o.status, o.shipped_at, o.cod, o.channel_id, o.raw->>'system_id' sid, o.updated_at, o.synced_at from k join public.orders o on o.inserted_at = k.inserted_at and o.shop_id = k.shop_id)
    select r.* from (select x.*, row_number() over w i, first_value(ma) over w ma_that, first_value(shipped_at) over w ship_that from x where sid is not null
      window w as (partition by shop_id, sid order by updated_at desc nulls last, synced_at desc nulls last, ma)) r where i > 1 and coalesce(status, 0) <> 7;
    select count(*), count(*) filter (where channel_id is distinct from 'shopee'), coalesce(sum(cod), 0), count(*) filter (where shipped_at < ship_that) into n, nk, cod_sai, nt from _g;
    select jsonb_object_agg(k, v) into d0 from (select to_char(local_day, 'YYYY-MM') || g k, count(*) v from (select local_day, unnest(array['|gui', case when status = 2 then '|dang' end]) g from public.orders where channel_id = 'shopee' and local_day >= '2026-11-01' and status in (2,3,4,5,15,16)) z where g is not null group by 1) q;
    select jsonb_object_agg(wh_id || '|' || product_key, jsonb_build_array(wh_id, coalesce(name, code), on_hand, coalesce(cho_gui, 0))) into t0 from public.stock_report_core();
    update public.orders o set shipped_at = c.s from (select shop_id, ma_that, min(shipped_at) s from _g group by 1, 2) c where o.shop_id = c.shop_id and o.pos_order_id = c.ma_that and o.shipped_at > c.s;
    update public.orders o set raw = o.raw || '{"is_removed": true}'::jsonb from _g c where o.shop_id = c.shop_id and o.pos_order_id = c.ma;
    select count(*) into nc from _g c join public.orders o on o.shop_id = c.shop_id and o.pos_order_id = c.ma where o.status = 7;
    select jsonb_object_agg(k, v) into d1 from (select to_char(local_day, 'YYYY-MM') || g k, count(*) v from (select local_day, unnest(array['|gui', case when status = 2 then '|dang' end]) g from public.orders where channel_id = 'shopee' and local_day >= '2026-11-01' and status in (2,3,4,5,15,16)) z where g is not null group by 1) q;
    select jsonb_object_agg(wh_id || '|' || product_key, jsonb_build_array(wh_id, coalesce(name, code), on_hand, coalesce(cho_gui, 0))) into t1 from public.stock_report_core();
    raise exception 'HOAN_TAC';
  exception when others then if sqlerrm <> 'HOAN_TAC' then loi := sqlerrm; end if;
  end;
  if loi is not null then return query select 'LỖI, chưa sửa gì'::text, loi, null::text, null::text; return; end if;
  return query select '1. Dòng thừa sẽ gộp'::text, n::text, nc || ' chuyển được', 'COD ' || cod_sai || ' Peso, ngoài Shopee: ' || nk;
  return query select '2. Đơn thật được lùi về đúng ngày xuất kho'::text, null::text, nt::text, null::text;
  return query select '3. Shopee tháng ' || split_part(a.k, '|', 1) || case split_part(a.k, '|', 2) when 'gui' then ': đơn đã gửi' else ': đang giao' end, a.v #>> '{}', coalesce(d1->>a.k, '0'), ((d1->>a.k)::numeric - (a.v #>> '{}')::numeric)::text from jsonb_each(d0) a(k, v) order by 1;
  return query select '4. Tồn thực tế: ' || w.name, sum((a.v->>2)::numeric)::text, sum((t1->a.k->>2)::numeric)::text, sum((t1->a.k->>2)::numeric - (a.v->>2)::numeric)::text
    from jsonb_each(t0) a(k, v) join public.warehouses w on w.id = a.v->>0 group by w.name order by 1;
  return query select '5. ' || w.name || ' · ' || (a.v->>1), a.v->>2, t1->a.k->>2, ((t1->a.k->>2)::numeric - (a.v->>2)::numeric)::text
    from jsonb_each(t0) a(k, v) join public.warehouses w on w.id = a.v->>0 where (t1->a.k->>2)::numeric is distinct from (a.v->>2)::numeric
    order by abs((t1->a.k->>2)::numeric - (a.v->>2)::numeric) desc nulls last limit 60;
end $$;
select * from pg_temp.xem_truoc();
