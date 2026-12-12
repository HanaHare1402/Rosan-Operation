-- Thùng rác sổ thu chi: mọi dòng bị xoá khỏi cash_txns được lưu lại (cả dòng, ai xoá, lúc nào) để khôi phục khi cần.
-- Không lưu phiếu chi phí ads Facebook tự động (web tự ghi lại được). Chạy lại nhiều lần không lỗi.

create table if not exists public.cash_txns_trash (
  id bigint generated always as identity primary key,
  txn_id bigint,
  row jsonb not null,
  deleted_at timestamptz not null default now(),
  deleted_by uuid default auth.uid(),
  deleted_by_name text
);
create index if not exists cash_txns_trash_at on public.cash_txns_trash (deleted_at);
alter table public.cash_txns_trash enable row level security;
revoke all on public.cash_txns_trash from anon, authenticated;
grant select on public.cash_txns_trash to authenticated;
drop policy if exists cash_trash_read on public.cash_txns_trash;
create policy cash_trash_read on public.cash_txns_trash for select to authenticated
  using ((select public.has_role('admin', 'ke_toan')));

create or replace function public.cash_txns_to_trash() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.batch is distinct from 'Chi phí ads Facebook (tự động)' then
    insert into public.cash_txns_trash (txn_id, row, deleted_by_name)
    values (old.id, to_jsonb(old), (select coalesce(p.full_name, p.email) from public.profiles p where p.id = auth.uid()));
  end if;
  return old;
end $$;
drop trigger if exists cash_txns_trash_trg on public.cash_txns;
create trigger cash_txns_trash_trg before delete on public.cash_txns for each row execute function public.cash_txns_to_trash();
