-- Gộp 2 quỹ trùng nhau (VD "Gearova.store" và "gearova.store") thành 1. Dùng ở Dòng tiền → Quỹ → Sửa quỹ → "Gộp vào quỹ khác".
-- cash_fund_merge(quỹ bỏ, quỹ giữ):
--   * mọi giao dịch thu / chi / chuyển quỹ của quỹ bỏ chuyển sang quỹ giữ (lịch sử sửa của từng giao dịch tự ghi lại);
--   * số dư đầu: quỹ giữ chưa có thì lấy của quỹ bỏ; cả hai cùng có và cùng ngày thì cộng lại; khác ngày thì dừng, nhờ sửa
--     cho cùng ngày trước;
--   * tài khoản quảng cáo Facebook, ví quảng cáo, quỹ tỷ giá đang trỏ vào quỹ bỏ chuyển sang quỹ giữ;
--   * cuối cùng xoá quỹ bỏ (đã hết giao dịch).
-- Chỉ admin và kế toán. Hai quỹ phải cùng loại tiền. Làm trong một lần: lỗi ở bước nào thì không thay đổi gì.
-- Chạy lại nhiều lần không lỗi.

begin;

create or replace function public.cash_fund_merge(p_from text, p_into text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.cash_funds; b public.cash_funds; n1 int; n2 int; n_self int; has_ads boolean;
begin
  if not public.has_role('admin', 'ke_toan') then raise exception 'Chỉ kế toán hoặc admin được gộp quỹ.' using errcode = '42501'; end if;
  if p_from is null or p_into is null or p_from = p_into then raise exception 'Chọn hai quỹ khác nhau.'; end if;
  select * into a from public.cash_funds where id = p_from for update;
  select * into b from public.cash_funds where id = p_into for update;
  if a.id is null or b.id is null then raise exception 'Không tìm thấy quỹ (có thể đã bị xoá). Tải lại trang rồi thử lại.'; end if;
  if a.currency <> b.currency then
    raise exception 'Quỹ "%" dùng %, quỹ "%" dùng % — chỉ gộp được hai quỹ cùng loại tiền.', a.name, a.currency, b.name, b.currency;
  end if;
  if a.open_amount is not null and b.open_amount is not null and a.open_day <> b.open_day then
    raise exception 'Hai quỹ có số dư đầu ở hai ngày khác nhau (% và %). Sửa số dư đầu của một quỹ cho cùng ngày rồi gộp.',
      to_char(a.open_day, 'DD/MM/YYYY'), to_char(b.open_day, 'DD/MM/YYYY');
  end if;

  -- Chuyển quỹ giữa chính hai quỹ này sẽ thành "chuyển trong cùng quỹ" (không đổi số dư): đếm để báo.
  select count(*) into n_self from public.cash_txns
   where kind = 'chuyen' and ((fund_id = p_from and fund_to = p_into) or (fund_id = p_into and fund_to = p_from));

  update public.cash_txns set fund_id = p_into where fund_id = p_from;
  get diagnostics n1 = row_count;
  update public.cash_txns set fund_to = p_into where fund_to = p_from;
  get diagnostics n2 = row_count;

  -- Số dư đầu.
  if a.open_amount is not null then
    update public.cash_funds set open_amount = coalesce(b.open_amount, 0) + a.open_amount,
                                 open_day = case when b.open_amount is null then a.open_day else b.open_day end,
                                 rate = case when b.open_amount is null then a.rate else b.rate end
     where id = p_into;
  end if;
  -- Tài khoản quảng cáo Facebook của quỹ (nếu database có phần này).
  select exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'cash_funds' and column_name = 'ads_accounts') into has_ads;
  if has_ads then
    execute 'update public.cash_funds g set ads_accounts = array(select distinct x from unnest(g.ads_accounts || (select f.ads_accounts from public.cash_funds f where f.id = $1)) x),
               ads_from = least(g.ads_from, (select f.ads_from from public.cash_funds f where f.id = $1)) where g.id = $2' using p_from, p_into;
  end if;
  if to_regclass('public.ad_wallets') is not null then
    execute 'update public.ad_wallets set fund_id = $2 where fund_id = $1' using p_from, p_into;
  end if;
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'fx_currencies' and column_name = 'src_fund') then
    execute 'update public.fx_currencies set src_fund = $2 where src_fund = $1' using p_from, p_into;
  end if;

  delete from public.cash_funds where id = p_from;
  return jsonb_build_object('moved', n1 + n2, 'self_transfer', n_self, 'kept', b.name, 'removed', a.name);
end $$;
revoke all on function public.cash_fund_merge(text, text) from public, anon;
grant execute on function public.cash_fund_merge(text, text) to authenticated;

commit;
notify pgrst, 'reload schema';
