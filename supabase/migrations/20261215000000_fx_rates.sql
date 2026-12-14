-- Tỷ giá: kế toán nhập tỷ giá từng ngày; tỷ giá áp dụng của tháng = tổng tỷ giá các ngày ÷ số ngày trong tháng.
--   fx_currencies : các loại tiền theo dõi (PHP, USD, CNY, THB… — thêm / tắt trên trang Tỷ giá)
--   fx_daily      : số VNĐ đổi được 1 đơn vị tiền, mỗi ngày một dòng cho mỗi loại tiền
--   fx_month_close: tỷ giá tháng đã CHỐT (đủ ngày). Đã chốt thì không sửa được tỷ giá ngày của tháng đó, trừ khi mở chốt.
-- Xem: admin, lãnh đạo, quản lý, kế toán. Nhập / chốt: admin, kế toán.
-- Chạy lại nhiều lần không lỗi.

create table if not exists public.fx_currencies (
  code text primary key check (code ~ '^[A-Z]{3}$'),
  name text not null default '',
  sort int not null default 0,
  active boolean not null default true
);
insert into public.fx_currencies (code, name, sort) values
  ('PHP', 'Peso Philippines', 1), ('USD', 'Đô la Mỹ', 2), ('CNY', 'Nhân dân tệ', 3), ('THB', 'Baht Thái', 4)
on conflict (code) do nothing;

create table if not exists public.fx_daily (
  day date not null,
  currency text not null references public.fx_currencies (code) on update cascade,
  rate numeric not null check (rate > 0),
  note text not null default '',
  updated_at timestamptz not null default now(),
  updated_by_name text not null default '',
  primary key (day, currency)
);
create index if not exists fx_daily_cur_day on public.fx_daily (currency, day);

create table if not exists public.fx_month_close (
  month date not null check (extract(day from month) = 1),
  currency text not null references public.fx_currencies (code) on update cascade,
  rate numeric not null check (rate > 0),
  days int not null,
  total numeric not null,
  closed_at timestamptz not null default now(),
  closed_by_name text not null default '',
  primary key (month, currency)
);

-- Quyền
create or replace function public.fx_can_edit() returns boolean
language sql stable security definer set search_path = public as $$ select public.has_role('admin', 'ke_toan') $$;
create or replace function public.fx_can_read() returns boolean
language sql stable security definer set search_path = public as $$ select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan') $$;
revoke all on function public.fx_can_edit(), public.fx_can_read() from public, anon;
grant execute on function public.fx_can_edit(), public.fx_can_read() to authenticated;

alter table public.fx_currencies enable row level security;
alter table public.fx_daily enable row level security;
alter table public.fx_month_close enable row level security;
do $$ declare t text; begin
  foreach t in array array['fx_currencies', 'fx_daily', 'fx_month_close'] loop
    execute format('drop policy if exists %1$s_read on public.%1$s', t);
    execute format('create policy %1$s_read on public.%1$s for select to authenticated using ((select public.fx_can_read()))', t);
    execute format('drop policy if exists %1$s_write on public.%1$s', t);
    execute format('create policy %1$s_write on public.%1$s for all to authenticated using ((select public.fx_can_edit())) with check ((select public.fx_can_edit()))', t);
  end loop;
end $$;

-- Ghi người sửa; chặn sửa tỷ giá ngày của tháng đã chốt; không nhập ngày tương lai.
create or replace function public.fx_daily_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in select * from (select old.day as d, old.currency as c where tg_op <> 'INSERT'
                          union all select new.day, new.currency where tg_op <> 'DELETE') x loop
    if exists (select 1 from public.fx_month_close m where m.month = date_trunc('month', r.d)::date and m.currency = r.c) then
      raise exception 'Tỷ giá % tháng % đã chốt, không sửa được tỷ giá ngày %. Muốn sửa, bấm "Mở chốt" trên trang Tỷ giá trước.',
        r.c, to_char(r.d, 'MM/YYYY'), to_char(r.d, 'DD/MM/YYYY');
    end if;
  end loop;
  if tg_op = 'DELETE' then return old; end if;
  if new.day > (now() at time zone 'Asia/Ho_Chi_Minh')::date + 1 then
    raise exception 'Chưa nhập được tỷ giá cho ngày % vì ngày này chưa tới.', to_char(new.day, 'DD/MM/YYYY');
  end if;
  new.updated_at := now();
  new.updated_by_name := coalesce((select nullif(full_name, '') from public.profiles where id = auth.uid()), new.updated_by_name, '');
  return new;
end $$;
drop trigger if exists fx_daily_guard on public.fx_daily;
create trigger fx_daily_guard before insert or update or delete on public.fx_daily for each row execute function public.fx_daily_guard();

-- Chốt: chỉ khi đã nhập đủ mọi ngày trong tháng; tỷ giá = tổng ÷ số ngày trong tháng.
create or replace function public.fx_close_month(p_month date, p_currency text) returns numeric
language plpgsql security definer set search_path = public as $$
declare m date := date_trunc('month', p_month)::date; nd int; cnt int; tot numeric; who text;
begin
  if not public.fx_can_edit() then raise exception 'Chỉ kế toán hoặc admin được chốt tỷ giá.'; end if;
  nd := extract(day from (m + interval '1 month' - interval '1 day'))::int;
  select count(*), coalesce(sum(rate), 0) into cnt, tot from public.fx_daily
   where currency = p_currency and day >= m and day < (m + interval '1 month')::date;
  if cnt < nd then
    raise exception 'Tỷ giá % tháng % mới nhập % / % ngày. Nhập đủ các ngày còn thiếu rồi chốt.', p_currency, to_char(m, 'MM/YYYY'), cnt, nd;
  end if;
  who := coalesce((select nullif(full_name, '') from public.profiles where id = auth.uid()), '');
  insert into public.fx_month_close (month, currency, rate, days, total, closed_at, closed_by_name)
  values (m, p_currency, round(tot / nd, 4), nd, tot, now(), who)
  on conflict (month, currency) do update set rate = excluded.rate, days = excluded.days, total = excluded.total,
    closed_at = excluded.closed_at, closed_by_name = excluded.closed_by_name;
  return round(tot / nd, 4);
end $$;
revoke all on function public.fx_close_month(date, text) from public, anon;
grant execute on function public.fx_close_month(date, text) to authenticated;

-- Tỷ giá áp dụng của một tháng cho các báo cáo sau này: số đã chốt; chưa chốt thì null.
create or replace function public.fx_month_rate(p_currency text, p_month date) returns numeric
language sql stable security definer set search_path = public as $$
  select rate from public.fx_month_close where currency = upper(p_currency) and month = date_trunc('month', p_month)::date
$$;
revoke all on function public.fx_month_rate(text, date) from public, anon;
grant execute on function public.fx_month_rate(text, date) to authenticated, service_role;

notify pgrst, 'reload schema';
