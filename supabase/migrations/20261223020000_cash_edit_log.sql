-- Lịch sử sửa giao dịch thu chi: mỗi lần sửa một giao dịch (trên web hay bằng bất kỳ cách nào) database tự ghi
-- ai sửa, lúc nào, số cũ → số mới của từng ô thay đổi. Không ai sửa / xoá được lịch sử này (kể cả admin trên web).
-- Không ghi phiếu chi phí ads Facebook tự động (web tự cập nhật hằng ngày).
-- Chạy lại nhiều lần không lỗi.

begin;

alter table public.cash_txns add column if not exists edited_at timestamptz;
alter table public.cash_txns add column if not exists edited_by_name text;

create table if not exists public.cash_txns_log (
  id bigint generated always as identity primary key,
  txn_id bigint not null,
  at timestamptz not null default now(),
  by_id uuid default auth.uid(),
  by_name text,
  old jsonb not null,   -- chỉ các ô thay đổi: { "vnd": 100000, "note": "..." }
  new jsonb not null
);
create index if not exists cash_txns_log_txn on public.cash_txns_log (txn_id, at desc);
create index if not exists cash_txns_log_at on public.cash_txns_log (at desc);
alter table public.cash_txns_log enable row level security;
revoke all on public.cash_txns_log from anon, authenticated;
grant select on public.cash_txns_log to authenticated;
drop policy if exists cash_txns_log_read on public.cash_txns_log;
create policy cash_txns_log_read on public.cash_txns_log for select to authenticated
  using ((select public.has_role('admin', 'lanh_dao', 'ke_toan', 'ke_toan_vien')));

create or replace function public.cash_txns_log_edit() returns trigger
language plpgsql security definer set search_path = public as $$
declare o jsonb := '{}'::jsonb; n jsonb := '{}'::jsonb; k text;
  a jsonb := to_jsonb(old); b jsonb := to_jsonb(new);
begin
  foreach k in array array['day', 'kind', 'cat', 'fund_id', 'fund_to', 'note', 'currency', 'amount', 'rate', 'vnd', 'amount_to',
                           'project_id', 'team_id', 'channel_id'] loop
    if (a -> k) is distinct from (b -> k) then o := o || jsonb_build_object(k, a -> k); n := n || jsonb_build_object(k, b -> k); end if;
  end loop;
  if n = '{}'::jsonb then return new; end if;   -- không đổi gì (VD bấm Lưu khi chưa sửa)
  new.edited_at := now();
  new.edited_by_name := coalesce((select coalesce(nullif(p.full_name, ''), p.email) from public.profiles p where p.id = auth.uid()), 'Hệ thống');
  if old.batch is distinct from 'Chi phí ads Facebook (tự động)' then
    insert into public.cash_txns_log (txn_id, by_name, old, new) values (old.id, new.edited_by_name, o, n);
  end if;
  return new;
end $$;
drop trigger if exists cash_txns_log_trg on public.cash_txns;
create trigger cash_txns_log_trg before update on public.cash_txns for each row execute function public.cash_txns_log_edit();

commit;
