-- Kiểm cả kho có bước duyệt + siết quyền vai trò Kho.
-- Vì sao: kho ở Philippines đếm và tải file, kế toán ở Việt Nam chốt số. Trước đây số đếm thay thẳng mốc cũ, không lưu
-- chênh lệch nên không ai đối chiếu được; vai trò Kho còn xoá được phiếu kiểm và mọi phiếu kho.
--   * stock_count_drafts: phiếu kiểm cả kho. Kho gửi (cho_duyet) → kế toán / quản lý / admin duyệt (da_duyet, lúc đó
--     mới ghi vào stock_counts thành mốc, kèm số trên web tại thời điểm đếm và chênh lệch từng mã) hoặc yêu cầu đếm lại (tu_choi).
--   * Người gửi không tự duyệt phiếu của mình (trừ admin).
--   * Vai trò Kho: không ghi / xoá thẳng số kiểm kho; chỉ xoá được phiếu kho do chính mình nhập trong 24 giờ.
-- Chạy sau 20261209030000_return_cutoff.sql. Chạy lại nhiều lần không lỗi.

create table if not exists public.stock_count_drafts (
  id bigint generated always as identity primary key,
  wh_id text not null references public.warehouses(id) on delete cascade,
  as_of date not null,                        -- số đếm là tồn đầu ngày này
  status text not null default 'cho_duyet' check (status in ('cho_duyet', 'da_duyet', 'tu_choi')),
  items jsonb not null default '[]'::jsonb,   -- [{code, name, qty}] ; sau khi duyệt thêm web (số trên web lúc đếm), missing
  n int not null default 0,
  total numeric not null default 0,
  n_diff int, plus numeric, minus numeric,    -- tóm tắt chênh lệch, ghi lúc duyệt
  ret_from date,                              -- mốc hàng hoàn đi kèm lần kiểm này
  note text,
  created_by uuid default auth.uid(),
  created_by_name text,
  created_at timestamptz not null default now(),
  reviewed_by uuid,
  reviewed_by_name text,
  reviewed_at timestamptz,
  review_note text
);
create index if not exists stock_count_drafts_wh on public.stock_count_drafts (wh_id, as_of);
alter table public.stock_count_drafts enable row level security;
revoke all on public.stock_count_drafts from anon, authenticated;
grant select on public.stock_count_drafts to authenticated;
drop policy if exists stock_count_drafts_read on public.stock_count_drafts;
create policy stock_count_drafts_read on public.stock_count_drafts for select to authenticated
  using ((select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'kho')));

-- Gửi phiếu kiểm cả kho, chờ duyệt.
create or replace function public.stock_count_submit(p_wh text, p_as_of date, p_rows jsonb, p_ret_from date default null,
  p_note text default null, p_by text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_items jsonb; v_n int; v_total numeric;
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'quan_ly', 'ke_toan', 'kho') then
    raise exception 'Tài khoản này không có quyền nhập kiểm kho';
  end if;
  if not exists (select 1 from public.warehouses where id = p_wh) then raise exception 'Không có kho %', p_wh; end if;
  if p_as_of is null then raise exception 'Thiếu ngày đếm'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('code', g.code, 'name', g.name, 'qty', g.qty) order by g.k), '[]'::jsonb), count(*), coalesce(sum(g.qty), 0)
    into v_items, v_n, v_total
  from (select lower(btrim(x->>'code')) as k, (array_agg(btrim(x->>'code')))[1] as code, max(x->>'name') as name, sum((x->>'qty')::numeric) as qty
        from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) x
        where coalesce(btrim(x->>'code'), '') <> '' and (x->>'qty') is not null
        group by 1) g;
  if v_n = 0 then raise exception 'File không có dòng nào có số đếm'; end if;
  insert into public.stock_count_drafts (wh_id, as_of, items, n, total, ret_from, note, created_by_name)
  values (p_wh, p_as_of, v_items, v_n, v_total, p_ret_from, nullif(btrim(coalesce(p_note, '')), ''), p_by)
  returning id into v_id;
  return v_id;
end $$;

-- Duyệt: số đếm thành mốc của kho. p_web = [{k, code, name, web}] là số trên web tại thời điểm đếm (trang web tính);
-- mã có tồn trên web nhưng không có trong file được ghi thành số đếm 0.
create or replace function public.stock_count_approve(p_id bigint, p_web jsonb default null, p_note text default null, p_by text default null)
returns int language plpgsql security definer set search_path = public as $$
declare d public.stock_count_drafts; v_role text := coalesce((select public.my_role())::text, ''); v_items jsonb; v_n int;
begin
  if v_role not in ('admin', 'quan_ly', 'ke_toan') then raise exception 'Chỉ kế toán, quản lý hoặc admin được duyệt phiếu kiểm kho'; end if;
  select * into d from public.stock_count_drafts where id = p_id for update;
  if not found then raise exception 'Không tìm thấy phiếu kiểm kho'; end if;
  if d.status <> 'cho_duyet' then raise exception 'Phiếu này đã được xử lý rồi'; end if;
  if v_role <> 'admin' and d.created_by = (select auth.uid()) then raise exception 'Người gửi phiếu không tự duyệt phiếu của mình. Nhờ kế toán hoặc quản lý khác duyệt.'; end if;

  with it as (
    select lower(btrim(x->>'code')) as k, x->>'code' as code, x->>'name' as name, (x->>'qty')::numeric as qty
    from jsonb_array_elements(d.items) x
  ), wb as (
    select lower(btrim(y->>'k')) as k, max(y->>'code') as code, max(y->>'name') as name, max((y->>'web')::numeric) as web
    from jsonb_array_elements(coalesce(p_web, '[]'::jsonb)) y where coalesce(btrim(y->>'k'), '') <> '' group by 1
  ), j as (
    select coalesce(it.k, wb.k) as k, coalesce(it.code, wb.code, wb.k) as code, coalesce(it.name, wb.name) as name,
           coalesce(it.qty, 0) as qty, wb.web, it.k is null as missing
    from it full join wb on wb.k = it.k
    where it.k is not null or coalesce(wb.web, 0) <> 0
  )
  select coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'qty', qty, 'web', web, 'missing', missing) order by k), '[]'::jsonb)
    into v_items from j;

  delete from public.stock_counts where wh_id = d.wh_id and as_of = d.as_of;
  insert into public.stock_counts (wh_id, as_of, product_key, code, name, qty, created_by_name)
  select d.wh_id, d.as_of, lower(btrim(x->>'code')), x->>'code', x->>'name', (x->>'qty')::numeric, d.created_by_name
  from jsonb_array_elements(v_items) x;
  get diagnostics v_n = row_count;
  update public.warehouses set ret_from = d.ret_from where id = d.wh_id;
  update public.stock_count_drafts set status = 'da_duyet', items = v_items,
    n_diff = (select count(*) from jsonb_array_elements(v_items) x where (x->>'web') is not null and (x->>'qty')::numeric <> (x->>'web')::numeric),
    plus = (select coalesce(sum(greatest((x->>'qty')::numeric - (x->>'web')::numeric, 0)), 0) from jsonb_array_elements(v_items) x where (x->>'web') is not null),
    minus = (select coalesce(sum(greatest((x->>'web')::numeric - (x->>'qty')::numeric, 0)), 0) from jsonb_array_elements(v_items) x where (x->>'web') is not null),
    reviewed_by = (select auth.uid()), reviewed_by_name = p_by, reviewed_at = now(), review_note = nullif(btrim(coalesce(p_note, '')), '')
  where id = p_id;
  return v_n;
end $$;

-- Yêu cầu đếm lại: phiếu không thành mốc, giữ lại làm lịch sử.
create or replace function public.stock_count_reject(p_id bigint, p_note text, p_by text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'quan_ly', 'ke_toan') then raise exception 'Chỉ kế toán, quản lý hoặc admin được xử lý phiếu kiểm kho'; end if;
  if coalesce(btrim(p_note), '') = '' then raise exception 'Ghi rõ cần đếm lại mã nào, vì sao'; end if;
  update public.stock_count_drafts set status = 'tu_choi', reviewed_by = (select auth.uid()), reviewed_by_name = p_by, reviewed_at = now(), review_note = btrim(p_note)
  where id = p_id and status = 'cho_duyet';
  if not found then raise exception 'Phiếu này đã được xử lý rồi'; end if;
end $$;

-- Rút lại phiếu đang chờ duyệt (người gửi, hoặc kế toán / quản lý / admin).
create or replace function public.stock_count_withdraw(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from public.stock_count_drafts where id = p_id and status = 'cho_duyet'
    and (created_by = (select auth.uid()) or coalesce((select public.my_role())::text, '') in ('admin', 'quan_ly', 'ke_toan'));
  if not found then raise exception 'Chỉ rút được phiếu đang chờ duyệt do chính mình gửi'; end if;
end $$;

revoke all on function public.stock_count_submit(text, date, jsonb, date, text, text) from public, anon;
revoke all on function public.stock_count_approve(bigint, jsonb, text, text) from public, anon;
revoke all on function public.stock_count_reject(bigint, text, text) from public, anon;
revoke all on function public.stock_count_withdraw(bigint) from public, anon;
grant execute on function public.stock_count_submit(text, date, jsonb, date, text, text) to authenticated;
grant execute on function public.stock_count_approve(bigint, jsonb, text, text) to authenticated;
grant execute on function public.stock_count_reject(bigint, text, text) to authenticated;
grant execute on function public.stock_count_withdraw(bigint) to authenticated;

-- ---------- siết quyền vai trò Kho ----------
-- Số kiểm kho: Kho không ghi / xoá thẳng nữa (phải gửi phiếu chờ duyệt).
drop policy if exists stock_counts_ins on public.stock_counts;
create policy stock_counts_ins on public.stock_counts for insert to authenticated
  with check ((select public.has_role('admin', 'quan_ly', 'ke_toan')));
drop policy if exists stock_counts_del on public.stock_counts;
create policy stock_counts_del on public.stock_counts for delete to authenticated
  using ((select public.has_role('admin', 'quan_ly', 'ke_toan')));
-- Phiếu kho: Kho chỉ xoá được phiếu do chính mình nhập trong 24 giờ (sửa lỗi gõ nhầm).
drop policy if exists stock_moves_del on public.stock_moves;
create policy stock_moves_del on public.stock_moves for delete to authenticated
  using ((select public.has_role('admin', 'quan_ly', 'ke_toan'))
      or ((select public.has_role('kho')) and created_by = (select auth.uid()) and created_at > now() - interval '24 hours'));

create or replace function public.stock_count_save(p_wh text, p_as_of date, p_rows jsonb, p_by text default null)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.has_role('admin','quan_ly','ke_toan') then raise exception 'Vai trò Kho gửi phiếu kiểm kho để kế toán duyệt, không lưu thẳng'; end if;
  if not exists (select 1 from public.warehouses where id = p_wh) then raise exception 'Không có kho %', p_wh; end if;
  delete from public.stock_counts where wh_id = p_wh and as_of = p_as_of;
  insert into public.stock_counts (wh_id, as_of, product_key, code, name, qty, created_by_name)
  select p_wh, p_as_of, lower(btrim(x->>'code')), (array_agg(btrim(x->>'code')))[1], max(x->>'name'), sum((x->>'qty')::numeric), p_by
  from jsonb_array_elements(p_rows) x
  where coalesce(btrim(x->>'code'), '') <> '' and (x->>'qty') is not null
  group by lower(btrim(x->>'code'));
  get diagnostics n = row_count;
  return n;
end $$;
