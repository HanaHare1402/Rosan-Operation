-- Dòng tiền: chuyển quỹ khác tiền tệ (VD chuyển 540.000 PHP từ quỹ J&T, quỹ AFG nhận 8.080 USD).
--   * cash_txns.amount_to: số tiền quỹ nhận được, theo tiền tệ của quỹ nhận. Trống = tự quy theo tỷ giá quỹ nhận.
--   * cash_summary: số nguyên tệ của quỹ nhận (at) lấy amount_to khi có.
--   * cash_import: nhận thêm khoá "at" (số tiền quỹ nhận) từ file.
-- Cần chạy sau 20261211000000_cash_flow.sql. Chạy lại nhiều lần không lỗi.

alter table public.cash_txns add column if not exists amount_to numeric;

create or replace function public.cash_summary(p_from date, p_to date)
returns jsonb language sql stable security definer set search_path = public as $$
  with x as (
    select t.fund_id as f, t.fund_to as ft, t.kind as k, t.cat as c,
           coalesce(t.team_id, f.team_id) as tm,
           coalesce(t.channel_id, f.channel_id) as ch,
           coalesce(t.project_id, f.project_id, tt.project_id, ft.project_id) as p,
           case when t.day < p_from then 'truoc' else to_char(t.day, 'YYYY-MM') end as m,
           t.vnd,
           case when t.currency = f.currency and t.amount is not null then abs(t.amount) else t.vnd / nullif(f.rate, 0) end as af,
           case when d.id is null then null
                when t.amount_to is not null then abs(t.amount_to)
                when t.currency = d.currency and t.amount is not null then abs(t.amount)
                else t.vnd / nullif(d.rate, 0) end as at
    from public.cash_txns t
    join public.cash_funds f on f.id = t.fund_id
    left join public.cash_funds d on d.id = t.fund_to
    left join public.teams tt on tt.id = coalesce(t.team_id, f.team_id)
    left join public.teams ft on ft.id = f.team_id
    where t.day <= p_to and not (t.day < p_from and t.day < f.open_day)   -- trước ngày số dư đầu thì đã nằm trong số dư đầu
  )
  select coalesce(jsonb_agg(jsonb_build_object('f', f, 'ft', ft, 'k', k, 'c', c, 'p', p, 't', tm, 'ch', ch, 'm', m, 'v', v, 'n', n, 'af', af, 'at', at)), '[]'::jsonb)
  from (select f, ft, k, c, p, tm, ch, m, sum(vnd) as v, count(*) as n, sum(af) as af, sum(at) as at from x group by 1, 2, 3, 4, 5, 6, 7, 8) g
  where (select public.has_role('admin', 'lanh_dao', 'ke_toan'))
$$;
revoke all on function public.cash_summary(date, date) from public, anon;
grant execute on function public.cash_summary(date, date) to authenticated;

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
  insert into public.cash_txns (day, kind, cat, fund_id, fund_to, note, currency, amount, amount_to, rate, vnd, channel_id, batch, created_by_name)
  select (x->>'d')::date, x->>'k', coalesce(x->>'c', ''), f.id, case when x->>'k' = 'chuyen' then t.id end, coalesce(x->>'n', ''),
         coalesce(nullif(x->>'cur', ''), 'VND'), (x->>'a')::numeric,
         case when x->>'k' = 'chuyen' then (nullif(x->>'at', ''))::numeric end,
         coalesce((x->>'r')::numeric, 1), abs((x->>'v')::numeric),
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
