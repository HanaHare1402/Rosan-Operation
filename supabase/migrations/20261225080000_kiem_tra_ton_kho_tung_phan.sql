-- Bật cách tính nhanh của Tồn kho / Nhập xuất tồn: kiểm tra TỪNG PHẦN để không quá thời gian chờ của SQL Editor
-- (stock_fast_check() so cả bảng tồn kho và mọi kho × 2 kỳ trong một lần, dữ liệu lớn thì quá 1 phút → "upstream timeout").
-- stock_fast_check_part(): mỗi lần chạy làm trong ~35 giây, lưu tiến độ; chạy lại tới khi ra "ĐÃ BẬT". Cách so giống hệt
-- stock_fast_check(); lệch dù 1 dòng là dừng, không bật (web vẫn dùng cách cũ, số vẫn đúng).
-- Dùng qua supabase/checks/kich_hoat_ton_kho_nhanh.sql. Chạy lại nhiều lần không lỗi.

begin;

create table if not exists public.stock_fast_progress (
  id int primary key default 1 check (id = 1),
  started_at timestamptz,
  done text[] not null default '{}'
);
alter table public.stock_fast_progress enable row level security;
revoke all on public.stock_fast_progress from public, anon, authenticated;
insert into public.stock_fast_progress (id) values (1) on conflict (id) do nothing;

create or replace function public.stock_fast_check_part() returns text
language plpgsql security definer set search_path = public set statement_timeout = '5min' as $$
declare uid uuid; bad bigint; t0 timestamptz := clock_timestamp(); units text[]; u text; pr public.stock_fast_progress;
        a date := (date_trunc('month', current_date) - interval '1 month')::date; b date := date_trunc('month', current_date)::date;
        wid text; pa date; pb date; n_done int; n_now int := 0;
begin
  if auth.uid() is not null and not public.has_role('admin') then raise exception 'Chỉ admin.'; end if;
  if exists (select 1 from public.stock_ship_dirty) then
    return format('Chưa kiểm tra được: còn %s ngày chưa tổng hợp lại. Chạy  select * from public.order_daily_refresh(20000);  vài lần tới khi remaining = 0 rồi chạy lại file này.',
                  (select count(*) from public.stock_ship_dirty));
  end if;
  select p.id into uid from public.profiles p where p.role = 'admin' limit 1;
  perform set_config('request.jwt.claim.sub', uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true);
  perform set_config('t.uid', uid::text, true);

  units := array['report'] || array(select 'w|' || w.id || '|' || x.k from public.warehouses w, (values ('a'), ('b')) x(k) where w.active order by w.id, x.k);
  select * into pr from public.stock_fast_progress where id = 1 for update;
  -- Tiến độ cũ quá 1 ngày (dữ liệu đã đổi nhiều): làm lại từ đầu.
  if pr.started_at is null or pr.started_at < now() - interval '1 day' then
    update public.stock_fast_progress set started_at = now(), done = '{}' where id = 1;
    pr.done := '{}';
  end if;

  foreach u in array units loop
    if u = any(pr.done) then continue; end if;
    if n_now > 0 and clock_timestamp() - t0 > interval '35 seconds' then   -- mỗi lần chạy làm ít nhất 1 phần
      n_done := cardinality(pr.done);
      return format('ĐANG KIỂM TRA: xong %s / %s phần. Bấm Run lại file này (chưa xong thì làm tiếp từ chỗ dừng) cho tới khi ra "ĐÃ BẬT".', n_done, cardinality(units));
    end if;
    if u = 'report' then
      with o as materialized (select * from public.stock_report_old()),
           n as materialized (select * from public.stock_report_new())
      select (select count(*) from (select * from o except all select * from n) x) + (select count(*) from (select * from n except all select * from o) y)
        into bad;
      if bad > 0 then
        update public.stock_fast set ok = false, checked_at = now(), note = format('Tồn kho lệch %s dòng', bad) where id = 1;
        update public.stock_fast_progress set started_at = null, done = '{}' where id = 1;
        return format('CHƯA BẬT: bảng Tồn kho cách nhanh lệch %s dòng so với cách cũ. Web vẫn dùng cách cũ (đúng). Gửi thông báo này cho người hỗ trợ.', bad);
      end if;
    else
      wid := split_part(u, '|', 2);
      if split_part(u, '|', 3) = 'a' then pa := a; pb := b; else pa := b; pb := null; end if;
      with o as materialized (select e - 'code' - 'name' as e from jsonb_array_elements(public.stock_flow_old(wid, pa, pb)) e
                              where exists (select 1 from jsonb_each(e) k where k.key not in ('product_key', 'code', 'name') and (k.value)::numeric <> 0)),
           n as materialized (select e - 'code' - 'name' as e from jsonb_array_elements(public.stock_flow_new(wid, pa, pb)) e
                              where exists (select 1 from jsonb_each(e) k where k.key not in ('product_key', 'code', 'name') and (k.value)::numeric <> 0))
      select (select count(*) from (select e from o except all select e from n) x) + (select count(*) from (select e from n except all select e from o) y)
        into bad;
      if bad > 0 then
        update public.stock_fast set ok = false, checked_at = now(), note = format('kho %s từ %s: lệch %s dòng', wid, to_char(pa, 'dd/mm/yyyy'), bad) where id = 1;
        update public.stock_fast_progress set started_at = null, done = '{}' where id = 1;
        return format('CHƯA BẬT: Nhập xuất tồn cách nhanh lệch so với cách cũ - kho %s từ %s: lệch %s dòng. Web vẫn dùng cách cũ (đúng). Gửi thông báo này cho người hỗ trợ.',
                      wid, to_char(pa, 'dd/mm/yyyy'), bad);
      end if;
    end if;
    pr.done := pr.done || u; n_now := n_now + 1;
    update public.stock_fast_progress set done = pr.done where id = 1;
  end loop;

  update public.stock_fast set ok = true, checked_at = now(), note = 'Khớp' where id = 1;
  update public.stock_fast_progress set started_at = null, done = '{}' where id = 1;
  return 'ĐÃ BẬT: Tồn kho và Nhập xuất tồn cách nhanh khớp hoàn toàn với cách cũ.';
end $$;
revoke all on function public.stock_fast_check_part() from public, anon, authenticated;

commit;
