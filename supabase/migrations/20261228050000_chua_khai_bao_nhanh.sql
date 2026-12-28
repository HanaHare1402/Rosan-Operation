-- Màn Cài đặt → Chưa khai báo bị quá giờ ("statement timeout"): hàm cũ đọc toàn bộ bảng đơn 5 lần.
--   * orders_unmapped: chỉ mục nhỏ, chỉ chứa đơn chưa có nhân sự hoặc chưa có kênh, đủ cột để khỏi đọc bảng đơn.
--   * admin_unmapped(): đọc chỉ mục đó 1 lần. Kết quả marketer / nguồn đơn giữ nguyên như cũ.
--   * Thêm: shop sàn (Shopee, TikTok…) chưa gán cho ai thì luôn hiện ở phần page / shop, kể cả khi đơn có tên người được
--     gán trên POS (trước đây bị ẩn nên không biết shop nào còn thiếu).
-- Không sửa đơn hàng nào. Chạy lại nhiều lần không lỗi.

set statement_timeout = '110s';

create index if not exists orders_unmapped on public.orders (staff_id, marketer_id)
  include (utm_code, seller_name, page_name, page_id, source_name, channel_id, marketer_name, inserted_at)
  where staff_id is null or channel_id is null;

create or replace function public.admin_unmapped() returns table (kind text, key text, value text, orders bigint, last_at timestamptz)
language sql stable security definer set search_path = public set jit = off as $$
  with mk as materialized (select c.id from public.channels c where public.is_mkt_channel(c.id)),
  o as materialized (
    -- Gộp trước theo các cột cần xem để các phần dưới chỉ cộng trên vài nghìn dòng.
    select x.staff_id is null as ns, x.channel_id is null as nc, x.channel_id, x.marketer_id, max(x.marketer_name) as mname,
           x.utm_code, x.seller_name is null as nosell, coalesce(x.page_name, x.page_id, '(trống)') as pg, x.source_name,
           count(*) as n, max(x.inserted_at) as t
    from public.orders x
    where (x.staff_id is null or x.channel_id is null) and (select public.has_role('admin','quan_ly'))
    group by 1, 2, 3, 4, 6, 7, 8, 9
  )
  select * from (
    select 'marketer'::text, marketer_id, max(mname), sum(n)::bigint, max(t) from o
     where ns and marketer_id is not null group by marketer_id
    union all
    select 'utm', utm_code, utm_code, sum(n)::bigint, max(t) from o
     where ns and marketer_id is null and utm_code is not null group by utm_code
    union all
    select 'no_name', pg, pg, sum(n)::bigint, max(t) from o
     where ns and ((marketer_id is null and utm_code is null and nosell) or channel_id in (select id from mk)) group by pg
    union all
    select 'source', source_name, source_name, sum(n)::bigint, max(t) from o
     where nc and source_name is not null group by source_name
    union all
    select 'no_source', '', '(không có nguồn)', sum(n)::bigint, max(t) from o
     where nc and source_name is null having count(*) > 0
  ) u
  order by 1, 4 desc
$$;
revoke all on function public.admin_unmapped() from public, anon;
grant execute on function public.admin_unmapped() to authenticated;
notify pgrst, 'reload schema';

-- Kết quả: kiểm tra thật chỉ mục và hàm mới đã có.
select 'Chỉ mục đơn chưa khai báo' as viec,
       case when exists (select 1 from pg_index i where i.indexrelid = to_regclass('public.orders_unmapped') and i.indisvalid) then 'Đã xong' else 'CHƯA XONG' end as ket_qua
union all
select 'Hàm đọc danh sách chưa khai báo',
       case when pg_get_functiondef('public.admin_unmapped()'::regprocedure) like '%as materialized%' then 'Đã xong' else 'CHƯA XONG' end;
