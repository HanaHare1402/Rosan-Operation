-- Đối chiếu chi phí Facebook: mỗi tài khoản quảng cáo, trong khoảng ngày,
--   * fb: tổng chi tiêu Facebook trả về (tiền của tài khoản) — so với cột "Số tiền đã chi tiêu" trong Ads Manager;
--   * da_gan: phần đã gán nhân sự + sản phẩm (đã vào chi phí ads trên web);
--   * bo_qua: chiến dịch đã bấm "Bỏ qua"; chua_gan: còn lại.
-- Kèm tổng chi phí kênh Facebook đang ghi trên web (USD) để so với phần đã gán quy ra USD.
-- Chạy lại nhiều lần không lỗi.

create or replace function public.fb_check(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare res jsonb;
begin
  if not (select public.has_role('admin', 'quan_ly', 'ke_toan', 'lanh_dao')) then raise exception 'Không có quyền xem'; end if;
  with r as materialized (
    select x.*, (not x.skip and x.staff_id is not null and x.product_key is not null
                 and exists (select 1 from public.staff s where s.id = x.staff_id)) as ok
    from public.fb_resolve(p_from, p_to) x
  ), a as (
    select r.account_id, max(r.currency) as currency, sum(r.spend) as fb,
           sum(r.spend) filter (where r.ok) as da_gan,
           sum(r.spend) filter (where r.skip) as bo_qua,
           sum(r.spend) filter (where not r.skip and not r.ok) as chua_gan,
           count(distinct r.campaign_id) as camps, max(r.day) as last_day,
           sum(case when r.ok then case when upper(r.currency) = 'USD' then r.spend
                 else r.spend * coalesce(public.ad_rate_vnd(r.currency, r.day), 0) / nullif(public.ad_rate_vnd('USD', r.day), 0) end end) as gan_usd
    from r group by r.account_id
  )
  select jsonb_build_object(
    'accounts', coalesce((select jsonb_agg(jsonb_build_object(
        'id', coalesce(c.id, a.account_id), 'name', c.name, 'currency', coalesce(a.currency, c.currency), 'timezone', c.timezone,
        'active', coalesce(c.active, true), 'last_synced_at', c.last_synced_at, 'last_error', c.last_error,
        'fb', coalesce(a.fb, 0), 'da_gan', coalesce(a.da_gan, 0), 'bo_qua', coalesce(a.bo_qua, 0), 'chua_gan', coalesce(a.chua_gan, 0),
        'camps', coalesce(a.camps, 0), 'last_day', a.last_day) order by coalesce(a.fb, 0) desc, c.name)
      from a full join public.fb_ad_accounts c on c.id = a.account_id), '[]'::jsonb),
    'gan_usd', coalesce((select sum(gan_usd) from a), 0),
    'web_usd', coalesce((select sum(s.usd) from public.ad_spend s where s.channel_id = 'fb' and s.day between p_from and p_to), 0)
  ) into res;
  return res;
end $$;
revoke all on function public.fb_check(date, date) from public, anon;
grant execute on function public.fb_check(date, date) to authenticated;
