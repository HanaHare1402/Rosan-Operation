-- Công nợ bán hàng: hàng hoàn ĐÃ VỀ KHO = đơn trạng thái "Đã hoàn" trên POS (5), xếp theo ngày chuyển sang Đã hoàn (cùng ngày với cột Nhập hoàn của Nhập xuất tồn).
--   * Tính theo tiền COD trên đơn, cùng cách chia đối tác với phần Hàng đang hoàn. Đơn "Hoàn 1 phần" (15) không tính vì không biết món nào quay về.
--   * Chỉ để theo dõi, không cộng vào số phải thu. Chỉ admin, lãnh đạo, kế toán, kế toán viên xem được. Chỉ đọc. Chạy lại nhiều lần không lỗi.
--   * Cần chạy 20261230050000_cong_no_hang_dang_giao.sql trước.
begin;
do $$ begin if to_regprocedure('public.cong_no_nhom(text,text)') is null then
  raise exception 'Hãy chạy file 20261230050000_cong_no_hang_dang_giao.sql trước, rồi chạy lại file này.'; end if; end $$;

-- Tổng theo đối tác trong [p_from, p_to), tối đa 31 ngày. tb_ngay: số ngày trung bình từ lúc gửi đi tới lúc về kho; n_cham: đơn mất hơn 30 ngày.
create or replace function public.cong_no_da_hoan(p_from date, p_to date)
returns table (nhom text, ten text, n bigint, vnd numeric, n_ngay bigint, tong_ngay bigint, n_cham bigint)
language sql stable security definer set search_path = public set jit = off as $$
  with f as (
    select public.cong_no_nhom(o.market_id, o.channel_id) g, k.name mk,
      (coalesce(o.cod, o.total_price, 0) + coalesce(o.platform_fee, 0)) * coalesce(k.rate_vnd, 1) v,
      case when o.shipped_at <= o.returned_at then (o.returned_at at time zone z.tz)::date - (o.shipped_at at time zone z.tz)::date end ngay
    from public.orders o left join public.markets k on k.id = o.market_id cross join lateral (select coalesce(k.timezone, 'Asia/Ho_Chi_Minh') tz) z
    where (select public.has_role('admin', 'lanh_dao', 'ke_toan', 'ke_toan_vien')) and p_to <= p_from + 31
      and o.returned_at >= p_from::timestamp at time zone 'UTC' - interval '1 day' and o.returned_at < p_to::timestamp at time zone 'UTC' + interval '1 day'
      and o.status = 5 and (o.returned_at at time zone z.tz)::date >= p_from and (o.returned_at at time zone z.tz)::date < p_to)
  select g, max(case when g like 'khac:%' then coalesce(mk, 'chưa rõ thị trường') end), count(*), round(sum(v)), count(ngay), coalesce(sum(ngay), 0)::bigint, count(*) filter (where ngay > 30)
  from f group by g order by g $$;

-- Danh sách đơn của khoảng ngày, mới về nhất ở trên. Không trả tên, số điện thoại khách.
create or replace function public.cong_no_da_hoan_don(p_from date, p_to date, p_nhom text default null, p_limit int default 50, p_offset int default 0)
returns table (nhom text, ma_don text, van_don text, ngay date, so_ngay int, peso numeric, vnd numeric, hang text)
language sql stable security definer set search_path = public set jit = off as $$
  with d as materialized (
    select o.pos_order_id, o.tracking, o.items, o.market_id, o.channel_id, o.returned_at, o.shipped_at, o.shop_id, k.rate_vnd, z.tz,
      coalesce(o.cod, o.total_price, 0) + coalesce(o.platform_fee, 0) tien
    from public.orders o left join public.markets k on k.id = o.market_id cross join lateral (select coalesce(k.timezone, 'Asia/Ho_Chi_Minh') tz) z
    where (select public.has_role('admin', 'lanh_dao', 'ke_toan', 'ke_toan_vien')) and p_to <= p_from + 31
      and o.returned_at >= p_from::timestamp at time zone 'UTC' - interval '1 day' and o.returned_at < p_to::timestamp at time zone 'UTC' + interval '1 day'
      and o.status = 5 and (o.returned_at at time zone z.tz)::date >= p_from and (o.returned_at at time zone z.tz)::date < p_to
      and (p_nhom is null or public.cong_no_nhom(o.market_id, o.channel_id) = p_nhom)
    order by o.returned_at desc, o.pos_order_id, o.shop_id limit least(greatest(p_limit, 1), 1000) offset greatest(p_offset, 0))
  select public.cong_no_nhom(d.market_id, d.channel_id), d.pos_order_id, d.tracking, (d.returned_at at time zone d.tz)::date,
    case when d.shipped_at <= d.returned_at then (d.returned_at at time zone d.tz)::date - (d.shipped_at at time zone d.tz)::date end, d.tien, round(d.tien * coalesce(d.rate_vnd, 1)),
    (select string_agg(btrim(i->>'name') || ' × ' || coalesce(i->>'quantity', '1'), '; ') from jsonb_array_elements(case when jsonb_typeof(d.items) = 'array' then d.items else '[]' end) i where coalesce(btrim(i->>'name'), '') <> '')
  from d order by d.returned_at desc, d.pos_order_id, d.shop_id $$;

revoke all on function public.cong_no_da_hoan(date, date), public.cong_no_da_hoan_don(date, date, text, int, int) from public, anon;
grant execute on function public.cong_no_da_hoan(date, date), public.cong_no_da_hoan_don(date, date, text, int, int) to authenticated;
commit;
notify pgrst, 'reload schema';
select 'Đã bật phần Hàng hoàn đã về kho' as ket_qua;
