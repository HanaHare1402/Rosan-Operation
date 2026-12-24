-- Mua hàng: gõ mã HOẶC tên (Anh / Việt) là ra sản phẩm, gồm cả sản phẩm đã có trên POS mà chưa từng khai báo ở danh mục mua hàng.
-- Chỉ thêm hàm đọc, không sửa dữ liệu. Chạy sau 20261226020000_mua_hang.sql. Chạy lại nhiều lần không lỗi.

-- Bỏ dấu tiếng Việt để gõ không dấu vẫn tìm được.
create or replace function public.po_norm(p text) returns text
language sql immutable parallel safe set search_path = public as $$
  select replace(regexp_replace(normalize(lower(btrim(regexp_replace(coalesce(p, ''), '\s+', ' ', 'g'))), NFD), '[' || chr(768) || '-' || chr(879) || ']', '', 'g'), 'đ', 'd') $$;
revoke all on function public.po_norm(text) from public, anon, authenticated;

create or replace function public.po_search(p_q text) returns jsonb
language sql stable security definer set search_path = public as $$
  with q as (select lower(btrim(p_q)) t, public.po_norm(p_q) n),
  c as (
    -- danh mục mua hàng (đã khai báo)
    select i.code, i.name_vi, i.name_en, true as dm, null::text as vcode from public.po_items i
    union all
    -- sản phẩm trên POS, mỗi mã một dòng; bỏ mã đã có trong danh mục
    select p.code, (select n.name_vi from public.product_names n where n.product_key = lower(btrim(p.name))), p.name, false, p.vc
      from (select min(code) code, min(name) name, string_agg(distinct lower(vcode), ' ') vc from public.pos_products
             where btrim(coalesce(code, '')) <> '' group by lower(btrim(code))) p
     where not exists (select 1 from public.po_items i where upper(p.code) in (upper(i.code), upper(nullif(btrim(i.pos_code), ''))))
  ),
  m as (
    select c.*, case when lower(c.code) = q.t then 0 when q.t = any (string_to_array(coalesce(c.vcode, ''), ' ')) then 1
                     when lower(btrim(c.name_en)) = q.t or lower(btrim(c.name_vi)) = q.t then 2
                     when strpos(lower(c.code), q.t) = 1 then 3 when strpos(lower(coalesce(c.name_en, '')), q.t) = 1 then 4 else 5 end as r
      from c, q
     where q.t <> '' and (strpos(lower(c.code), q.t) > 0 or q.t = any (string_to_array(coalesce(c.vcode, ''), ' '))
        or strpos(lower(coalesce(c.name_en, '')), q.t) > 0 or (q.n <> '' and strpos(public.po_norm(coalesce(c.name_vi, '')), q.n) > 0))
     order by r, c.dm desc, c.code limit 8
  )
  select case when public.po_can() then coalesce((select jsonb_agg(jsonb_build_object('code', code, 'name_vi', name_vi, 'name_en', name_en, 'dm', dm, 'exact', r < 2) order by r, dm desc, code) from m), '[]') end $$;
revoke all on function public.po_search(text) from public, anon;
grant execute on function public.po_search(text) to authenticated;
notify pgrst, 'reload schema';
select 'Đã bật tìm sản phẩm theo mã hoặc tên ở trang Mua hàng.' as ket_qua;
