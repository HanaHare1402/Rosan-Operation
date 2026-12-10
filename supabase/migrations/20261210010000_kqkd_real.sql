-- Báo cáo kết quả kinh doanh: cước vận chuyển thực tế theo file của hãng + chi phí chung nhập theo kênh.
-- Vì sao: KQKD của kế toán dùng cước thật từng đơn (file J&T / GPX), không phải mức ước tính 60 peso / đơn của KPI;
-- chi phí Việt Nam, kho Phil, test kế toán đã chia sẵn cho từng kênh nên web không được chia lại theo doanh thu.
--   * ship_fees: cước thật theo mã vận đơn (tiền của thị trường, VD peso). Kế toán tải file ở màn Kết quả kinh doanh.
--   * ship_real_report(): cộng cước thật theo nhân sự + sản phẩm cho đúng các đơn của kỳ (cùng bộ lọc với kpi_report).
--   * pl_other.channel: '' = cả công ty (web chia theo doanh thu), còn lại = của riêng kênh đó (tính trọn 100%).
--     Số đã nhập trước đây được chuyển sang kênh Facebook (fb) vì đó là số của riêng Facebook.
-- KPI nhân sự không đổi. Chạy lại nhiều lần không lỗi.

-- ---------- cước thật theo mã vận đơn ----------
create table if not exists public.ship_fees (
  tracking text primary key,             -- mã vận đơn, viết hoa, bỏ khoảng trắng
  fee numeric not null,                  -- cước thật, tiền của thị trường (peso…)
  carrier text,
  file text,
  updated_by_name text,
  updated_at timestamptz not null default now()
);
create index if not exists ship_fees_file on public.ship_fees (file);
alter table public.ship_fees enable row level security;
revoke all on public.ship_fees from anon, authenticated;
grant select on public.ship_fees to authenticated;
drop policy if exists ship_fees_read on public.ship_fees;
create policy ship_fees_read on public.ship_fees for select to authenticated
  using ((select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan')));

-- Lưu một đợt (≤ 2.000 dòng): [{t: mã vận đơn, f: cước}]. Mã đã có thì thay bằng số mới.
create or replace function public.ship_fees_save(p_rows jsonb, p_carrier text default null, p_file text default null, p_by text default null)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'ke_toan') then raise exception 'Chỉ admin hoặc kế toán được tải file cước'; end if;
  insert into public.ship_fees (tracking, fee, carrier, file, updated_by_name, updated_at)
  select upper(btrim(x->>'t')), sum((x->>'f')::numeric), nullif(btrim(coalesce(p_carrier, '')), ''), p_file, p_by, now()
  from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) x
  where coalesce(btrim(x->>'t'), '') <> '' and (x->>'f') is not null
  group by 1
  on conflict (tracking) do update set fee = excluded.fee, carrier = excluded.carrier, file = excluded.file,
    updated_by_name = excluded.updated_by_name, updated_at = excluded.updated_at;
  get diagnostics n = row_count;
  return n;
end $$;

-- Các file đã tải: [{file, carrier, n, fee, at, by}]
create or replace function public.ship_fee_files() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('file', g.file, 'carrier', g.carrier, 'n', g.n, 'fee', g.fee, 'at', g.at, 'by', g.who) order by g.at desc), '[]'::jsonb)
  from (select coalesce(file, '') as file, max(carrier) as carrier, count(*) as n, sum(fee) as fee, max(updated_at) as at, max(updated_by_name) as who
        from public.ship_fees group by 1) g
  where (select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan'))
$$;

create or replace function public.ship_fees_delete_file(p_file text) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'ke_toan') then raise exception 'Chỉ admin hoặc kế toán được xoá file cước'; end if;
  delete from public.ship_fees where coalesce(file, '') = coalesce(p_file, '');
  get diagnostics n = row_count;
  return n;
end $$;

-- Cước thật của các đơn đã gửi trong kỳ, quy ra VNĐ, theo nhân sự + sản phẩm chính và theo kết quả đơn.
-- miss_*: số đơn chưa có cước trong file (trang web tạm tính theo cước trung bình của các đơn đã có).
create or replace function public.ship_real_report(p_from timestamptz, p_to timestamptz, p_project text default null,
  p_market text default null, p_channel text default null)
returns table (who text, product_key text, ship_ok numeric, ship_ret numeric, ship_proc numeric, n_fee bigint,
               miss_ok bigint, miss_ret bigint, miss_proc bigint)
language sql stable security definer set search_path = public as $$
  with sc as (select * from public.my_scope() limit 1),
  o as (
    select o.staff_id, lower(coalesce(o.main_name, '(không rõ sản phẩm)')) as pk,
           case when o.status in (3, 16) then 1 when o.status in (4, 5, 15) then 2 else 3 end as g,
           sf.fee * coalesce(m.rate_vnd, 1) as fee, sf.tracking is not null as has
    from public.orders o
    left join public.markets m on m.id = o.market_id
    left join public.ship_fees sf on sf.tracking = upper(btrim(o.tracking))
    , sc
    where o.local_day >= (p_from at time zone 'Asia/Ho_Chi_Minh')::date and o.local_day < (p_to at time zone 'Asia/Ho_Chi_Minh')::date
      and coalesce(o.status, 0) in (2, 3, 4, 5, 15, 16)
      and (p_project is null or o.project_id = p_project)
      and (p_market is null or o.market_id = any(string_to_array(p_market, ',')))
      and (p_channel is null or o.channel_id = any(string_to_array(p_channel, ',')) or ('__none' = any(string_to_array(p_channel, ',')) and o.channel_id is null))
      and (sc.scope = 'all' or (sc.scope = 'project' and o.project_id = any(sc.project_ids)))
      and (select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan'))
  )
  select o.staff_id, o.pk,
         coalesce(sum(o.fee) filter (where o.g = 1), 0), coalesce(sum(o.fee) filter (where o.g = 2), 0), coalesce(sum(o.fee) filter (where o.g = 3), 0),
         count(*) filter (where o.has),
         count(*) filter (where not o.has and o.g = 1), count(*) filter (where not o.has and o.g = 2), count(*) filter (where not o.has and o.g = 3)
  from o group by 1, 2
$$;

revoke all on function public.ship_fees_save(jsonb, text, text, text) from public, anon;
revoke all on function public.ship_fee_files() from public, anon;
revoke all on function public.ship_fees_delete_file(text) from public, anon;
revoke all on function public.ship_real_report(timestamptz, timestamptz, text, text, text) from public, anon;
grant execute on function public.ship_fees_save(jsonb, text, text, text) to authenticated;
grant execute on function public.ship_fee_files() to authenticated;
grant execute on function public.ship_fees_delete_file(text) to authenticated;
grant execute on function public.ship_real_report(timestamptz, timestamptz, text, text, text) to authenticated;

-- ---------- chi phí ngoài đơn hàng nhập theo kênh ----------
do $$ begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'pl_other' and column_name = 'channel') then
    alter table public.pl_other add column channel text not null default '';
    alter table public.pl_other drop constraint if exists pl_other_pkey;
    alter table public.pl_other add primary key (month, item, channel);
    -- Số đã nhập trước đây là số của riêng Facebook (kế toán đã chia với Shopee, TikTok từ trước).
    update public.pl_other set channel = 'fb' where channel = '' and exists (select 1 from public.channels where id = 'fb');
  end if;
end $$;
