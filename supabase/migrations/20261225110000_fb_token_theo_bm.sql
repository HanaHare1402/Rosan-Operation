-- Chi phí Facebook: mỗi Business Manager (BM) một token (giống mỗi cửa hàng POS một API key).
--   * fb_tokens: tên BM + token cất trong Vault (trình duyệt không bao giờ đọc được token, chỉ thấy 4 ký tự cuối).
--   * Token chung cũ (FB_ACCESS_TOKEN ở Edge Function Secrets) vẫn dùng như một BM.
--   * Function fb-ads hỏi từng token xem được tài khoản quảng cáo nào; tài khoản nhiều BM cùng thấy chỉ lấy một lần.
--   * admin_fb_token_save / admin_fb_token_delete / admin_fb_token_active: chỉ admin (Chi phí ads → khung Facebook).
-- Chạy lại nhiều lần không lỗi.

begin;

create table if not exists public.fb_tokens (
  id text primary key default replace(gen_random_uuid()::text, '-', ''),
  name text not null,
  secret_id uuid,
  hint text,                       -- 4 ký tự cuối của token
  active boolean not null default true,
  accounts int,                    -- số tài khoản quảng cáo token xem được ở lần lấy gần nhất
  last_ok_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.fb_tokens enable row level security;
revoke all on public.fb_tokens from public, anon, authenticated;
grant select (id, name, hint, active, accounts, last_ok_at, last_error, created_at, updated_at) on public.fb_tokens to authenticated;
drop policy if exists fb_tokens_read on public.fb_tokens;
create policy fb_tokens_read on public.fb_tokens for select to authenticated
  using ((select public.has_role('admin', 'quan_ly', 'ke_toan')));

alter table public.fb_ad_accounts add column if not exists token_id text;   -- token lấy được tài khoản này (null = token chung)

create or replace function public.admin_fb_token_save(p_id text, p_name text, p_token text) returns text
language plpgsql security definer set search_path = public, vault as $$
declare sid uuid; tid text := nullif(btrim(coalesce(p_id, '')), ''); nm text := btrim(coalesce(p_name, '')); tk text := btrim(coalesce(p_token, ''));
begin
  if not public.is_admin() then raise exception 'Chỉ admin được thêm / sửa token Facebook' using errcode = '42501'; end if;
  if nm = '' then raise exception 'Nhập tên BM.'; end if;
  if tk <> '' and length(tk) < 50 then raise exception 'Token Facebook quá ngắn - kiểm tra đã chép đủ chưa.'; end if;
  if tid is null then
    if tk = '' then raise exception 'Dán token của BM.'; end if;
    insert into public.fb_tokens (name) values (nm) returning id into tid;
  else
    select secret_id into sid from public.fb_tokens where id = tid;
    if not found then raise exception 'Không tìm thấy BM (có thể đã bị xoá). Tải lại trang.'; end if;
    update public.fb_tokens set name = nm, updated_at = now() where id = tid;
  end if;
  if tk <> '' then
    if sid is null then
      sid := vault.create_secret(tk, 'fb_token_' || tid || '_' || extract(epoch from now())::bigint, 'Facebook token BM ' || nm);
    else
      perform vault.update_secret(sid, tk);
    end if;
    update public.fb_tokens set secret_id = sid, hint = right(tk, 4), last_error = null, updated_at = now() where id = tid;
  end if;
  return tid;
end $$;
revoke all on function public.admin_fb_token_save(text, text, text) from public, anon;
grant execute on function public.admin_fb_token_save(text, text, text) to authenticated;

create or replace function public.admin_fb_token_delete(p_id text) returns void
language plpgsql security definer set search_path = public, vault as $$
declare sid uuid;
begin
  if not public.is_admin() then raise exception 'Chỉ admin được xoá token Facebook' using errcode = '42501'; end if;
  select secret_id into sid from public.fb_tokens where id = p_id;
  if sid is not null then delete from vault.secrets where id = sid; end if;
  delete from public.fb_tokens where id = p_id;
end $$;
revoke all on function public.admin_fb_token_delete(text) from public, anon;
grant execute on function public.admin_fb_token_delete(text) to authenticated;

create or replace function public.admin_fb_token_active(p_id text, p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Chỉ admin được bật / tắt token Facebook' using errcode = '42501'; end if;
  update public.fb_tokens set active = coalesce(p_on, true), updated_at = now() where id = p_id;
end $$;
revoke all on function public.admin_fb_token_active(text, boolean) from public, anon;
grant execute on function public.admin_fb_token_active(text, boolean) to authenticated;

-- Chỉ server (function fb-ads, service_role) đọc được token.
create or replace function public.internal_fb_tokens() returns table (id text, name text, token text)
language sql stable security definer set search_path = public, vault as $$
  select t.id, t.name, ds.decrypted_secret from public.fb_tokens t
  join vault.decrypted_secrets ds on ds.id = t.secret_id
  where t.active order by t.created_at
$$;
revoke all on function public.internal_fb_tokens() from public, anon, authenticated;
grant execute on function public.internal_fb_tokens() to service_role;

commit;
notify pgrst, 'reload schema';
