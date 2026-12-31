-- Đơn POS đổi mã (VD Shopee: mã tạm lúc gửi hàng trước, sau đổi thành mã đơn thật) bị web lưu thành hai đơn.
--   * Nhận ra cùng một đơn: cùng shop, cùng số nội bộ POS (system_id), cùng giờ tạo. Dòng cập nhật mới nhất là đơn thật, các dòng cũ là dòng thừa.
--   * Dòng thừa KHÔNG bị xoá khỏi database: chuyển sang "Đã xoá" (mã 7) như đơn đã xoá trên POS, nên không vào số đơn, tồn kho, cước. Ghi nhật ký ở bảng order_id_changes.
--   * Ngày xuất kho của đơn thật lấy ngày sớm nhất trong hai dòng (hàng rời kho từ lúc còn mã cũ).
--   * Từ nay POS đổi mã thì web tự gộp ngay khi nhận đơn. Chạy lại nhiều lần không lỗi.
begin;
set local statement_timeout = '110s';
create table if not exists public.order_id_changes (
  shop_id text not null, old_id text not null, new_id text not null, system_id text not null,
  old_status int, old_shipped_at timestamptz, new_shipped_at timestamptz, changed_at timestamptz not null default now(),
  primary key (shop_id, old_id));
alter table public.order_id_changes enable row level security;
revoke all on public.order_id_changes from public, anon, authenticated;
grant select on public.order_id_changes to authenticated;
drop policy if exists order_id_changes_read on public.order_id_changes;
create policy order_id_changes_read on public.order_id_changes for select to authenticated using ((select public.has_role('admin', 'ke_toan')));

-- p_ids null: rà mọi đơn. Có p_ids: chỉ rà các đơn vừa nhận của shop đó.
create or replace function public.internal_gop_don_doi_ma(p_shop text default null, p_ids text[] default null) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  with k as materialized (
    select o.shop_id, o.inserted_at from public.orders o where p_ids is not null and o.shop_id = p_shop and o.pos_order_id = any(p_ids) and o.inserted_at is not null
    union
    select o.shop_id, o.inserted_at from public.orders o where p_ids is null and o.inserted_at is not null group by 1, 2 having count(*) > 1),
  x as (
    select o.shop_id, o.pos_order_id ma, o.status, o.shipped_at, o.raw->>'system_id' sid, o.updated_at, o.synced_at
    from k join public.orders o on o.inserted_at = k.inserted_at and o.shop_id = k.shop_id),
  r as (
    select x.*, row_number() over w i, first_value(ma) over w ma_that, first_value(shipped_at) over w ship_that
    from x where sid is not null window w as (partition by shop_id, sid order by updated_at desc nulls last, synced_at desc nulls last, ma))
  insert into public.order_id_changes as c (shop_id, old_id, new_id, system_id, old_status, old_shipped_at, new_shipped_at)
  select shop_id, ma, ma_that, sid, status, shipped_at, ship_that from r where i > 1 and coalesce(status, 0) <> 7
  on conflict (shop_id, old_id) do update set new_id = excluded.new_id, old_status = excluded.old_status, old_shipped_at = excluded.old_shipped_at, new_shipped_at = excluded.new_shipped_at, changed_at = now();
  get diagnostics n = row_count;
  if n = 0 then return 0; end if;
  update public.orders o set shipped_at = c.s
  from (select shop_id, new_id, min(old_shipped_at) s from public.order_id_changes where changed_at = now() group by 1, 2) c
  where o.shop_id = c.shop_id and o.pos_order_id = c.new_id and o.shipped_at > c.s;
  update public.orders o set raw = o.raw || '{"is_removed": true}'::jsonb
  from public.order_id_changes c
  where c.changed_at = now() and o.shop_id = c.shop_id and o.pos_order_id = c.old_id and coalesce(o.status, 0) <> 7;
  return n;
end $$;
revoke all on function public.internal_gop_don_doi_ma(text, text[]) from public, anon, authenticated;

create or replace function public.order_doi_ma_trg() returns trigger language plpgsql security definer set search_path = public as $$
declare s record;
begin
  for s in select shop_id, array_agg(pos_order_id) ids from new_rows where raw->>'system_id' is not null group by 1 order by 1 loop
    perform public.internal_gop_don_doi_ma(s.shop_id, s.ids);
  end loop;
  return null;
exception when others then raise warning 'gộp đơn đổi mã: %', sqlerrm; return null;   -- không được làm hỏng việc nhận đơn
end $$;
revoke all on function public.order_doi_ma_trg() from public, anon, authenticated;
drop trigger if exists orders_zz_doi_ma on public.orders;
create trigger orders_zz_doi_ma after insert on public.orders referencing new table as new_rows for each statement execute function public.order_doi_ma_trg();

select public.internal_gop_don_doi_ma();
commit;
select 'Đã gộp đơn đổi mã' as ket_qua, count(*) as so_dong_thua, count(*) filter (where o.status = 7) as da_chuyen_da_xoa
from public.order_id_changes c join public.orders o on o.shop_id = c.shop_id and o.pos_order_id = c.old_id;
