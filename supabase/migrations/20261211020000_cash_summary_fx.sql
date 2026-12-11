-- Dòng tiền: thêm số tiền nguyên tệ (theo tiền tệ của từng quỹ) vào cash_summary, để báo cáo hiện
-- cả "Số tiền" (USD, Peso, CNY…) lẫn "Quy đổi" VNĐ như sổ MISA. Chạy lại nhiều lần không lỗi.
-- af: số tiền theo tiền tệ của quỹ nguồn; at: theo tiền tệ của quỹ đến (dòng chuyển quỹ).
-- Giao dịch ghi đúng tiền tệ của quỹ thì lấy số nguyên tệ đã ghi; khác tiền tệ thì lấy VNĐ ÷ tỷ giá của quỹ.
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
           case when d.id is null then null when t.currency = d.currency and t.amount is not null then abs(t.amount) else t.vnd / nullif(d.rate, 0) end as at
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
