-- Dòng tiền: sổ thu chi theo quỹ / tài khoản, báo cáo theo dự án, team, kênh và tổng hợp.
--   * cash_funds: quỹ / tài khoản (ví shop, ví J&T, ngân hàng, tiền mặt, agency…). Số dư đầu bằng nguyên tệ + tỷ giá,
--     tính tại đầu ngày open_day. Quỹ gắn được với dự án / team / kênh để báo cáo theo phạm vi.
--   * cash_txns: mỗi giao dịch một dòng (thu / chi / chuyển quỹ). vnd là số đã quy đổi. Dự án / team / kênh của dòng
--     để trống thì lấy theo quỹ. batch = tên file đã tải lên (nhập tay để trống).
--   * cash_summary(): cộng sẵn theo quỹ, loại, hạng mục, phạm vi và tháng để trang web lọc nhanh.
-- Chỉ admin, ban lãnh đạo, kế toán xem; admin và kế toán ghi. Chạy lại nhiều lần không lỗi.

create table if not exists public.cash_funds (
  id text primary key default gen_random_uuid()::text,
  name text not null unique,
  currency text not null default 'VND',
  rate numeric not null default 1,                 -- tỷ giá quy đổi số dư đầu ra VNĐ
  open_amount numeric,                             -- số dư đầu (nguyên tệ); null = chưa nhập
  open_day date not null default date '2026-11-01',-- số dư đầu là số tại đầu ngày này
  project_id text references public.projects(id) on delete set null,
  team_id text references public.teams(id) on delete set null,
  channel_id text references public.channels(id) on delete set null,
  active boolean not null default true,
  sort int not null default 0,
  note text not null default '',
  created_at timestamptz not null default now()
);

create table if not exists public.cash_txns (
  id bigint generated always as identity primary key,
  day date not null,
  kind text not null check (kind in ('thu', 'chi', 'chuyen')),
  cat text not null default '',                    -- hạng mục thu / chi
  fund_id text not null references public.cash_funds(id) on delete restrict,
  fund_to text references public.cash_funds(id) on delete restrict,   -- chỉ dùng khi chuyển quỹ
  note text not null default '',
  currency text not null default 'VND',
  amount numeric,                                  -- số tiền nguyên tệ
  rate numeric not null default 1,
  vnd numeric not null,                            -- số tiền quy đổi VNĐ (luôn dương)
  project_id text references public.projects(id) on delete set null,
  team_id text references public.teams(id) on delete set null,
  channel_id text references public.channels(id) on delete set null,
  batch text,
  created_by uuid default auth.uid(),
  created_by_name text,
  created_at timestamptz not null default now(),
  constraint cash_txns_to check ((kind = 'chuyen') = (fund_to is not null))
);
create index if not exists cash_txns_day on public.cash_txns (day);
create index if not exists cash_txns_fund on public.cash_txns (fund_id, day);
create index if not exists cash_txns_fund_to on public.cash_txns (fund_to, day) where fund_to is not null;
create index if not exists cash_txns_batch on public.cash_txns (batch) where batch is not null;

alter table public.cash_funds enable row level security;
alter table public.cash_txns enable row level security;
revoke all on public.cash_funds, public.cash_txns from anon, authenticated;
grant select, insert, update, delete on public.cash_funds, public.cash_txns to authenticated;

drop policy if exists cash_funds_read on public.cash_funds;
create policy cash_funds_read on public.cash_funds for select to authenticated
  using ((select public.has_role('admin', 'lanh_dao', 'ke_toan')));
drop policy if exists cash_funds_write on public.cash_funds;
create policy cash_funds_write on public.cash_funds for all to authenticated
  using ((select public.has_role('admin', 'ke_toan'))) with check ((select public.has_role('admin', 'ke_toan')));
drop policy if exists cash_txns_read on public.cash_txns;
create policy cash_txns_read on public.cash_txns for select to authenticated
  using ((select public.has_role('admin', 'lanh_dao', 'ke_toan')));
drop policy if exists cash_txns_write on public.cash_txns;
create policy cash_txns_write on public.cash_txns for all to authenticated
  using ((select public.has_role('admin', 'ke_toan'))) with check ((select public.has_role('admin', 'ke_toan')));

-- Số liệu gom sẵn cho trang báo cáo.
--   m = 'YYYY-MM' cho dòng trong kỳ [p_from, p_to], m = 'truoc' cho dòng trước kỳ (để tính số dư đầu kỳ).
--   p, t, ch: dự án / team / kênh thực tế (của dòng, nếu trống thì của quỹ; dự án suy ra từ team nếu cần).
create or replace function public.cash_summary(p_from date, p_to date)
returns jsonb language sql stable security definer set search_path = public as $$
  with x as (
    select t.fund_id as f, t.fund_to as ft, t.kind as k, t.cat as c,
           coalesce(t.team_id, f.team_id) as tm,
           coalesce(t.channel_id, f.channel_id) as ch,
           coalesce(t.project_id, f.project_id, tt.project_id, ft.project_id) as p,
           case when t.day < p_from then 'truoc' else to_char(t.day, 'YYYY-MM') end as m,
           t.vnd
    from public.cash_txns t
    join public.cash_funds f on f.id = t.fund_id
    left join public.teams tt on tt.id = coalesce(t.team_id, f.team_id)
    left join public.teams ft on ft.id = f.team_id
    where t.day <= p_to and not (t.day < p_from and t.day < f.open_day)   -- trước ngày số dư đầu thì đã nằm trong số dư đầu
  )
  select coalesce(jsonb_agg(jsonb_build_object('f', f, 'ft', ft, 'k', k, 'c', c, 'p', p, 't', tm, 'ch', ch, 'm', m, 'v', v, 'n', n)), '[]'::jsonb)
  from (select f, ft, k, c, p, tm, ch, m, sum(vnd) as v, count(*) as n from x group by 1, 2, 3, 4, 5, 6, 7, 8) g
  where (select public.has_role('admin', 'lanh_dao', 'ke_toan'))
$$;
revoke all on function public.cash_summary(date, date) from public, anon;
grant execute on function public.cash_summary(date, date) to authenticated;

-- Tải sổ thu chi từ file: tạo quỹ còn thiếu theo tên, rồi thêm các dòng (≤ 2.000 dòng mỗi lần gọi).
-- p_rows: [{d: ngày, k: thu|chi|chuyen, c: hạng mục, f: tên quỹ nguồn, t: tên quỹ đến, n: diễn giải,
--           cur: tiền tệ, a: số tiền nguyên tệ, r: tỷ giá, v: số VNĐ, ch: id kênh}]
create or replace function public.cash_import(p_batch text, p_rows jsonb, p_by text default null)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'ke_toan') then raise exception 'Chỉ admin hoặc kế toán được tải sổ thu chi'; end if;
  insert into public.cash_funds (name)
  select distinct btrim(nm) from (
    select x->>'f' as nm from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) x
    union select x->>'t' from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) x
  ) s where coalesce(btrim(nm), '') <> ''
  on conflict (name) do nothing;
  insert into public.cash_txns (day, kind, cat, fund_id, fund_to, note, currency, amount, rate, vnd, channel_id, batch, created_by_name)
  select (x->>'d')::date, x->>'k', coalesce(x->>'c', ''), f.id, case when x->>'k' = 'chuyen' then t.id end, coalesce(x->>'n', ''),
         coalesce(nullif(x->>'cur', ''), 'VND'), (x->>'a')::numeric, coalesce((x->>'r')::numeric, 1), abs((x->>'v')::numeric),
         (select c.id from public.channels c where c.id = x->>'ch'), p_batch, p_by
  from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) x
  join public.cash_funds f on f.name = btrim(x->>'f')
  left join public.cash_funds t on t.name = btrim(x->>'t')
  where x->>'k' in ('thu', 'chi', 'chuyen') and (x->>'v') is not null and (x->>'k' <> 'chuyen' or t.id is not null);
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.cash_import(text, jsonb, text) from public, anon;
grant execute on function public.cash_import(text, jsonb, text) to authenticated;

-- Xoá các dòng đã tải từ file trong khoảng ngày (để tải lại file đã sửa). Dòng nhập tay giữ nguyên.
create or replace function public.cash_delete_imported(p_from date, p_to date)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'ke_toan') then raise exception 'Chỉ admin hoặc kế toán được xoá'; end if;
  delete from public.cash_txns where batch is not null and day between p_from and p_to;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.cash_delete_imported(date, date) from public, anon;
grant execute on function public.cash_delete_imported(date, date) to authenticated;

-- Số dư đầu các quỹ từ file (sheet "Tồn đầu"): [{name, cur, a, r}]. a trống thì để trống (chưa nhập).
create or replace function public.cash_funds_open(p_rows jsonb, p_day date)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'ke_toan') then raise exception 'Chỉ admin hoặc kế toán được sửa quỹ'; end if;
  insert into public.cash_funds (name, currency, rate, open_amount, open_day)
  select btrim(x->>'name'), coalesce(nullif(btrim(x->>'cur'), ''), 'VND'), coalesce((x->>'r')::numeric, 1), (x->>'a')::numeric, p_day
  from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) x
  where coalesce(btrim(x->>'name'), '') <> ''
  on conflict (name) do update set currency = excluded.currency, rate = excluded.rate, open_amount = excluded.open_amount, open_day = excluded.open_day;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.cash_funds_open(jsonb, date) from public, anon;
grant execute on function public.cash_funds_open(jsonb, date) to authenticated;
