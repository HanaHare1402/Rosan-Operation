-- Đối soát COD theo mã vận đơn (file J&T gửi: mã vận đơn, tiền COD J&T trả, ngày trả).
--   * cod_receipts: mỗi mã vận đơn một dòng (tải lại file mới thì mã trùng được thay bằng số mới).
--   * cod_receipts_save: kế toán, kế toán viên, admin tải file (kế toán viên chỉ nhập, không xoá).
--   * cod_receipts_delete_file: chỉ admin, kế toán xoá được một file đã tải.
--   * cod_recon_sum / cod_recon_rows: ghép với đơn trên web, chia nhóm:
--       khop      J&T trả đúng tiền COD của đơn
--       lech      J&T trả khác tiền COD của đơn
--       sai_tt    đơn đang hoàn / đã hoàn / đã huỷ mà J&T vẫn trả tiền
--       chua_tra  đơn đã giao (Đã nhận / Đã thu tiền), có COD, mà chưa thấy trong file J&T nào
--       khong_don mã vận đơn J&T trả mà web không có đơn
--     Kỳ tính theo ngày gửi hàng của đơn (giờ của thị trường). Mã không có đơn tính theo ngày J&T trả.
--     Hoặc xem riêng một file (p_file).
-- Chạy lại nhiều lần không lỗi.

begin;

create table if not exists public.cod_receipts (
  tracking text primary key,             -- mã vận đơn, viết hoa, bỏ khoảng trắng
  cod numeric not null,                  -- tiền COD J&T trả (tiền của thị trường, VD peso)
  paid_on date,                          -- ngày J&T trả tiền
  carrier text,
  file text,
  updated_by_name text,
  updated_at timestamptz not null default now()
);
create index if not exists cod_receipts_file on public.cod_receipts (file);
create index if not exists cod_receipts_paid_on on public.cod_receipts (paid_on);
alter table public.cod_receipts enable row level security;
revoke all on public.cod_receipts from anon, authenticated;
grant select on public.cod_receipts to authenticated;
drop policy if exists cod_receipts_read on public.cod_receipts;
create policy cod_receipts_read on public.cod_receipts for select to authenticated
  using ((select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien')));

-- Tra đơn theo mã vận đơn cho nhanh.
create index if not exists orders_tracking_u on public.orders (upper(btrim(tracking))) where tracking is not null;

-- Lưu một đợt (≤ 2.000 dòng): [{t: mã vận đơn, c: tiền COD, d: 'yyyy-mm-dd'}]. Trùng mã trong đợt thì cộng tiền.
create or replace function public.cod_receipts_save(p_rows jsonb, p_carrier text default null, p_file text default null, p_by text default null)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'ke_toan', 'ke_toan_vien') then
    raise exception 'Chỉ admin, kế toán, kế toán viên được tải file đối soát';
  end if;
  insert into public.cod_receipts (tracking, cod, paid_on, carrier, file, updated_by_name, updated_at)
  select upper(btrim(x->>'t')), sum((x->>'c')::numeric), max(nullif(x->>'d', '')::date),
         nullif(btrim(coalesce(p_carrier, '')), ''), p_file, p_by, now()
  from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) x
  where coalesce(btrim(x->>'t'), '') <> '' and (x->>'c') is not null
  group by 1
  on conflict (tracking) do update set cod = excluded.cod, paid_on = excluded.paid_on, carrier = excluded.carrier,
    file = excluded.file, updated_by_name = excluded.updated_by_name, updated_at = excluded.updated_at;
  get diagnostics n = row_count;
  return n;
end $$;

-- Các file đã tải: [{file, carrier, n, cod, d1, d2, at, by}]
create or replace function public.cod_receipt_files() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('file', g.file, 'carrier', g.carrier, 'n', g.n, 'cod', g.cod, 'd1', g.d1, 'd2', g.d2,
                                               'at', g.at, 'by', g.who) order by g.at desc), '[]'::jsonb)
  from (select coalesce(file, '') as file, max(carrier) as carrier, count(*) as n, sum(cod) as cod, min(paid_on) as d1, max(paid_on) as d2,
               max(updated_at) as at, max(updated_by_name) as who
        from public.cod_receipts group by 1) g
  where (select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien'))
$$;

create or replace function public.cod_receipts_delete_file(p_file text) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'ke_toan') then
    raise exception 'Chỉ admin hoặc kế toán được xoá file đối soát';
  end if;
  delete from public.cod_receipts where coalesce(file, '') = coalesce(p_file, '');
  get diagnostics n = row_count;
  return n;
end $$;

-- Lõi đối soát (không cấp quyền gọi trực tiếp).
create or replace function public.cod_recon_core(p_from date, p_to date, p_file text)
returns table (kind text, tracking text, shop_id text, order_id text, ship_day date, status int, customer text,
               order_cod numeric, jt_cod numeric, paid_on date, file text)
language sql stable security definer set search_path = public as $$
  -- Xem theo kỳ: các đơn gửi trong kỳ.
  select case when r.tracking is null then 'chua_tra'
              when o.status in (4, 5, 6) then 'sai_tt'
              when abs(r.cod - coalesce(o.cod, 0)) >= 1 then 'lech' else 'khop' end,
         coalesce(r.tracking, upper(btrim(o.tracking))), o.shop_id, o.pos_order_id, o.d, o.status, o.bill_full_name,
         o.cod, r.cod, r.paid_on, r.file
  from (select o.*, (o.shipped_at at time zone coalesce(m.timezone, 'Asia/Ho_Chi_Minh'))::date as d
          from public.orders o left join public.markets m on m.id = o.market_id
         where p_file is null
           and o.shipped_at >= (p_from - 1)::timestamp at time zone 'UTC' and o.shipped_at < (p_to + 2)::timestamp at time zone 'UTC'
           and coalesce(o.status, 0) in (2, 3, 4, 5, 15, 16)
           and coalesce(btrim(o.tracking), '') <> ''
           and public.can_see(o.project_id, o.team_id, o.staff_id)) o
  left join public.cod_receipts r on r.tracking = upper(btrim(o.tracking))
  where o.d between p_from and p_to
    and (r.tracking is not null or (o.status in (3, 16) and coalesce(o.cod, 0) > 0))
  union all
  -- Mã J&T không có đơn trên web (theo kỳ: ngày J&T trả; theo file: cả file).
  select 'khong_don', r.tracking, null, null, null, null, null, null, r.cod, r.paid_on, r.file
  from public.cod_receipts r
  where (case when p_file is null then r.paid_on between p_from and p_to else coalesce(r.file, '') = p_file end)
    and not exists (select 1 from public.orders o where upper(btrim(o.tracking)) = r.tracking and o.tracking is not null)
  union all
  -- Xem theo file: các mã của file có đơn trên web (đơn gửi lúc nào cũng được).
  select case when o.status in (4, 5, 6) then 'sai_tt' when abs(r.cod - coalesce(o.cod, 0)) >= 1 then 'lech' else 'khop' end,
         r.tracking, o.shop_id, o.pos_order_id, (o.shipped_at at time zone coalesce(m.timezone, 'Asia/Ho_Chi_Minh'))::date, o.status,
         o.bill_full_name, o.cod, r.cod, r.paid_on, r.file
  from public.cod_receipts r
  cross join lateral (select o.* from public.orders o where upper(btrim(o.tracking)) = r.tracking and o.tracking is not null
                       order by o.inserted_at + interval '0 s' desc limit 1) o   -- biểu thức: buộc tra theo mã vận đơn, không quét theo ngày
  left join public.markets m on m.id = o.market_id
  where p_file is not null and coalesce(r.file, '') = p_file
    and public.can_see(o.project_id, o.team_id, o.staff_id)
$$;
revoke all on function public.cod_recon_core(date, date, text) from public, anon, authenticated;

-- Tổng theo nhóm: [{kind, n, order_cod, jt_cod}]
create or replace function public.cod_recon_sum(p_from date, p_to date, p_file text default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not (select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien')) then raise exception 'Không có quyền xem đối soát'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'n', n, 'order_cod', oc, 'jt_cod', jc)), '[]'::jsonb)
          from (select c.kind, count(*) as n, coalesce(sum(c.order_cod), 0) as oc, coalesce(sum(c.jt_cod), 0) as jc
                from public.cod_recon_core(p_from, p_to, p_file) c group by 1) g);
end $$;

-- Chi tiết từng đơn (một nhóm hoặc tất cả), theo trang.
create or replace function public.cod_recon_rows(p_from date, p_to date, p_file text default null, p_kind text default null,
  p_limit int default 50, p_offset int default 0)
returns table (kind text, tracking text, shop_id text, order_id text, ship_day date, status int, customer text,
               order_cod numeric, jt_cod numeric, paid_on date, file text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not (select public.has_role('admin', 'lanh_dao', 'quan_ly', 'ke_toan', 'ke_toan_vien')) then raise exception 'Không có quyền xem đối soát'; end if;
  return query
    select c.* from public.cod_recon_core(p_from, p_to, p_file) c
     where p_kind is null or c.kind = p_kind
     order by array_position(array['lech', 'sai_tt', 'chua_tra', 'khong_don', 'khop'], c.kind), c.ship_day nulls last, c.paid_on, c.tracking
     limit least(greatest(coalesce(p_limit, 50), 1), 5000) offset greatest(coalesce(p_offset, 0), 0);
end $$;

revoke all on function public.cod_receipts_save(jsonb, text, text, text) from public, anon;
revoke all on function public.cod_receipt_files() from public, anon;
revoke all on function public.cod_receipts_delete_file(text) from public, anon;
revoke all on function public.cod_recon_sum(date, date, text) from public, anon;
revoke all on function public.cod_recon_rows(date, date, text, text, int, int) from public, anon;
grant execute on function public.cod_receipts_save(jsonb, text, text, text) to authenticated;
grant execute on function public.cod_receipt_files() to authenticated;
grant execute on function public.cod_receipts_delete_file(text) to authenticated;
grant execute on function public.cod_recon_sum(date, date, text) to authenticated;
grant execute on function public.cod_recon_rows(date, date, text, text, int, int) to authenticated;

commit;
notify pgrst, 'reload schema';
