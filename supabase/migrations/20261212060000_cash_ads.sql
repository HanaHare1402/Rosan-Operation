-- Dòng tiền: kéo chi phí quảng cáo Facebook về mục chi của một quỹ (VD Agency ROSAN (EU) trả tiền ads).
--   * cash_funds.ads_accounts: các tài khoản quảng cáo Facebook (act_…) mà quỹ này trả tiền.
--   * cash_funds.ads_from: tính chi phí ads từ ngày này (để trống = từ ngày số dư đầu của quỹ).
--   * cash_ads_sync(): mỗi ngày một phiếu chi "Chi tiền quảng cáo, MKT" = tổng chi phí Facebook của các tài khoản đó
--     (số lấy từ fb_campaign_spend, giống thẻ Facebook). Ngày nào số đổi thì sửa, tài khoản bỏ gắn thì xoá phiếu.
--     Phiếu tự động có batch 'Chi phí ads Facebook (tự động)'. Tiền khác tiền của quỹ thì quy qua ad_rate_vnd.
-- Chạy sau 20261212050000_fb_check.sql. Chạy lại nhiều lần không lỗi.

alter table public.cash_funds add column if not exists ads_accounts text[] not null default '{}';
alter table public.cash_funds add column if not exists ads_from date;

create or replace function public.cash_ads_sync() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  tag constant text := 'Chi phí ads Facebook (tự động)';
  n_del int := 0; n_ins int := 0; k int;
begin
  if not (select public.has_role('admin', 'ke_toan')) then return jsonb_build_object('skip', true); end if;

  create temp table if not exists _ads_want (fund_id text, day date, amount numeric, rate numeric, cur text, note text) on commit drop;
  truncate _ads_want;
  insert into _ads_want
  select f.id, s.day,
         round(sum(s.spend * case when upper(s.currency) = upper(f.currency) or (upper(s.currency) = 'PHP' and f.currency = 'Peso') then 1
                                  else public.ad_rate_vnd(s.currency, s.day) / nullif(case when f.currency = 'VND' then 1 else f.rate end, 0) end), 2),
         case when f.currency = 'VND' then 1 else f.rate end, f.currency,
         'Chi phí quảng cáo Facebook: ' || string_agg(distinct coalesce(a.name, s.account_id), ', ')
  from public.cash_funds f
  join public.fb_campaign_spend s on s.account_id = any(f.ads_accounts) and s.day >= coalesce(f.ads_from, f.open_day)
  left join public.fb_ad_accounts a on a.id = s.account_id
  where cardinality(f.ads_accounts) > 0
  group by f.id, s.day, f.currency, f.rate
  having sum(s.spend) > 0;

  -- Xoá phiếu tự động không còn đúng (số đổi, ngày không còn chi, quỹ bỏ gắn tài khoản).
  delete from public.cash_txns t
  where t.batch = tag
    and not exists (select 1 from _ads_want w where w.fund_id = t.fund_id and w.day = t.day and w.amount = t.amount and w.rate = t.rate and w.note = t.note);
  get diagnostics n_del = row_count;

  insert into public.cash_txns (day, kind, cat, fund_id, note, currency, amount, rate, vnd, channel_id, batch, created_by_name)
  select w.day, 'chi', 'Chi tiền quảng cáo, MKT', w.fund_id, w.note, w.cur, w.amount, w.rate, round(w.amount * w.rate, 2),
         (select id from public.channels where id = 'fb'), tag, 'Tự động (Facebook)'
  from _ads_want w
  where not exists (select 1 from public.cash_txns t where t.batch = tag and t.fund_id = w.fund_id and t.day = w.day);
  get diagnostics n_ins = row_count;

  return jsonb_build_object('deleted', n_del, 'inserted', n_ins);
end $$;
revoke all on function public.cash_ads_sync() from public, anon;
grant execute on function public.cash_ads_sync() to authenticated;
