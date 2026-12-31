-- Đối soát COD: cho phép cấp TOÀN QUYỀN màn này cho riêng từng tài khoản kế toán viên (thêm: tải file cước, xoá file COD / file cước).
--   * Danh sách người được cấp nằm ở bảng cod_full_users; chỉ sửa được bằng SQL Editor, không ai tự cấp cho mình trên web.
--   * Chỉ có tác dụng khi tài khoản đang là Kế toán viên. Kế toán viên khác và mọi màn khác giữ nguyên quyền cũ.
--   * Chạy lại nhiều lần không lỗi. Hàm trên database khác bản đã biết thì dừng, không sửa gì.
begin;
create table if not exists public.cod_full_users (user_id uuid primary key references public.profiles(id) on delete cascade, created_at timestamptz not null default now());
alter table public.cod_full_users enable row level security;
revoke all on public.cod_full_users from public, anon, authenticated;

create or replace function public.cod_full() returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.cod_full_users u join public.profiles p on p.id = u.user_id where u.user_id = auth.uid() and p.role::text = 'ke_toan_vien')
$$;
revoke all on function public.cod_full() from public, anon;
grant execute on function public.cod_full() to authenticated;

do $$ declare r record; src text; begin
  for r in select * from (values
    ('public.cod_receipts_delete_file(text)', $a$not in ('admin', 'ke_toan') then$a$, $b$not in ('admin', 'ke_toan') and not (select public.cod_full()) then$b$),
    ('public.ship_fees_delete_file(text)', $a$not in ('admin', 'ke_toan') then$a$, $b$not in ('admin', 'ke_toan') and not (select public.cod_full()) then$b$),
    ('public.ship_fees_save(jsonb,text,text,text)', $a$not in ('admin', 'ke_toan') then$a$, $b$not in ('admin', 'ke_toan') and not (select public.cod_full()) then$b$),
    ('public.jt_file_done(text,text,bigint,date,date,numeric,numeric,jsonb,text)', $a$if p_kind = 'ship' and not (select public.has_role('admin', 'ke_toan')) then$a$, $b$if p_kind = 'ship' and not (select public.has_role('admin', 'ke_toan')) and not (select public.cod_full()) then$b$)
  ) v(fn, a, b) loop
    if to_regprocedure(r.fn) is null then raise exception 'Chưa có hàm %. Chạy file 20261229060000_doi_soat_jt_theo_dot.sql trước rồi chạy lại file này.', r.fn; end if;
    src := pg_get_functiondef(r.fn::regprocedure);
    if position('public.cod_full()' in src) > 0 then continue; end if;
    if (length(src) - length(replace(src, r.a, ''))) / length(r.a) <> 1 then raise exception 'Hàm % khác bản đã biết, dừng lại, không sửa gì.', r.fn; end if;
    execute replace(src, r.a, r.b);
  end loop;
end $$;
commit;
select 'Đã mở được quyền riêng cho màn Đối soát COD. Chạy tiếp đoạn cấp quyền cho từng người.' as ket_qua;
