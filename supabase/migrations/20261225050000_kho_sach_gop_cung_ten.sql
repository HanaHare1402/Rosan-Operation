-- Kho bật "Lấy mã hàng theo mã mẫu mã" (Kho sách): các mã CÙNG TÊN sản phẩm trên POS tự tính chung vào một mã
-- (chủ dự án yêu cầu 23/12/2026). VD cùng một cuốn sách có mã ở shop này và mã khác ở shop kia → một dòng tồn kho.
--
-- Cách làm (giống phần mã mẫu mã, chỉ đổi hàm stock_vkey - hàm này CHỈ dùng cho kho bật mã mẫu mã; các kho khác không đổi gì):
--   * Quy đổi lúc TÍNH: đơn bán, hàng hoàn, phiếu kho, số kiểm kho của Kho sách đều qua stock_vkey. Không sửa / xoá dữ liệu đã lưu,
--     nên chỉnh lại sau này (đổi tên trên POS, gộp tay) thì số tự tính lại đúng.
--   * Mỗi mẫu mã trên POS có một "mã" = mã mẫu mã (không có thì mã sản phẩm). Các mã có cùng tên sản phẩm (không phân biệt
--     hoa / thường, khoảng trắng hai đầu) gộp về MỘT mã chính: ưu tiên mã tự đặt (VD "LTA") hơn mã POS tự sinh (VD "G042-0000880"),
--     rồi theo thứ tự chữ cái.
--   * An toàn: sản phẩm POS có NHIỀU mẫu mã (nhiều phiên bản cùng tên sản phẩm) thì cả nhóm tên đó KHÔNG gộp - có thể là sách khác nhau thật.
--   * Mã đã gộp tay (Kho hàng → Combo → Gộp hai mã bất kỳ) vẫn theo lựa chọn gộp tay.
-- Chạy sau 20261223230000_kho_sach_ma_mau_ma.sql. Chạy lại nhiều lần không lỗi.

begin;

-- Bảng tra sẵn: mã (viết thường) → mã chính của nhóm cùng tên. Tự làm mới mỗi khi danh mục sản phẩm POS thay đổi
-- (đồng bộ 6 giờ / lần), để tính tồn kho không chậm hơn.
create table if not exists public.stock_vkey_name (
  k text primary key,     -- mã mẫu mã (không có thì mã sản phẩm), viết thường
  canon text not null     -- mã chính của nhóm cùng tên
);
alter table public.stock_vkey_name enable row level security;
revoke all on public.stock_vkey_name from public, anon, authenticated;
grant select on public.stock_vkey_name to authenticated;   -- trang Kho hàng dùng để quy mã file kiểm kho giống database
drop policy if exists stock_vkey_name_read on public.stock_vkey_name;
create policy stock_vkey_name_read on public.stock_vkey_name for select to authenticated using (true);

create or replace function public.stock_vkey_name_refresh() returns void
language plpgsql security definer set search_path = public set enable_nestloop = off set jit = off as $$
begin
  delete from public.stock_vkey_name where true;
  insert into public.stock_vkey_name (k, canon)
  with x as (
    select lower(btrim(name)) as n, lower(btrim(code)) as pcode, coalesce(nullif(btrim(vcode), ''), btrim(code)) as k
    from public.pos_products where coalesce(btrim(name), '') <> '' and coalesce(btrim(code), '') <> ''
  ),
  bad as (  -- tên có sản phẩm nhiều mẫu mã: không gộp nhóm đó
    select distinct n from x group by n, pcode having count(distinct lower(k)) > 1
  ),
  ok as (   -- nhóm tên có từ 2 mã trở lên
    select n from x where n not in (select n from bad) group by n having count(distinct lower(k)) > 1
  ),
  c as (
    select distinct on (x.n) x.n, x.k as canon from x join ok using (n)
    order by x.n, (x.k ~ '^[A-Za-z][0-9]{2,4}-[0-9]+$'), lower(x.k), x.k
  ),
  kn as (   -- một mã thuộc đúng một tên thì mới gộp
    select lower(k) as k, min(n) as n from x group by lower(k) having count(distinct n) = 1
  )
  select kn.k, c.canon from kn join c on c.n = kn.n;
end $$;
revoke all on function public.stock_vkey_name_refresh() from public, anon, authenticated;

create or replace function public.stock_vkey_name_trg() returns trigger
language plpgsql security definer set search_path = public as $$
begin perform public.stock_vkey_name_refresh(); return null; end $$;
drop trigger if exists pos_products_vkey_name on public.pos_products;
create trigger pos_products_vkey_name after insert or update or delete on public.pos_products
  for each statement execute function public.stock_vkey_name_trg();

select public.stock_vkey_name_refresh();

create or replace function public.stock_vkey(p_code text) returns text
language sql stable as $$
  with m as (    -- mã đã gộp tay: theo lựa chọn gộp tay
    select (select a.code from public.product_aliases a where a.alias_key = lower(btrim(p_code)) and a.manual) as man
  ),
  c1 as (select coalesce((select man from m), btrim(p_code)) as c),
  pc as (        -- mã cũ → mã sản phẩm hiện tại
    select coalesce((select a.code from public.product_aliases a, c1 where a.alias_key = lower(c1.c)), (select c from c1)) as c
  ),
  v as (         -- mã mẫu mã giữ nguyên; mã sản phẩm có đúng 1 mã mẫu mã → mã mẫu mã đó
    select case
      when exists (select 1 from public.pos_products p, c1 where p.vcode is not null and lower(p.vcode) = lower(c1.c)) then (select c from c1)
      else coalesce((select min(p.vcode) from public.pos_products p, pc
                     where lower(p.code) = lower(pc.c) and p.vcode is not null having count(distinct lower(p.vcode)) = 1),
                    (select c from pc))
    end as k
  )
  -- cùng tên sản phẩm → mã chính của nhóm (trừ mã đã gộp tay)
  select case when (select man from m) is null
    then coalesce((select n.canon from public.stock_vkey_name n, v where n.k = lower(v.k)), (select k from v))
    else (select k from v) end
$$;
revoke all on function public.stock_vkey(text) from public, anon, authenticated;

commit;
