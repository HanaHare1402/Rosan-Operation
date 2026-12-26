-- Danh sách người R&D riêng, tách khỏi danh sách nhân sự ADS.
--   * Bảng rd_people: người R&D (tên, tài khoản đăng nhập nếu có).
--   * product_groups.rd_id: người R&D phụ trách sản phẩm theo tháng (thay cột rd_staff_id cũ, cột cũ trỏ vào nhân sự ADS).
--     Cột cũ giữ nguyên để tra lại, web không dùng nữa: sau khi chạy, mọi sản phẩm là "Chưa gán" cho tới khi tải lại file.
--   * kpi_report (phần R&D) đọc theo danh sách mới. Phần KPI nhân viên ADS giữ nguyên.
-- Nhóm 1/2/3, tên tiếng Việt, ngách không đổi. Chạy lại nhiều lần không lỗi.
begin;
set local statement_timeout = '2min';

create table if not exists public.rd_people (
  id text primary key default 'rd_' || replace(gen_random_uuid()::text, '-', ''),
  name text not null check (btrim(name) <> ''),
  user_id uuid references public.profiles(id) on delete set null,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index if not exists rd_people_name on public.rd_people (lower(btrim(name)));
alter table public.rd_people enable row level security;
revoke all on public.rd_people from anon;
grant select, insert, update, delete on public.rd_people to authenticated;
drop policy if exists rd_people_read on public.rd_people;
create policy rd_people_read on public.rd_people for select to authenticated using ((select public.my_role()) is not null);
drop policy if exists rd_people_write on public.rd_people;
create policy rd_people_write on public.rd_people for all to authenticated
  using ((select public.has_role('admin','quan_ly','ke_toan','truong_rd'))) with check ((select public.has_role('admin','quan_ly','ke_toan','truong_rd')));

-- Gắn tài khoản đăng nhập = cho người đó xem KPI R&D của mình: chỉ admin được gắn.
create or replace function public.rd_people_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.name := regexp_replace(btrim(new.name), '\s+', ' ', 'g');
  if auth.uid() is not null and not public.has_role('admin')
     and new.user_id is distinct from (case when tg_op = 'UPDATE' then old.user_id end) then
    raise exception 'Chỉ admin được gắn tài khoản cho người R&D';
  end if;
  return new;
end $$;
revoke all on function public.rd_people_guard() from public, anon, authenticated;
drop trigger if exists rd_people_guard on public.rd_people;
create trigger rd_people_guard before insert or update on public.rd_people for each row execute function public.rd_people_guard();

-- Tài khoản vai trò Nhân viên R&D / Trưởng team R&D: có sẵn trong danh sách.
insert into public.rd_people (name, user_id)
select distinct on (lower(btrim(p.full_name))) btrim(p.full_name), p.id
from public.profiles p
where p.role::text in ('rd', 'truong_rd') and btrim(coalesce(p.full_name, '')) <> ''
  and not exists (select 1 from public.rd_people r where r.user_id = p.id)
order by lower(btrim(p.full_name)), p.created_at
on conflict do nothing;

-- Không xoá được người đang phụ trách sản phẩm (chỉ ngừng dùng).
alter table public.product_groups add column if not exists rd_id text references public.rd_people(id) on delete restrict;

-- KPI R&D: sửa đúng 3 chỗ trên bản đang chạy.
do $do$
declare d text := pg_get_functiondef('public.kpi_report(timestamptz,timestamptz,text,text,text,text)'::regprocedure);
  a1 text := 'select distinct on (g.product_key) g.product_key, g.grp, g.rd_staff_id';
  b1 text := 'select distinct on (g.product_key) g.product_key, g.grp, g.rd_id as rd_staff_id';
  a2 text := 'where (sc.scope = ''all'' or j.who in (select id from vis))';
  b2 text := 'where (sc.scope = ''all'' or (p_mode is distinct from ''rd'' and j.who in (select id from vis)) or (p_mode = ''rd'' and j.who in (select r.id from public.rd_people r where r.user_id = (select auth.uid()))))';
  a3 text := 'is distinct from ''rd'' or j.who = sc.staff_id)';
  b3 text := 'is distinct from ''rd'' or (p_mode is distinct from ''rd'' and j.who = sc.staff_id) or (p_mode = ''rd'' and j.who in (select r.id from public.rd_people r where r.user_id = (select auth.uid()))))';
begin
  if position(b1 in d) > 0 and position(b2 in d) > 0 and position(b3 in d) > 0 then return; end if;
  if (length(d) - length(replace(d, a1, ''))) <> length(a1) or (length(d) - length(replace(d, a2, ''))) <> length(a2) or (length(d) - length(replace(d, a3, ''))) <> length(a3) then
    raise exception 'Hàm KPI trên máy chủ khác bản dự kiến, chưa sửa gì. Gửi dòng này cho người hỗ trợ.';
  end if;
  execute replace(replace(replace(d, a1, b1), a2, b2), a3, b3);
end $do$;
commit;
notify pgrst, 'reload schema';

select (select count(*) from public.rd_people) as so_nguoi_rd,
       (select string_agg(name, ', ' order by name) from public.rd_people) as danh_sach,
       (select count(*) from public.product_groups where rd_id is not null) as san_pham_da_gan_rd,
       (select count(*) from public.product_groups where rd_staff_id is not null) as dong_gan_nham_ads_khong_dung_nua;
