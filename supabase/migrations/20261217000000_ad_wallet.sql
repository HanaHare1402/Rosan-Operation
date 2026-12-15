-- Ví quảng cáo của agency (VD "Bot RBP"): agency gửi số dư + tổng chi trong ngày mỗi giờ sang web (Edge Function ad-wallet),
-- web lưu từng lần báo và tự ghi chi phí mỗi ngày vào Sổ thu chi của quỹ gắn với ví.
--   * ad_wallets: danh sách ví, quỹ nhận phiếu chi, ghi từ lúc nào. Có sẵn ví 'rbp' gắn quỹ "Bot RBP" (chưa có thì tạo, tiền USD).
--   * ad_wallet_ticks: mỗi lần agency báo (thời điểm, số dư, tổng chi trong ngày).
--   * ad_wallet_ingest(): Edge Function gọi khi nhận số liệu (kiểm mã bí mật 'ad_hook_secret' trong vault).
--   * ad_wallet_sync(): chi mỗi ngày = tổng phần tăng của "Tổng chi ngày" giữa các lần báo (giờ Việt Nam).
--     Lần báo đầu tiên chỉ làm mốc. Số giảm (agency sang ngày mới, đặt lại về 0) thì phần chi là chính số mới.
--     Mỗi ngày một phiếu chi "Chi tiền quảng cáo, MKT", batch 'Chi phí ads Bot RBP (tự động)', số đổi thì sửa tại chỗ.
--   * ad_wallet_days(): bảng theo ngày cho web (chi, số dư cuối ngày, tiền nạp phát hiện được).
--   * ad_wallet_hook_info(): admin / kế toán xem địa chỉ + mã để gửi cho agency.
-- Chạy sau 20261212080000_cash_trash.sql. Chạy lại nhiều lần không lỗi.

create table if not exists public.ad_wallets (
  id text primary key,
  name text not null,
  fund_id text references public.cash_funds(id) on delete set null,
  from_at timestamptz not null default now(),       -- chỉ ghi vào sổ từ lúc này
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists public.ad_wallet_ticks (
  wallet text not null references public.ad_wallets(id) on delete cascade,
  at timestamptz not null,
  balance numeric,
  day_spend numeric,
  raw text,
  received_at timestamptz not null default now(),
  primary key (wallet, at)
);
alter table public.ad_wallets enable row level security;
alter table public.ad_wallet_ticks enable row level security;
revoke all on public.ad_wallets, public.ad_wallet_ticks from anon, authenticated;
grant select on public.ad_wallets, public.ad_wallet_ticks to authenticated;
grant update (fund_id, from_at, active) on public.ad_wallets to authenticated;
drop policy if exists ad_wallets_read on public.ad_wallets;
create policy ad_wallets_read on public.ad_wallets for select to authenticated using ((select public.has_role('admin', 'ke_toan', 'lanh_dao')));
drop policy if exists ad_wallets_edit on public.ad_wallets;
create policy ad_wallets_edit on public.ad_wallets for update to authenticated using ((select public.has_role('admin', 'ke_toan'))) with check ((select public.has_role('admin', 'ke_toan')));
drop policy if exists ad_wallet_ticks_read on public.ad_wallet_ticks;
create policy ad_wallet_ticks_read on public.ad_wallet_ticks for select to authenticated using ((select public.has_role('admin', 'ke_toan', 'lanh_dao')));

-- Quỹ "Bot RBP" (tạo nếu chưa có) và ví 'rbp' gắn với quỹ đó.
insert into public.cash_funds (name, currency, rate, open_day)
select 'Bot RBP', 'USD', coalesce((select max(rate) from public.cash_funds where currency = 'USD'), 26000), (now() at time zone 'Asia/Ho_Chi_Minh')::date
where not exists (select 1 from public.cash_funds where lower(btrim(name)) = 'bot rbp');
insert into public.ad_wallets (id, name, fund_id)
select 'rbp', 'Bot RBP', (select id from public.cash_funds where lower(btrim(name)) = 'bot rbp' limit 1)
on conflict (id) do nothing;

-- Mã bí mật agency gửi kèm (lưu trong vault, tạo một lần).
do $$ begin
  if not exists (select 1 from vault.secrets where name = 'ad_hook_secret') then
    perform vault.create_secret(md5(random()::text || clock_timestamp()::text) || md5(random()::text), 'ad_hook_secret', 'Mã agency gửi kèm số dư ví quảng cáo');
  end if;
end $$;

create or replace function public.ad_wallet_hook_info() returns jsonb
language sql stable security definer set search_path = public, vault as $$
  select case when (select public.has_role('admin', 'ke_toan'))
    then jsonb_build_object('key', (select decrypted_secret from vault.decrypted_secrets where name = 'ad_hook_secret' limit 1)) end
$$;
revoke all on function public.ad_wallet_hook_info() from public, anon;
grant execute on function public.ad_wallet_hook_info() to authenticated;

-- Chi theo ngày từ các lần báo.
create or replace function public.ad_wallet_days(p_wallet text) returns table (day date, spend numeric, topup numeric, balance numeric, ticks int, last_at timestamptz)
language sql stable security definer set search_path = public as $$
  with w as (select * from public.ad_wallets where id = p_wallet and (auth.uid() is null or (select public.has_role('admin', 'ke_toan', 'lanh_dao')))),
  t as (
    select k.at, k.balance, k.day_spend,
           lag(k.day_spend) over (order by k.at) as ps, lag(k.balance) over (order by k.at) as pb
    from public.ad_wallet_ticks k join w on w.id = k.wallet
  ),
  d as (
    select (at at time zone 'Asia/Ho_Chi_Minh')::date as day, at, balance,
           case when ps is null or day_spend is null then 0 when day_spend >= ps then day_spend - ps else day_spend end as sp,
           pb
    from t
  )
  select day, round(sum(sp), 2),
         round(sum(case when pb is not null and balance is not null and balance - pb + sp > 0.5 then balance - pb + sp else 0 end), 2),
         (array_agg(balance order by at desc))[1], count(*)::int, max(at)
  from d group by day order by day
$$;
revoke all on function public.ad_wallet_days(text) from public, anon;
grant execute on function public.ad_wallet_days(text) to authenticated, service_role;

create or replace function public.ad_wallet_sync(p_wallet text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  tag constant text := 'Chi phí ads Bot RBP (tự động)';
  w public.ad_wallets; f public.cash_funds; n_up int := 0; n_ins int := 0; n_del int := 0; k int;
begin
  if auth.uid() is not null and not (select public.has_role('admin', 'ke_toan')) then return jsonb_build_object('skip', true); end if;
  select * into w from public.ad_wallets where id = p_wallet;
  if w.id is null or w.fund_id is null then return jsonb_build_object('skip', true, 'reason', 'no_fund'); end if;
  select * into f from public.cash_funds where id = w.fund_id;
  create temp table if not exists _aw_want (day date, amount numeric) on commit drop;
  truncate _aw_want;
  insert into _aw_want
  select d.day, d.spend from public.ad_wallet_days(p_wallet) d
  where d.day >= (w.from_at at time zone 'Asia/Ho_Chi_Minh')::date and d.spend > 0;

  update public.cash_txns t set amount = x.amount, rate = case when f.currency = 'VND' then 1 else f.rate end,
         vnd = round(x.amount * case when f.currency = 'VND' then 1 else f.rate end, 2), currency = f.currency
  from _aw_want x
  where t.batch = tag and t.fund_id = f.id and t.day = x.day and (t.amount is distinct from x.amount or t.currency is distinct from f.currency);
  get diagnostics n_up = row_count;

  insert into public.cash_txns (day, kind, cat, fund_id, note, currency, amount, rate, vnd, channel_id, batch, created_by_name)
  select x.day, 'chi', 'Chi tiền quảng cáo, MKT', f.id, 'Chi phí quảng cáo ví ' || w.name || ' (theo tin báo của agency)', f.currency, x.amount,
         case when f.currency = 'VND' then 1 else f.rate end, round(x.amount * case when f.currency = 'VND' then 1 else f.rate end, 2),
         (select id from public.channels where id = 'fb'), tag, 'Tự động (' || w.name || ')'
  from _aw_want x
  where not exists (select 1 from public.cash_txns t where t.batch = tag and t.fund_id = f.id and t.day = x.day);
  get diagnostics n_ins = row_count;

  -- Phiếu tự động của ngày không còn chi (VD đổi quỹ, đổi mốc bắt đầu).
  delete from public.cash_txns t
  where t.batch = tag and (t.fund_id <> f.id or not exists (select 1 from _aw_want x where x.day = t.day));
  get diagnostics n_del = row_count;
  return jsonb_build_object('updated', n_up, 'inserted', n_ins, 'deleted', n_del);
end $$;
revoke all on function public.ad_wallet_sync(text) from public, anon;
grant execute on function public.ad_wallet_sync(text) to authenticated, service_role;

-- Edge Function ad-wallet gọi (service role). Trả lỗi rõ ràng nếu mã sai / ví không có.
create or replace function public.ad_wallet_ingest(p_secret text, p_wallet text, p_at timestamptz, p_balance numeric, p_spend numeric, p_raw text)
returns jsonb language plpgsql security definer set search_path = public, vault as $$
declare r jsonb;
begin
  if coalesce(p_secret, '') = '' or not exists (select 1 from vault.decrypted_secrets where name = 'ad_hook_secret' and decrypted_secret = p_secret) then
    return jsonb_build_object('error', 'bad_key');
  end if;
  if not exists (select 1 from public.ad_wallets where id = p_wallet and active) then return jsonb_build_object('error', 'no_wallet'); end if;
  insert into public.ad_wallet_ticks (wallet, at, balance, day_spend, raw) values (p_wallet, p_at, p_balance, p_spend, left(p_raw, 2000))
  on conflict (wallet, at) do update set balance = excluded.balance, day_spend = excluded.day_spend, raw = excluded.raw, received_at = now();
  r := public.ad_wallet_sync(p_wallet);
  return jsonb_build_object('ok', true, 'sync', r);
end $$;
revoke all on function public.ad_wallet_ingest(text, text, timestamptz, numeric, numeric, text) from public, anon, authenticated;
grant execute on function public.ad_wallet_ingest(text, text, timestamptz, numeric, numeric, text) to service_role;

-- Thùng rác sổ thu chi: không lưu phiếu tự động (web tự ghi lại được).
create or replace function public.cash_txns_to_trash() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(old.batch, '') not like '%(tự động)' then
    insert into public.cash_txns_trash (txn_id, row, deleted_by_name)
    values (old.id, to_jsonb(old), (select coalesce(p.full_name, p.email) from public.profiles p where p.id = auth.uid()));
  end if;
  return old;
end $$;
