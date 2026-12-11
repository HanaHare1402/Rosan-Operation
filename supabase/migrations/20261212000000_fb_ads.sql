-- Chi phí quảng cáo Facebook tự lấy về (function fb-ads, token FB_ACCESS_TOKEN ở Edge Function Secrets).
--   * fb_ad_accounts: các tài khoản quảng cáo token xem được (tự tìm), múi giờ, tiền tệ, lần lấy gần nhất.
--   * fb_campaign_spend: chi phí từng chiến dịch theo ngày (ngày theo múi giờ của tài khoản).
--   * fb_campaign_map: gán tay chiến dịch → nhân sự + sản phẩm khi tên chiến dịch không đọc được (hoặc bỏ qua).
--   * fb_apply(từ, đến): ghi lại chi phí kênh Facebook ('fb') trong ad_spend từ số Facebook:
--     tên chiến dịch "Nhân sự - Tên sản phẩm (tiếng Việt hoặc tên POS) - …"; số Facebook thay số nhập tay kênh Facebook.
-- Chạy lại nhiều lần không lỗi.

create table if not exists public.fb_ad_accounts (
  id text primary key,                 -- act_123…
  name text,
  currency text,
  timezone text,
  status int,
  active boolean not null default true,
  last_synced_at timestamptz,
  last_error text,
  updated_at timestamptz not null default now()
);

create table if not exists public.fb_campaign_spend (
  campaign_id text not null,
  day date not null,
  account_id text not null,
  campaign_name text not null default '',
  spend numeric not null default 0,
  currency text not null default 'USD',
  fetched_at timestamptz not null default now(),
  primary key (campaign_id, day)
);
create index if not exists fb_campaign_spend_day on public.fb_campaign_spend (day);
create index if not exists fb_campaign_spend_acc on public.fb_campaign_spend (account_id, day);

create table if not exists public.fb_campaign_map (
  campaign_id text primary key,
  staff_id text references public.staff(id) on delete set null,
  product_key text,
  product_name text,
  skip boolean not null default false,
  updated_by_name text,
  updated_at timestamptz not null default now()
);

create table if not exists public.fb_sync_state (
  id int primary key default 1 check (id = 1),
  last_run_at timestamptz,
  last_ok_at timestamptz,
  range_from date,
  range_to date,
  message text,
  accounts int,
  rows int
);
insert into public.fb_sync_state (id) values (1) on conflict (id) do nothing;

alter table public.fb_ad_accounts enable row level security;
alter table public.fb_campaign_spend enable row level security;
alter table public.fb_campaign_map enable row level security;
alter table public.fb_sync_state enable row level security;
grant select on public.fb_ad_accounts, public.fb_campaign_spend, public.fb_sync_state to authenticated;
grant select, insert, update, delete on public.fb_campaign_map to authenticated;

drop policy if exists fb_acc_read on public.fb_ad_accounts;
create policy fb_acc_read on public.fb_ad_accounts for select to authenticated
  using ((select public.has_role('admin', 'quan_ly', 'ke_toan', 'lanh_dao')));
drop policy if exists fb_spend_read on public.fb_campaign_spend;
create policy fb_spend_read on public.fb_campaign_spend for select to authenticated
  using ((select public.has_role('admin', 'quan_ly', 'ke_toan', 'lanh_dao')));
drop policy if exists fb_state_read on public.fb_sync_state;
create policy fb_state_read on public.fb_sync_state for select to authenticated
  using ((select public.has_role('admin', 'quan_ly', 'ke_toan', 'lanh_dao')));
drop policy if exists fb_map_read on public.fb_campaign_map;
create policy fb_map_read on public.fb_campaign_map for select to authenticated
  using ((select public.has_role('admin', 'quan_ly', 'ke_toan', 'lanh_dao')));
drop policy if exists fb_map_write on public.fb_campaign_map;
create policy fb_map_write on public.fb_campaign_map for all to authenticated
  using ((select public.has_role('admin', 'quan_ly', 'ke_toan')))
  with check ((select public.has_role('admin', 'quan_ly', 'ke_toan')));

-- Chuẩn hoá chữ để so tên: chữ thường, bỏ khoảng trắng thừa.
create or replace function public.fb_norm(p text) returns text
language sql immutable as $$ select lower(btrim(regexp_replace(coalesce(p, ''), '\s+', ' ', 'g'))) $$;

-- Đọc tên chiến dịch: phần 1 = nhân sự (tên hoặc tên trên POS), phần 2 = sản phẩm (tên tiếng Việt hoặc tên POS).
-- Gán tay (fb_campaign_map) được ưu tiên. Trùng nhiều nhân sự / sản phẩm thì để trống (vào danh sách chưa gán).
create or replace function public.fb_resolve(p_from date, p_to date)
returns table (campaign_id text, campaign_name text, account_id text, day date, spend numeric, currency text,
               staff_id text, product_key text, product_name text, skip boolean, mapped boolean, part1 text, part2 text)
language sql stable security definer set search_path = public as $$
  with c as (
    select s.*, regexp_split_to_array(btrim(s.campaign_name), '\s+-\s+') as parts
    from public.fb_campaign_spend s where s.day between p_from and p_to and s.spend > 0
  ), st as (
    select s.id, public.fb_norm(s.name) as k from public.staff s where s.active
    union select s.id, public.fb_norm(x) from public.staff s cross join unnest(s.pos_names) x where s.active
  ), pn as (
    select n.product_key, public.fb_norm(n.name_vi) as k from public.product_names n where coalesce(btrim(n.name_vi), '') <> ''
  )
  select c.campaign_id, c.campaign_name, c.account_id, c.day, c.spend, c.currency,
         case when m.campaign_id is not null then m.staff_id
              else (select case when count(distinct st.id) = 1 then min(st.id) end from st where st.k = public.fb_norm(c.parts[1])) end,
         case when m.campaign_id is not null then m.product_key
              else coalesce((select case when count(distinct pn.product_key) = 1 then min(pn.product_key) end from pn where pn.k = public.fb_norm(c.parts[2])),
                            (select a.product_key from public.ad_spend a where a.product_key = public.fb_norm(c.parts[2]) limit 1)) end,
         m.product_name,
         coalesce(m.skip, false), m.campaign_id is not null, c.parts[1], c.parts[2]
  from c left join public.fb_campaign_map m on m.campaign_id = c.campaign_id
$$;
revoke all on function public.fb_resolve(date, date) from public, anon;
grant execute on function public.fb_resolve(date, date) to authenticated, service_role;

-- Chiến dịch có chi tiêu nhưng chưa biết của ai / sản phẩm nào (để gán tay).
create or replace function public.fb_unmatched(p_from date, p_to date)
returns table (campaign_id text, campaign_name text, account_id text, spend numeric, currency text, days bigint,
               staff_id text, product_key text, part1 text, part2 text)
language sql stable security definer set search_path = public as $$
  select r.campaign_id, max(r.campaign_name), max(r.account_id), sum(r.spend), max(r.currency), count(*),
         max(r.staff_id), max(r.product_key), max(r.part1), max(r.part2)
  from public.fb_resolve(p_from, p_to) r
  where not r.skip and (r.staff_id is null or r.product_key is null)
    and (select public.has_role('admin', 'quan_ly', 'ke_toan', 'lanh_dao'))
  group by r.campaign_id
  order by sum(r.spend) desc
$$;
revoke all on function public.fb_unmatched(date, date) from public, anon;
grant execute on function public.fb_unmatched(date, date) to authenticated;

-- Ghi chi phí kênh Facebook vào ad_spend cho khoảng ngày: xoá số kênh 'fb' cũ (kể cả nhập tay) rồi ghi số Facebook.
-- Tiền khác USD quy ra USD theo tỷ giá (ad_rate_vnd). Chỉ function fb-ads (service role) gọi.
create or replace function public.fb_apply(p_from date, p_to date) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n_del int; n_ins int; n_un int;
begin
  set local statement_timeout = '60s';
  delete from public.ad_spend where channel_id = 'fb' and day between p_from and p_to;
  get diagnostics n_del = row_count;
  insert into public.ad_spend (day, staff_id, product_key, product_name, channel_id, currency, amount, usd)
  select r.day, r.staff_id, r.product_key,
         coalesce(max(r.product_name), (select a.product_name from public.ad_spend a where a.product_key = r.product_key and a.product_name <> '' limit 1), r.product_key),
         'fb', 'USD',
         round(sum(case when upper(r.currency) = 'USD' then r.spend
                        else r.spend * coalesce(public.ad_rate_vnd(r.currency, r.day), 0) / nullif(public.ad_rate_vnd('USD', r.day), 0) end), 4),
         round(sum(case when upper(r.currency) = 'USD' then r.spend
                        else r.spend * coalesce(public.ad_rate_vnd(r.currency, r.day), 0) / nullif(public.ad_rate_vnd('USD', r.day), 0) end), 4)
  from public.fb_resolve(p_from, p_to) r
  where not r.skip and r.staff_id is not null and r.product_key is not null
    and exists (select 1 from public.staff s where s.id = r.staff_id)
  group by r.day, r.staff_id, r.product_key
  having sum(r.spend) > 0;
  get diagnostics n_ins = row_count;
  select count(distinct campaign_id) into n_un from public.fb_resolve(p_from, p_to) r
  where not r.skip and (r.staff_id is null or r.product_key is null);
  return jsonb_build_object('deleted', n_del, 'inserted', n_ins, 'unmatched', n_un);
end $$;
revoke all on function public.fb_apply(date, date) from public, anon, authenticated;
grant execute on function public.fb_apply(date, date) to service_role;
