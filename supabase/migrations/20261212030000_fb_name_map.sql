-- Chi phí Facebook: gán theo TÊN thay vì từng chiến dịch.
--   * fb_name_map: "Phong" → nhân sự X, "Gel cọ nồi" → sản phẩm Y. Lưu một lần, mọi chiến dịch có tên đó tự nhận.
--   * fb_name_set / fb_name_del: lưu / xoá quy tắc tên (admin, quản lý, kế toán).
--   * fb_resolve: tách tên chiến dịch cả khi gạch nối chỉ có khoảng trắng một bên ("Hải LV -vít nở hoa");
--     nhân sự: quy tắc tên → tên / tên POS → tên gọi (chữ cuối của họ tên, VD "Phong") nếu chỉ một người;
--     sản phẩm: quy tắc tên → tên tiếng Việt → tên POS. Gán từng chiến dịch (fb_campaign_map) vẫn ưu tiên nhất.
-- Cần chạy sau 20261212010000_fb_resolve_fast.sql. Chạy lại nhiều lần không lỗi.

create table if not exists public.fb_name_map (
  kind text not null check (kind in ('staff', 'product')),
  k text not null,                       -- tên đã chuẩn hoá (fb_norm)
  name text not null,                    -- tên như trong chiến dịch
  staff_id text references public.staff(id) on delete cascade,
  product_key text,
  product_name text,
  updated_by_name text,
  updated_at timestamptz not null default now(),
  primary key (kind, k)
);
alter table public.fb_name_map enable row level security;
grant select on public.fb_name_map to authenticated;
drop policy if exists fb_name_read on public.fb_name_map;
create policy fb_name_read on public.fb_name_map for select to authenticated
  using ((select public.has_role('admin', 'quan_ly', 'ke_toan', 'lanh_dao')));

create or replace function public.fb_name_set(p_kind text, p_name text, p_staff text, p_product_key text, p_product_name text, p_by text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not (select public.has_role('admin', 'quan_ly', 'ke_toan')) then raise exception 'Chỉ admin, quản lý hoặc kế toán được gán'; end if;
  if coalesce(public.fb_norm(p_name), '') = '' then raise exception 'Thiếu tên'; end if;
  if p_kind = 'staff' and not exists (select 1 from public.staff s where s.id = p_staff) then raise exception 'Không thấy nhân sự'; end if;
  if p_kind = 'product' and coalesce(btrim(p_product_key), '') = '' then raise exception 'Thiếu sản phẩm'; end if;
  insert into public.fb_name_map (kind, k, name, staff_id, product_key, product_name, updated_by_name, updated_at)
  values (p_kind, public.fb_norm(p_name), btrim(p_name), case when p_kind = 'staff' then p_staff end,
          case when p_kind = 'product' then p_product_key end, case when p_kind = 'product' then p_product_name end, p_by, now())
  on conflict (kind, k) do update set name = excluded.name, staff_id = excluded.staff_id, product_key = excluded.product_key,
    product_name = excluded.product_name, updated_by_name = excluded.updated_by_name, updated_at = now();
end $$;
revoke all on function public.fb_name_set(text, text, text, text, text, text) from public, anon;
grant execute on function public.fb_name_set(text, text, text, text, text, text) to authenticated;

create or replace function public.fb_name_del(p_kind text, p_k text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not (select public.has_role('admin', 'quan_ly', 'ke_toan')) then raise exception 'Chỉ admin, quản lý hoặc kế toán được xoá'; end if;
  delete from public.fb_name_map where kind = p_kind and k = p_k;
end $$;
revoke all on function public.fb_name_del(text, text) from public, anon;
grant execute on function public.fb_name_del(text, text) to authenticated;

create or replace function public.fb_resolve(p_from date, p_to date)
returns table (campaign_id text, campaign_name text, account_id text, day date, spend numeric, currency text,
               staff_id text, product_key text, product_name text, skip boolean, mapped boolean, part1 text, part2 text)
language sql stable security definer set search_path = public as $$
  with c as materialized (
    select s.campaign_id, s.campaign_name, s.account_id, s.day, s.spend, s.currency,
           btrim(p.parts[1]) as part1, btrim(p.parts[2]) as part2,
           public.fb_norm(p.parts[1]) as k1, public.fb_norm(p.parts[2]) as k2
    from public.fb_campaign_spend s
    cross join lateral (select regexp_split_to_array(btrim(s.campaign_name), '\s+-\s*|\s*-\s+') as parts) p
    where s.day between p_from and p_to and s.spend > 0
  ), st as (
    select x.k, min(x.id) as id from (
      select s.id, public.fb_norm(s.name) as k from public.staff s where s.active
      union select s.id, public.fb_norm(n) from public.staff s cross join unnest(s.pos_names) n where s.active
    ) x group by x.k having count(distinct x.id) = 1
  ), sg as (   -- tên gọi: chữ cuối của họ tên
    select x.k, min(x.id) as id from (
      select s.id, public.fb_norm(substring(btrim(s.name) from '(\S+)$')) as k from public.staff s where s.active
    ) x where x.k <> '' group by x.k having count(distinct x.id) = 1
  ), pn as (
    select x.k, min(x.product_key) as product_key from (
      select n.product_key, public.fb_norm(n.name_vi) as k from public.product_names n where coalesce(btrim(n.name_vi), '') <> ''
    ) x group by x.k having count(distinct x.product_key) = 1
  ), ak as (
    select distinct a.product_key from public.ad_spend a where a.product_key in (select distinct c.k2 from c)
  )
  select c.campaign_id, c.campaign_name, c.account_id, c.day, c.spend, c.currency,
         case when m.campaign_id is not null then m.staff_id else coalesce(ns.staff_id, st.id, sg.id) end,
         case when m.campaign_id is not null then m.product_key else coalesce(np.product_key, pn.product_key, ak.product_key) end,
         coalesce(m.product_name, np.product_name), coalesce(m.skip, false), m.campaign_id is not null, c.part1, c.part2
  from c
  left join public.fb_campaign_map m on m.campaign_id = c.campaign_id
  left join public.fb_name_map ns on ns.kind = 'staff' and ns.k = c.k1
  left join public.fb_name_map np on np.kind = 'product' and np.k = c.k2
  left join st on st.k = c.k1
  left join sg on sg.k = c.k1
  left join pn on pn.k = c.k2
  left join ak on ak.product_key = c.k2
$$;
revoke all on function public.fb_resolve(date, date) from public, anon;
grant execute on function public.fb_resolve(date, date) to authenticated, service_role;
