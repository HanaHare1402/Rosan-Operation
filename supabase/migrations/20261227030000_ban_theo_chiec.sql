-- Hai mã mua theo set nhưng bán theo chiếc: Steel Zip Ties (1 set = 30 chiếc), Magnetic Mine Cubes (1 set = 25 chiếc).
-- Chỉ đổi cách bán để giá vốn chia về từng chiếc; số lượng, tiền hàng, cước, giá 1 set không đổi. Giá vốn năm 2026 không đổi.
-- Chạy lại nhiều lần không lỗi. Cần chạy trước: 20261227010000_gia_von_tu_mua_hang.sql.
update public.po_orders set sell_unit = 'pcs', set_size = case upper(code) when 'HT2322' then 30 else 25 end, sell_checked = true
where upper(code) in ('HT2322', 'HT775') and unit = 'set' and sell_unit = 'set' and status <> 'huy';

select o.code as ma, i.name_en as ten, o.recv_date as ngay_ve, round(o.unit_cost) as gia_1_set, o.set_size as so_chiec_1_set, o.sell_unit as ban_theo, round(o.sell_cost, 1) as gia_von_1_chiec
from public.po_orders o join public.po_items i on i.code = o.code
where upper(o.code) in ('HT2322', 'HT775') and o.status <> 'huy' order by 1, 3 desc nulls first;
