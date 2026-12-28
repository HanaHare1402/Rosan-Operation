-- Nhân viên R&D (vai trò rd): chỉ xem sản phẩm của chính mình phụ trách, không xem được của người khác.
--   * Sản phẩm của mình = sản phẩm đang gán cho người R&D gắn với tài khoản này (Nhóm sản phẩm, lần gán gần nhất tới tháng này).
--   * Với sản phẩm của mình: thấy đủ đơn mọi dự án, mọi marketer (giống cách tính KPI R&D).
--   * Tài khoản chưa gắn với ai trong Danh sách R&D: không thấy sản phẩm nào.
--   * Không đọc được danh sách đơn, chi phí ads, chi phí chung công ty.
-- Vai trò khác không đổi. Cần chạy file 20261227120000_nguoi_rd.sql trước. Chạy lại nhiều lần không lỗi.
begin;
set local statement_timeout = '2min';

do $do$ begin
  if to_regclass('public.rd_people') is null or not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'product_groups' and column_name = 'rd_id') then
    raise exception 'Cần chạy file 20261227120000_nguoi_rd.sql trước, rồi chạy lại file này. Chưa sửa gì.';
  end if;
end $do$;

-- Mã (tên viết thường) các sản phẩm đang gán cho người đang đăng nhập; vai trò khác trả danh sách trống.
create or replace function public.rd_my_pks() returns text[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(x.product_key), '{}'::text[]) from (
    select distinct on (g.product_key) g.product_key, g.rd_id from public.product_groups g
    where g.month <= date_trunc('month', now() at time zone 'Asia/Ho_Chi_Minh')::date
    order by g.product_key, g.month desc) x
  where (select public.my_role())::text = 'rd' and x.rd_id in (select r.id from public.rd_people r where r.user_id = (select auth.uid()))
$$;
create or replace function public.rd_me() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('linked', exists (select 1 from public.rd_people r where r.user_id = (select auth.uid())), 'n', cardinality(public.rd_my_pks()))
$$;
revoke all on function public.rd_my_pks(), public.rd_me() from public, anon;
grant execute on function public.rd_my_pks(), public.rd_me() to authenticated;

-- Sửa đúng bản đang chạy của từng hàm: thay một đoạn, không thấy đoạn đó thì dừng, chưa sửa gì.
create or replace function pg_temp.va(p_fn text, p_old text, p_new text, p_times int, p_opt boolean default false) returns void language plpgsql as $f$
declare r regprocedure := to_regprocedure(p_fn); d text; n int;
begin
  if r is null then if p_opt then return; end if; raise exception 'Chưa có hàm % trên máy chủ, chưa sửa gì. Gửi dòng này cho người hỗ trợ.', p_fn; end if;
  d := replace(pg_get_functiondef(r), chr(13), '');
  if position(p_new in d) > 0 then return; end if;
  n := (length(d) - length(replace(d, p_old, ''))) / length(p_old);
  if n <> p_times then
    if p_opt then return; end if;
    raise exception 'Hàm % trên máy chủ khác bản dự kiến (% chỗ, cần %), chưa sửa gì. Gửi dòng này cho người hỗ trợ.', p_fn, n, p_times;
  end if;
  execute replace(d, p_old, p_new);
end $f$;

-- Đơn hàng, chi phí ads, đơn nghi trùng…: vai trò rd không đọc được dòng nào (giống kế toán viên).
select pg_temp.va('public.my_scope()', 'when p.role = ''ke_toan_vien'' then', 'when p.role::text in (''ke_toan_vien'', ''rd'') then', 1);

-- Bảng sản phẩm có hai bản đang dùng: đọc bảng tổng hợp ngày (f.) hoặc đọc từng dòng hàng (o. / l., khi chưa chạy file 20261223170000). Nhận cả hai.
-- Gặp bản khác nữa thì bỏ qua: nhân viên R&D không thấy dòng nào (không lộ số), dòng kết quả cuối sẽ báo.
select pg_temp.va('public.dash_products(timestamptz,timestamptz,text,text,text)',
  'when ''self'' then f.staff_id = sc.staff_id
          else false',
  'when ''self'' then f.staff_id = sc.staff_id
          else lower(btrim(f.name)) = any((select public.rd_my_pks())::text[])', 1, true);
select pg_temp.va('public.dash_products(timestamptz,timestamptz,text,text,text)',
  'when ''self'' then o.staff_id = sc.staff_id
          else false',
  'when ''self'' then o.staff_id = sc.staff_id
          else lower(btrim(l.name)) = any((select public.rd_my_pks())::text[])', 1, true);

select pg_temp.va('public.product_stats(timestamptz,timestamptz,text,text,text,text,text)',
  'or (sc.scope = ''self'' and f.staff_id = sc.staff_id))',
  'or (sc.scope = ''self'' and f.staff_id = sc.staff_id)
           or (sc.scope = ''none'' and lower(f.pname) = any((select public.rd_my_pks())::text[])))', 1);
select pg_temp.va('public.product_stats(timestamptz,timestamptz,text,text,text,text,text)',
  'or (sc.scope = ''self'' and s.id = sc.staff_id))',
  'or (sc.scope = ''self'' and s.id = sc.staff_id)
           or (sc.scope = ''none'' and x.product_key = any((select public.rd_my_pks())::text[])))', 1);

select pg_temp.va('public.product_first_seen(integer)', 'and (select public.my_role()) is not null',
  'and (select public.my_role()) is not null
    and ((select public.my_role())::text is distinct from ''rd'' or lower(f.pname) = any((select public.rd_my_pks())::text[]))', 1);

select pg_temp.va('public.kpi_report(timestamptz,timestamptz,text,text,text,text)',
  'or (sc.scope = ''self'' and f.staff_id = sc.staff_id))',
  'or (sc.scope = ''self'' and f.staff_id = sc.staff_id)
           or (sc.scope = ''none'' and lower(f.pname) = any((select public.rd_my_pks())::text[])))', 1);
select pg_temp.va('public.kpi_report(timestamptz,timestamptz,text,text,text,text)',
  'where (sc.scope = ''all'' or (p_mode is distinct from ''rd'' and j.who in (select id from vis))',
  'where (sc.scope = ''all'' or (p_mode is distinct from ''rd'' and sc.scope = ''none'' and j.pk = any((select public.rd_my_pks())::text[])) or (p_mode is distinct from ''rd'' and j.who in (select id from vis))', 1);
select pg_temp.va('public.kpi_report(timestamptz,timestamptz,text,text,text,text)',
  'is distinct from ''rd'' or (p_mode is distinct from ''rd'' and j.who = sc.staff_id)',
  'is distinct from ''rd'' or (p_mode is distinct from ''rd'' and j.pk = any((select public.rd_my_pks())::text[]))', 1);

-- Danh sách tên sản phẩm: bản có bảng tính sẵn, hoặc bản cũ đọc thẳng từ đơn.
do $do$
begin
  if pg_get_functiondef('public.kpi_products(integer)'::regprocedure) like '%kpi_products_cache%' then
    perform pg_temp.va('public.kpi_products(integer)', 'if (select public.my_role()) is null then return; end if;',
      'if (select public.my_role()) is null then return; end if;
  if (select public.my_role())::text = ''rd'' then
    return query select c.product_key, c.name, c.orders from public.kpi_products_cache c where c.product_key = any((select public.rd_my_pks())::text[]);
    return;
  end if;', 1);
  else
    perform pg_temp.va('public.kpi_products(integer)', 'and (select public.my_role()) is not null',
      'and (select public.my_role()) is not null
    and ((select public.my_role())::text is distinct from ''rd'' or lower(btrim(i->>''name'')) = any((select public.rd_my_pks())::text[]))', 1);
  end if;
end $do$;

select pg_temp.va('public.product_images_all()', 'where (select public.my_role()) is not null',
  'where (select public.my_role()) is not null
    and ((select public.my_role())::text is distinct from ''rd'' or i.product_key = any((select public.rd_my_pks())::text[]))', 1, true);

-- Bảng đọc thẳng: phân nhóm, tên tiếng Việt / ngách, ảnh chỉ của sản phẩm mình; chi phí chung công ty đóng.
do $do$
declare t text;
begin
  foreach t in array array['product_groups', 'product_names', 'product_images'] loop
    if to_regclass('public.' || t) is null then continue; end if;
    execute format('drop policy if exists %I on public.%I', t || '_rd_own', t);
    execute format('create policy %I on public.%I as restrictive for select to authenticated using ((select public.my_role())::text is distinct from ''rd'' or product_key = any((select public.rd_my_pks())::text[]))', t || '_rd_own', t);
  end loop;
end $do$;
drop policy if exists rd_people_rd_own on public.rd_people;
create policy rd_people_rd_own on public.rd_people as restrictive for select to authenticated
  using ((select public.my_role())::text is distinct from 'rd' or user_id = (select auth.uid()));
drop policy if exists pl_other_no_rd on public.pl_other;
create policy pl_other_no_rd on public.pl_other as restrictive for select to authenticated
  using ((select public.my_role())::text is distinct from 'rd');
commit;
notify pgrst, 'reload schema';

-- Kết quả: từng tài khoản Nhân viên R&D đã gắn với ai trong Danh sách R&D, đang phụ trách mấy sản phẩm.
select coalesce(nullif(btrim(p.full_name), ''), 'Chưa đặt tên') as tai_khoan_rd,
       coalesce((select string_agg(r.name, ', ') from public.rd_people r where r.user_id = p.id), 'CHƯA GẮN: vào Danh sách R&D chọn tài khoản này') as gan_voi,
       (select count(*) from (select distinct on (g.product_key) g.rd_id from public.product_groups g
          where g.month <= date_trunc('month', now() at time zone 'Asia/Ho_Chi_Minh')::date order by g.product_key, g.month desc) x
        where x.rd_id in (select r.id from public.rd_people r where r.user_id = p.id)) as so_san_pham,
       case when pg_get_functiondef('public.dash_products(timestamptz,timestamptz,text,text,text)'::regprocedure) like '%rd_my_pks%' then 'Đã xong' else 'Bảng sản phẩm chưa mở được, gửi ảnh này cho người hỗ trợ' end as tinh_trang
from public.profiles p where p.role::text = 'rd'
union all
select 'Chưa có tài khoản Nhân viên R&D nào', '', 0, 'Đã xong' where not exists (select 1 from public.profiles where role::text = 'rd')
order by 1;
