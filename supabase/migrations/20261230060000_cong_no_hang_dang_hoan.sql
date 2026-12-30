-- Công nợ bán hàng: hàng đang hoàn, chưa về kho = đơn trạng thái "Đang hoàn" trên POS (4), tính theo giá bán = tiền COD trên đơn (cùng cách tính với phần Hàng đang giao).
--   * Khi POS chuyển sang "Đã hoàn" (5) thì đơn ra khỏi danh sách. Đơn "Hoàn 1 phần" (15) không tính vì không biết món nào quay về.
--   * Số tại thời điểm xem, để riêng, không cộng vào số phải thu. Chỉ admin, lãnh đạo, kế toán, kế toán viên xem được. Chỉ đọc. Chạy lại nhiều lần không lỗi.
--   * Cần chạy 20261230050000_cong_no_hang_dang_giao.sql trước (dùng chung cách chia nhóm đối tác).
begin;
do $$ begin if to_regprocedure('public.cong_no_nhom(text,text)') is null then
  raise exception 'Hãy chạy file 20261230050000_cong_no_hang_dang_giao.sql trước, rồi chạy lại file này.'; end if; end $$;

-- a = đến 15 ngày, b = 16-30 ngày, c = trên 30 ngày kể từ ngày tạo đơn.
create or replace function public.cong_no_dang_hoan()
returns table (nhom text, ten text, thang date, n bigint, vnd numeric, na bigint, va numeric, nb bigint, vb numeric, nc bigint, vc numeric)
language sql stable security definer set search_path = public set jit = off as $$
  with ok as (select (select public.has_role('admin', 'lanh_dao', 'ke_toan', 'ke_toan_vien')) v, (now() at time zone 'Asia/Ho_Chi_Minh')::date t),
  f as (
    select public.cong_no_nhom(x.market_id, x.channel_id) g, x.market_id mk, date_trunc('month', x.day)::date m, x.n, x.rev * coalesce(k.rate_vnd, 1) v, ok.t - x.day tuoi
    from ok cross join lateral public.order_facts(case when ok.v then date '2000-01-01' end, ok.t + 2) x left join public.markets k on k.id = x.market_id
    where ok.v and x.status = 4)
  select g, max(case when g like 'khac:%' then coalesce((select k.name from public.markets k where k.id = f.mk), 'chưa rõ thị trường') end), m, sum(n)::bigint, round(sum(v)),
    coalesce(sum(n) filter (where tuoi <= 15), 0)::bigint, round(coalesce(sum(v) filter (where tuoi <= 15), 0)),
    coalesce(sum(n) filter (where tuoi between 16 and 30), 0)::bigint, round(coalesce(sum(v) filter (where tuoi between 16 and 30), 0)),
    coalesce(sum(n) filter (where tuoi > 30), 0)::bigint, round(coalesce(sum(v) filter (where tuoi > 30), 0))
  from f group by g, m order by g, m $$;

-- Danh sách đơn, lâu nhất ở trên. Không trả tên, số điện thoại khách.
create or replace function public.cong_no_dang_hoan_don(p_nhom text default null, p_tuoi text default null, p_limit int default 50, p_offset int default 0)
returns table (nhom text, ma_don text, van_don text, ngay date, so_ngay int, peso numeric, vnd numeric, hang text)
language sql stable security definer set search_path = public set jit = off as $$
  with ok as (select (now() at time zone 'Asia/Ho_Chi_Minh')::date t where (select public.has_role('admin', 'lanh_dao', 'ke_toan', 'ke_toan_vien'))),
  d as materialized (
    select o.*, ok.t - o.local_day tuoi from ok join public.orders o on o.status = 4
    where (p_nhom is null or public.cong_no_nhom(o.market_id, o.channel_id) = p_nhom)
      and (p_tuoi is null or case p_tuoi when 'a' then o.local_day >= ok.t - 15 when 'b' then o.local_day between ok.t - 30 and ok.t - 16 when 'c' then o.local_day < ok.t - 30 end)
    order by o.local_day, o.pos_order_id, o.shop_id limit least(greatest(p_limit, 1), 1000) offset greatest(p_offset, 0))
  select public.cong_no_nhom(d.market_id, d.channel_id), d.pos_order_id, d.tracking, d.local_day, d.tuoi, coalesce(d.cod, d.total_price, 0) + coalesce(d.platform_fee, 0),
    round((coalesce(d.cod, d.total_price, 0) + coalesce(d.platform_fee, 0)) * coalesce(k.rate_vnd, 1)),
    (select string_agg(btrim(i->>'name') || ' × ' || coalesce(i->>'quantity', '1'), '; ') from jsonb_array_elements(case when jsonb_typeof(d.items) = 'array' then d.items else '[]' end) i where coalesce(btrim(i->>'name'), '') <> '')
  from d left join public.markets k on k.id = d.market_id order by d.local_day, d.pos_order_id, d.shop_id $$;

revoke all on function public.cong_no_dang_hoan(), public.cong_no_dang_hoan_don(text, text, int, int) from public, anon;
grant execute on function public.cong_no_dang_hoan(), public.cong_no_dang_hoan_don(text, text, int, int) to authenticated;
commit;
notify pgrst, 'reload schema';
select 'Đã bật phần Hàng đang hoàn, chưa về kho' as ket_qua;
