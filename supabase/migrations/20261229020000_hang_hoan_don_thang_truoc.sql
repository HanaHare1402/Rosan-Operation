-- Tồn kho: CỘNG ĐỦ HÀNG HOÀN của đơn gửi trước đó.
--   Lỗi cũ: bảng Tồn kho chỉ đọc đơn GỬI trong khoảng một tháng gần đây (hoặc từ mốc kiểm kho), nên đơn gửi sớm hơn mà kho bấm
--   "đã hoàn" sau mốc kiểm kho không được cộng lại vào tồn; mốc này còn lùi thêm mỗi ngày nên tồn tự giảm dần.
--   Sửa: đọc thêm đơn có NGÀY HOÀN từ mốc cần xem. Cột Đã gửi, phiếu nhập, chuyển kho, điều chỉnh không đổi.
-- Chỉ sửa cách tính, không sửa số liệu đã nhập. Chạy lại nhiều lần không lỗi. Hàm đang chạy khác bản dự kiến thì dừng, không đổi gì.
begin;
do $$
declare r record; s text;
begin
  for r in select * from (values
    ('public.stock_ship_facts(date)', 'where r.shd >= p_since', 'where (r.shd >= p_since or r.rd >= p_since)'),
    ('public.stock_ship_facts(date)', 'where a.shd >= p_since', 'where (a.shd >= p_since or a.rd >= p_since)'),
    ('public.stock_report_old()', 'where o.shipped_at >= (select d from since) and',
     'where (o.shipped_at >= (select d from since) or (o.returned_at >= (select d from since) and o.shipped_at is not null)) and')
  ) x(fn, cu, moi) loop
    if to_regprocedure(r.fn) is null then raise exception 'Không thấy hàm %. Chưa sửa gì. Gửi thông báo này cho người làm web.', r.fn; end if;
    s := pg_get_functiondef(to_regprocedure(r.fn));
    continue when position(r.moi in s) > 0;
    if length(s) - length(replace(s, r.cu, '')) <> length(r.cu) then
      raise exception 'Hàm % khác bản dự kiến nên chưa sửa gì. Gửi thông báo này cho người làm web.', r.fn;
    end if;
    execute replace(s, r.cu, r.moi);
  end loop;
end $$;
notify pgrst, 'reload schema';
commit;

-- KẾT QUẢ: tổng hàng hoàn đang cộng của từng kho sau khi sửa.
select w.name as kho, sum(s.hoan) as hang_hoan_dang_cong, sum(s.on_hand - coalesce(s.cho_gui, 0)) as co_the_ban
from public.stock_report_core() s join public.warehouses w on w.id = s.wh_id group by 1 order by 1;
