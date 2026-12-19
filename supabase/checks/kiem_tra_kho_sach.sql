-- Kiểm tra vì sao kho bật "Lấy mã hàng theo mã mẫu mã" (Kho sách) vẫn hiện mã sản phẩm. CHỈ ĐỌC, không sửa gì.
-- Kết quả: mỗi dòng một mục kiểm tra (cột muc) và giá trị (cột ket_qua).
with w as (
  select w.id, w.name, coalesce(w.pos_shop_ids, '{}'::text[]) as shops,
         array(select lower(btrim(x)) from unnest(w.pos_names) x where btrim(x) <> '') as names
  from public.warehouses w where w.code_variant order by w.sort limit 1
),
don as (   -- dòng hàng của đơn kho này trong 30 ngày
  select i->>'code' as code, nullif(btrim(i->>'vcode'), '') as vcode, i ? 'vcode' as co_khoa
  from public.orders o, w, jsonb_array_elements(coalesce(o.items, '[]'::jsonb)) i
  where o.inserted_at >= now() - interval '30 days'
    and (case when cardinality(w.shops) > 0 then o.shop_id = any(w.shops) else lower(btrim(o.warehouse)) = any(w.names) end)
)
select 1 as stt, 'Đã chạy file 20261223230000_kho_sach_ma_mau_ma.sql' as muc,
       case when to_regprocedure('public.stock_vkey(text)') is not null then 'Đã chạy' else 'CHƯA CHẠY' end as ket_qua
union all select 2, 'Kho bật mã mẫu mã',
       coalesce((select name || ' — gán theo ' || case when cardinality(shops) > 0 then 'shop POS: ' || array_to_string(shops, ', ') else 'tên kho POS: ' || array_to_string(names, ', ') end from w), 'KHÔNG có kho nào bật')
union all select 3, 'Danh mục mẫu mã từ POS: số mẫu mã / có mã mẫu mã',
       (select count(*) || ' / ' || count(vcode) from public.pos_products)
union all select 4, 'Danh mục mẫu mã cập nhật lần cuối',
       coalesce((select to_char(max(updated_at) at time zone 'Asia/Ho_Chi_Minh', 'DD/MM/YYYY HH24:MI') from public.pos_products), 'CHƯA có danh mục')
union all select 5, 'Mẫu: mã G042-0000778, G042-0000880, G042-0000944 trên danh mục POS',
       coalesce((select string_agg(code || ' → mã mẫu mã ' || coalesce(vcode, '(trống)'), '; ') from public.pos_products
                 where lower(code) in ('g042-0000778', 'g042-0000880', 'g042-0000944')), 'Không thấy các mã này trong danh mục')
union all select 6, 'Đơn 30 ngày của kho: dòng hàng / đã có mã mẫu mã / chưa điền (chưa chạy điền đơn cũ)',
       (select count(*) || ' / ' || count(vcode) || ' / ' || count(*) filter (where not co_khoa) from don)
union all select 7, 'Mẫu dòng hàng trong đơn (mã sản phẩm → mã mẫu mã)',
       coalesce((select string_agg(x, '; ') from (select distinct code || ' → ' || coalesce(vcode, '(trống)') as x from don limit 12) t), 'Không có đơn')
order by 1;
