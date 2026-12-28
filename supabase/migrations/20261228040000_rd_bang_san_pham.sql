-- Sửa lỗi: tài khoản Nhân viên R&D mở trang Sản phẩm thấy trống dù sản phẩm được gán có đơn.
-- Lý do: file 20261228020000 mở quyền bằng cách sửa hàm dash_products, nhưng bản hàm này trên máy chủ khác hai bản đã lường trước nên bị bỏ qua.
-- File này tạo hàm riêng rd_products cho vai trò rd, không đụng tới dash_products: các vai trò khác không đổi gì.
--   * Chỉ trả sản phẩm đang gán cho chính người đăng nhập (rd_my_pks); vai trò khác gọi thì không có dòng nào.
--   * Cách tính số đơn, doanh số, giá vốn giống bảng Sản phẩm của các vai trò khác.
-- Cần chạy file 20261228020000 trước. Chạy lại nhiều lần không lỗi.
begin;
do $do$ begin
  if to_regprocedure('public.rd_my_pks()') is null then raise exception 'Cần chạy file 20261228020000_rd_chi_xem_san_pham_minh.sql trước, rồi chạy lại file này. Chưa sửa gì.'; end if;
  if to_regclass('public.order_lines') is null then raise exception 'Cần chạy file 20261112020000_order_lines.sql trước, rồi chạy lại file này. Chưa sửa gì.'; end if;
end $do$;

create or replace function public.rd_products(p_from timestamptz, p_to timestamptz, p_project text default null, p_market text default null, p_channel text default null)
returns table (code text, name text, team_id text, staff_id text, st_group text, orders bigint, qty numeric, revenue_vnd numeric, cogs_vnd numeric, unit_cost_vnd numeric)
language plpgsql stable security definer set search_path = public set work_mem = '32MB' set plan_cache_mode = force_custom_plan set enable_sort = off as $$
#variable_conflict use_column
declare pks text[] := public.rd_my_pks();
begin
  if coalesce(cardinality(pks), 0) = 0 then return; end if;   -- không phải R&D, chưa gắn tài khoản hoặc chưa được gán sản phẩm
  return query
  select l.code, max(l.name), o.team_id, o.staff_id,
         case when o.status in (3,16) then 'ok' when o.status in (4,5,15) then 'ret' when o.status = 2 then 'ship'
              when o.status = 6 then 'cancel' else 'new' end,
         count(*) filter (where l.first_of_code),
         sum(l.qty), sum(l.rev * coalesce(m.rate_vnd, 1)),
         case when (select public.sees_cost()) then sum(l.qty * coalesce(l.ucost, 0)) end,
         case when (select public.sees_cost()) then max(l.ucost) end
  from public.orders o
  join public.order_lines l on l.shop_id = o.shop_id and l.pos_order_id = o.pos_order_id
  left join public.markets m on m.id = o.market_id
  where o.local_day >= (p_from at time zone 'Asia/Ho_Chi_Minh')::date and o.local_day < (p_to at time zone 'Asia/Ho_Chi_Minh')::date
    and (p_project is null or o.project_id = p_project)
    and (p_market is null or o.market_id = any(string_to_array(p_market, ',')))
    and (p_channel is null or o.channel_id = any(string_to_array(p_channel, ',')) or ('__none' = any(string_to_array(p_channel, ',')) and o.channel_id is null))
    and coalesce(o.status, 0) <> 7
    and lower(btrim(l.name)) = any(pks)
  group by 1, 3, 4, 5;
end $$;
create or replace function public.rd_products_json(p_from timestamptz, p_to timestamptz, p_project text default null, p_market text default null, p_channel text default null)
returns jsonb language sql stable security invoker set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.rd_products(p_from, p_to, p_project, p_market, p_channel) t
$$;
revoke all on function public.rd_products(timestamptz, timestamptz, text, text, text), public.rd_products_json(timestamptz, timestamptz, text, text, text) from public, anon;
grant execute on function public.rd_products(timestamptz, timestamptz, text, text, text), public.rd_products_json(timestamptz, timestamptz, text, text, text) to authenticated;
commit;
notify pgrst, 'reload schema';

-- Kiểm tra trên số thật (chỉ đọc): từng tài khoản R&D thấy mấy sản phẩm tháng này, doanh số có khớp số admin nhìn thấy không.
drop table if exists pg_temp.kq;
create temp table kq as
select r.user_id, string_agg(r.name, ', ') as nguoi_rd, 0 as duoc_gan, 0 as thay_thang_nay, 0::numeric as doanh_so_rd_thay, 0::numeric as doanh_so_admin_thay, 0 as san_pham_nguoi_khac, 0 as dong_kpi, null::text[] as pks
from public.rd_people r join public.profiles p on p.id = r.user_id where p.role::text = 'rd' group by r.user_id;
do $do$
declare x record; ad uuid; f timestamptz := date_trunc('month', now() at time zone 'Asia/Ho_Chi_Minh') at time zone 'Asia/Ho_Chi_Minh'; t timestamptz := now() + interval '1 day';
begin
  for x in select user_id from kq loop
    perform set_config('request.jwt.claims', json_build_object('sub', x.user_id, 'role', 'authenticated')::text, true), set_config('request.jwt.claim.sub', x.user_id::text, true);
    update kq set pks = public.rd_my_pks(), duoc_gan = cardinality(public.rd_my_pks()) where user_id = x.user_id;
    update kq set (thay_thang_nay, doanh_so_rd_thay, san_pham_nguoi_khac) = (select count(distinct lower(btrim(d.name))), coalesce(round(sum(d.revenue_vnd)), 0), count(*) filter (where not lower(btrim(d.name)) = any(kq.pks)) from public.rd_products(f, t) d) where user_id = x.user_id;
    update kq set dong_kpi = (select count(*) from public.kpi_report(f, t, 'ads')) where user_id = x.user_id;
  end loop;
  select id into ad from public.profiles where role::text = 'admin' and scope = 'all' limit 1;
  if ad is not null then
    perform set_config('request.jwt.claims', json_build_object('sub', ad, 'role', 'authenticated')::text, true), set_config('request.jwt.claim.sub', ad::text, true);
    create temp table kq_ad on commit drop as select lower(btrim(d.name)) as k, sum(d.revenue_vnd) as v from public.dash_products(f, t) d group by 1;
    update kq set doanh_so_admin_thay = coalesce((select round(sum(a.v)) from kq_ad a where a.k = any(kq.pks)), 0) where user_id is not null;
  end if;
end $do$;
select nguoi_rd, duoc_gan as san_pham_duoc_gan, thay_thang_nay as san_pham_thay_thang_nay, doanh_so_rd_thay, doanh_so_admin_thay, san_pham_nguoi_khac, dong_kpi,
       case when san_pham_nguoi_khac > 0 then 'CÓ LỖI: gửi ảnh này cho người hỗ trợ'
            when thay_thang_nay = 0 and doanh_so_admin_thay <> 0 then 'CÓ LỖI: gửi ảnh này cho người hỗ trợ'
            when abs(doanh_so_rd_thay - doanh_so_admin_thay) > 0.01 * greatest(abs(doanh_so_admin_thay), 1) then 'Lệch trên 1%: gửi ảnh này cho người hỗ trợ'
            else 'Đã xong' end as tinh_trang
from kq
union all select 'Chưa có tài khoản Nhân viên R&D nào được gắn', 0, 0, 0, 0, 0, 0, 'Chưa kiểm tra được' where not exists (select 1 from kq)
order by 1;
