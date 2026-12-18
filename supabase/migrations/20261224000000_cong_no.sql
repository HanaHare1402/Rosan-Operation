-- Công nợ (trang congno.html): số liệu công nợ theo tháng, theo từng đối tác — giống mẫu "Tổng hợp công nợ phải thu khách hàng" của MISA.
--   * Mỗi (loại, đối tác, tháng) một dòng: phát sinh Nợ (phải thu trong kỳ), phát sinh Có (đã trả trong kỳ), ghi chú.
--   * Số dư đầu kỳ: chỉ nhập ở tháng bắt đầu theo dõi (hoặc khi cần chốt lại); các tháng khác web tự lấy = cuối kỳ tháng trước.
--     Quy ước dấu như tài khoản 131: số dương = dư Nợ (đối tác còn phải trả công ty), số âm = dư Có.
--   * Cuối kỳ = đầu kỳ + phát sinh Nợ − phát sinh Có (web tự tính, không lưu).
-- Phân quyền (database chặn, không chỉ ẩn trên web):
--   * Xem: admin, ban lãnh đạo, kế toán, kế toán viên.
--   * Nhập / sửa: admin, kế toán, kế toán viên.
--   * Xoá: chỉ admin và kế toán (kế toán viên KHÔNG xoá được).
--   * Mỗi lần thêm / sửa / xoá database tự ghi lịch sử (ai, lúc nào, số cũ → số mới); không ai sửa / xoá được lịch sử.
-- Chạy lại nhiều lần không lỗi.

begin;

create table if not exists public.cong_no (
  kind text not null default 'ban' check (kind in ('ban', 'mua')),   -- ban: công nợ bán hàng (phải thu); mua: công nợ mua hàng (phải trả)
  partner text not null check (partner ~ '^[a-z0-9-]{1,40}$'),       -- mã đối tác trên web, VD jt-phi
  month date not null check (extract(day from month) = 1),
  dau_ky numeric,                    -- số dư đầu kỳ nhập tay (dương = Nợ, âm = Có); trống = lấy cuối kỳ tháng trước
  ps_no numeric not null default 0 check (ps_no >= 0),   -- phát sinh Nợ: phải thu trong kỳ
  ps_co numeric not null default 0 check (ps_co >= 0),   -- phát sinh Có: đã trả trong kỳ
  note text check (length(note) <= 500),
  updated_by uuid,
  updated_by_name text,
  updated_at timestamptz not null default now(),
  primary key (kind, partner, month)
);
alter table public.cong_no enable row level security;
revoke all on public.cong_no from anon, authenticated;
grant select, insert, update, delete on public.cong_no to authenticated;

drop policy if exists cong_no_read on public.cong_no;
create policy cong_no_read on public.cong_no for select to authenticated
  using ((select public.has_role('admin', 'lanh_dao', 'ke_toan', 'ke_toan_vien')));
drop policy if exists cong_no_ins on public.cong_no;
create policy cong_no_ins on public.cong_no for insert to authenticated
  with check ((select public.has_role('admin', 'ke_toan', 'ke_toan_vien')));
drop policy if exists cong_no_upd on public.cong_no;
create policy cong_no_upd on public.cong_no for update to authenticated
  using ((select public.has_role('admin', 'ke_toan', 'ke_toan_vien')))
  with check ((select public.has_role('admin', 'ke_toan', 'ke_toan_vien')));
drop policy if exists cong_no_del on public.cong_no;
create policy cong_no_del on public.cong_no for delete to authenticated
  using ((select public.has_role('admin', 'ke_toan')));

-- Người sửa / lúc sửa do database ghi (web không tự khai được).
create or replace function public.cong_no_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.updated_by := auth.uid();
  new.updated_by_name := coalesce((select coalesce(nullif(p.full_name, ''), p.email) from public.profiles p where p.id = auth.uid()), 'Hệ thống');
  new.updated_at := now();
  return new;
end $$;
revoke all on function public.cong_no_stamp() from public, anon, authenticated;
drop trigger if exists cong_no_stamp on public.cong_no;
create trigger cong_no_stamp before insert or update on public.cong_no for each row execute function public.cong_no_stamp();

-- Lịch sử: mọi lần thêm / sửa / xoá.
create table if not exists public.cong_no_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  by_id uuid default auth.uid(),
  by_name text,
  op text not null,                  -- them / sua / xoa
  kind text not null, partner text not null, month date not null,
  old jsonb, new jsonb               -- chỉ các ô thay đổi
);
create index if not exists cong_no_log_key on public.cong_no_log (kind, partner, month, at desc);
alter table public.cong_no_log enable row level security;
revoke all on public.cong_no_log from anon, authenticated;
grant select on public.cong_no_log to authenticated;
drop policy if exists cong_no_log_read on public.cong_no_log;
create policy cong_no_log_read on public.cong_no_log for select to authenticated
  using ((select public.has_role('admin', 'lanh_dao', 'ke_toan', 'ke_toan_vien')));

create or replace function public.cong_no_log_trg() returns trigger
language plpgsql security definer set search_path = public as $$
declare o jsonb := '{}'::jsonb; n jsonb := '{}'::jsonb; k text;
  a jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end; b jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  who text := coalesce((select coalesce(nullif(p.full_name, ''), p.email) from public.profiles p where p.id = auth.uid()), 'Hệ thống');
begin
  foreach k in array array['dau_ky', 'ps_no', 'ps_co', 'note'] loop
    if (a -> k) is distinct from (b -> k) then
      if a is not null then o := o || jsonb_build_object(k, a -> k); end if;
      if b is not null then n := n || jsonb_build_object(k, b -> k); end if;
    end if;
  end loop;
  if tg_op = 'UPDATE' and n = '{}'::jsonb then return null; end if;   -- bấm Lưu khi chưa sửa gì
  insert into public.cong_no_log (by_name, op, kind, partner, month, old, new)
  values (who, case tg_op when 'INSERT' then 'them' when 'UPDATE' then 'sua' else 'xoa' end,
          coalesce(new.kind, old.kind), coalesce(new.partner, old.partner), coalesce(new.month, old.month),
          nullif(o, '{}'::jsonb), nullif(n, '{}'::jsonb));
  return null;
end $$;
revoke all on function public.cong_no_log_trg() from public, anon, authenticated;
drop trigger if exists cong_no_log_trg on public.cong_no;
create trigger cong_no_log_trg after insert or update or delete on public.cong_no for each row execute function public.cong_no_log_trg();

commit;
notify pgrst, 'reload schema';
