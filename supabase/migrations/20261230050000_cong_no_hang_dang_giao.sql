-- Công nợ bán hàng: hàng đã gửi cho đơn vị vận chuyển, chưa giao thành công (trạng thái đang giao trên POS), tính theo tiền COD.
--   * Số tại thời điểm xem, cùng cách tính dòng "Đang giao (chưa có kết quả)" của KQKD. KHÔNG cộng vào số phải thu.
--   * Nhóm: J&T - Phi = thị trường Philippines, kênh Facebook + Mess (đơn chưa gắn kênh); Shopee; TikTok; còn lại xếp vào "Khác" theo thị trường.
--   * Chỉ admin, lãnh đạo, kế toán, kế toán viên xem được (như doanh thu). Chỉ đọc, không sửa số liệu nào. Chạy lại nhiều lần không lỗi.
begin;

create or replace function public.cong_no_nhom(p_market text, p_channel text) returns text
language sql immutable as $$
  select case when p_channel in ('shopee', 'tiktok') then p_channel when p_market = 'ph' and (p_channel = 'fb' or p_channel is null) then 'jt-phi' else 'khac:' || coalesce(p_market, '') end $$;

-- Tổng theo nhóm và tháng tạo đơn; a = đến 7 ngày, b = 8-15 ngày, c = trên 15 ngày kể từ ngày tạo đơn.
create or replace function public.cong_no_dang_giao()
returns table (nhom text, ten text, thang date, n bigint, vnd numeric, na bigint, va numeric, nb bigint, vb numeric, nc bigint, vc numeric)
language sql stable security definer set search_path = public set jit = off as $$
  with ok as (select (select public.has_role('admin', 'lanh_dao', 'ke_toan', 'ke_toan_vien')) v, (now() at time zone 'Asia/Ho_Chi_Minh')::date t),
  f as (
    select public.cong_no_nhom(x.market_id, x.channel_id) g, x.market_id mk, date_trunc('month', x.day)::date m, x.n, x.rev * coalesce(k.rate_vnd, 1) v, ok.t - x.day tuoi
    from ok cross join lateral public.order_facts(case when ok.v then date '2000-01-01' end, ok.t + 2) x left join public.markets k on k.id = x.market_id
    where ok.v and x.status = 2)
  select g, max(case when g like 'khac:%' then coalesce((select k.name from public.markets k where k.id = f.mk), 'chưa rõ thị trường') end), m, sum(n)::bigint, round(sum(v)),
    coalesce(sum(n) filter (where tuoi <= 7), 0)::bigint, round(coalesce(sum(v) filter (where tuoi <= 7), 0)),
    coalesce(sum(n) filter (where tuoi between 8 and 15), 0)::bigint, round(coalesce(sum(v) filter (where tuoi between 8 and 15), 0)),
    coalesce(sum(n) filter (where tuoi > 15), 0)::bigint, round(coalesce(sum(v) filter (where tuoi > 15), 0))
  from f group by g, m order by g, m $$;

-- Danh sách đơn, đơn lâu nhất ở trên. p_tuoi: a / b / c như trên, null = tất cả. Không trả tên, số điện thoại khách.
create or replace function public.cong_no_dang_giao_don(p_nhom text default null, p_tuoi text default null, p_limit int default 50, p_offset int default 0)
returns table (nhom text, ma_don text, van_don text, ngay date, so_ngay int, peso numeric, vnd numeric)
language sql stable security definer set search_path = public set jit = off as $$
  with ok as (select (now() at time zone 'Asia/Ho_Chi_Minh')::date t where (select public.has_role('admin', 'lanh_dao', 'ke_toan', 'ke_toan_vien')))
  select public.cong_no_nhom(o.market_id, o.channel_id), o.pos_order_id, o.tracking, o.local_day, ok.t - o.local_day,
    coalesce(o.cod, o.total_price, 0) + coalesce(o.platform_fee, 0), round((coalesce(o.cod, o.total_price, 0) + coalesce(o.platform_fee, 0)) * coalesce(k.rate_vnd, 1))
  from ok join public.orders o on o.status = 2 left join public.markets k on k.id = o.market_id
  where (p_nhom is null or public.cong_no_nhom(o.market_id, o.channel_id) = p_nhom)
    and (p_tuoi is null or case p_tuoi when 'a' then o.local_day >= ok.t - 7 when 'b' then o.local_day between ok.t - 15 and ok.t - 8 when 'c' then o.local_day < ok.t - 15 end)
  order by o.local_day, o.pos_order_id, o.shop_id limit least(greatest(p_limit, 1), 1000) offset greatest(p_offset, 0) $$;

revoke all on function public.cong_no_nhom(text, text), public.cong_no_dang_giao(), public.cong_no_dang_giao_don(text, text, int, int) from public, anon;
grant execute on function public.cong_no_dang_giao(), public.cong_no_dang_giao_don(text, text, int, int) to authenticated;
commit;
notify pgrst, 'reload schema';
select 'Đã bật phần Hàng đang giao, chưa giao thành công' as ket_qua;
