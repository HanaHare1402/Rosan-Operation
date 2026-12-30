-- Công nợ bán hàng: chi phí vận chuyển J&T - Phi = dòng 1 + 3 của KQKD (thị trường Philippines, kênh Facebook + Mess, không gồm Shopee, TikTok).
--   * Web lấy cước theo từng đợt 7 ngày (cùng nguồn với KQKD), nên phần tự tính ở đây chỉ trả phải thu và đã trả: nhanh, không quá giờ.
--   * Chốt tháng lưu luôn chi phí vận chuyển. Thuận Phong: "Đã trả" tự lấy từ Sổ thu chi.
-- Thay cho ba file 20261224030000, 20261224040000, 20261225040000 (chưa chạy thì không cần chạy nữa; đã chạy cũng không sao).
-- Chạy sau 20261224010000_cong_no_jt.sql. Chạy lại nhiều lần không lỗi. Tháng đã chốt giữ nguyên số.
begin;

alter table public.cong_no add column if not exists ps_vc numeric not null default 0;
do $$ declare d text; begin
  if not exists (select 1 from pg_constraint where conname = 'cong_no_ps_vc_check') then
    alter table public.cong_no add constraint cong_no_ps_vc_check check (ps_vc >= 0); end if;
  d := pg_get_functiondef('public.cong_no_log_trg()'::regprocedure);   -- lịch sử sửa ghi thêm cột chi phí vận chuyển
  if strpos(d, '''ps_vc''') = 0 then
    if strpos(d, '''ps_co'',') = 0 then raise exception 'Hàm ghi lịch sử công nợ khác bản đã biết, dừng lại để không làm hỏng. Gửi lại dòng này cho người hỗ trợ.'; end if;
    execute replace(d, '''ps_co'',', '''ps_co'', ''ps_vc'',');
  end if;
end $$;

create or replace function public.cong_no_auto_v2(p_partner text, p_from date, p_to date)
returns table (month date, ps_no numeric, ps_co numeric, php numeric, rate numeric, rate_closed boolean, n_don bigint, n_txn bigint)
language sql stable security definer set search_path = public set jit = off as $$
  with ok as (select (select public.has_role('admin', 'lanh_dao', 'ke_toan', 'ke_toan_vien')) or (p_partner = 'thuan-phong' and (select public.has_role('ke_toan_vien'))) as v),
  mm as (select g::date as m from ok, generate_series(date_trunc('month', p_from)::date, (date_trunc('month', p_to) - interval '1 day')::date, interval '1 month') g
    where ok.v and p_partner in ('jt-phi', 'thuan-phong') and p_to > p_from and p_to <= p_from + 1200),
  rng as (select min(m) as a, (max(m) + interval '1 month')::date as b from mm),
  rev as (   -- doanh thu đơn đã giao, "Facebook, Mess" như bộ lọc KQKD (Mess = đơn chưa gắn kênh)
    select date_trunc('month', f.day)::date as m, sum(f.rev) as php, sum(f.n)::bigint as n
    from public.order_facts((select a from rng), (select b from rng)) f
    where p_partner = 'jt-phi' and f.market_id = 'ph' and (f.channel_id = 'fb' or f.channel_id is null) and f.status in (3, 16) group by 1),
  cod as (
    select date_trunc('month', t.day)::date as m, sum(t.vnd) as vnd, count(*)::bigint as n
    from public.cash_txns t join public.cash_funds fu on fu.id = t.fund_id
    where t.kind = 'thu' and t.day >= (select a from rng) and t.day < (select b from rng)
      and case p_partner when 'jt-phi' then normalize(lower(btrim(fu.name)), NFC) = normalize('j&t - phi', NFC) and normalize(lower(btrim(t.cat)), NFC) = normalize('thu tiền cod từ j&t', NFC)
            else normalize(lower(btrim(t.cat)), NFC) = normalize('thu tiền cod từ thuận phong', NFC) end
    group by 1),
  r as (select coalesce((select k.rate_vnd from public.markets k where k.id = 'ph'), 1) as v)
  select mm.m, round(coalesce(rev.php, 0) * r.v, 2), coalesce(cod.vnd, 0), coalesce(rev.php, 0), round(r.v, 4), true, coalesce(rev.n, 0), coalesce(cod.n, 0)
  from mm cross join r left join rev on rev.m = mm.m left join cod on cod.m = mm.m order by 1 $$;

-- Chốt / mở chốt. J&T - Phi: phải thu, đã trả tính lại ở đây; cước (dòng 1 của KQKD) do web cộng theo đợt rồi gửi lên, phí dịch vụ 1,12% tính ở đây.
create or replace function public.cong_no_chot_v2(p_partner text, p_month date, p_lock boolean, p_ship numeric default null, p_n_gui bigint default null, p_n_cuoc bigint default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare m date := date_trunc('month', p_month)::date; a record; dv numeric;
begin
  if not public.has_role('admin', 'ke_toan') then raise exception 'Chỉ kế toán hoặc admin được chốt / mở chốt công nợ.' using errcode = '42501'; end if;
  if p_partner !~ '^[a-z0-9-]{1,40}$' then raise exception 'Mã đối tác không hợp lệ.'; end if;
  if not p_lock then
    update public.cong_no set locked = false where kind = 'ban' and partner = p_partner and month = m;
    return jsonb_build_object('locked', false);
  end if;
  if m > date_trunc('month', current_date)::date then raise exception 'Chưa tới tháng %/%, chưa chốt được.', to_char(m, 'MM'), to_char(m, 'YYYY'); end if;
  if p_partner in ('jt-phi', 'thuan-phong') then
    select * into a from public.cong_no_auto_v2(p_partner, m, (m + interval '1 month')::date) limit 1;
    if a is null then raise exception 'Không tính được số tự động của tháng này.'; end if;
  end if;
  if p_partner = 'jt-phi' then
    if p_ship is null or not (p_ship >= 0 and p_ship < 1e15) or p_n_gui is null or p_n_cuoc is null then raise exception 'Chưa có chi phí vận chuyển của tháng này. Đợi trang tính xong rồi chốt lại.'; end if;
    dv := round(a.ps_no * 1.12 / 100, 2);
    insert into public.cong_no (kind, partner, month, ps_no, ps_co, ps_vc, locked, auto)
    values ('ban', p_partner, m, a.ps_no, a.ps_co, round(p_ship, 2) + dv, true,
            jsonb_build_object('php', a.php, 'rate', a.rate, 'n_don', a.n_don, 'n_txn', a.n_txn, 'ship', round(p_ship, 2), 'dvvc', dv, 'n_gui', p_n_gui, 'n_cuoc', p_n_cuoc))
    on conflict (kind, partner, month) do update set ps_no = excluded.ps_no, ps_co = excluded.ps_co, ps_vc = excluded.ps_vc, locked = true, auto = excluded.auto;
  elsif p_partner = 'thuan-phong' then
    insert into public.cong_no (kind, partner, month, ps_co, locked, auto) values ('ban', p_partner, m, a.ps_co, true, jsonb_build_object('n_txn', a.n_txn))
    on conflict (kind, partner, month) do update set ps_co = excluded.ps_co, locked = true, auto = excluded.auto;
  else
    insert into public.cong_no (kind, partner, month, locked) values ('ban', p_partner, m, true) on conflict (kind, partner, month) do update set locked = true;
  end if;
  return jsonb_build_object('locked', true);
end $$;
revoke all on function public.cong_no_auto_v2(text, date, date), public.cong_no_chot_v2(text, date, boolean, numeric, bigint, bigint) from public, anon;
grant execute on function public.cong_no_auto_v2(text, date, date), public.cong_no_chot_v2(text, date, boolean, numeric, bigint, bigint) to authenticated;

commit;
notify pgrst, 'reload schema';
select 'Đã bật chi phí vận chuyển J&T - Phi và Đã trả của Thuận Phong' as ket_qua;
