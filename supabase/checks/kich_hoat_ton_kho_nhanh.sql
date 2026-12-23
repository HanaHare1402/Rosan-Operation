-- Bật cách tính nhanh cho Tồn kho và Nhập xuất tồn - CHỈ bật khi mọi số khớp cách cũ.
-- Cần chạy 1 lần file supabase/migrations/20261225080000_kiem_tra_ton_kho_tung_phan.sql trước.
-- Mỗi lần bấm Run kiểm tra trong ~35 giây rồi dừng, lưu tiến độ. Kết quả là 1 dòng chữ:
--   "ĐANG KIỂM TRA: xong x / y phần" → bấm Run lại (làm tiếp từ chỗ dừng);
--   "ĐÃ BẬT ..." là xong; "Chưa kiểm tra được ..." thì làm theo hướng dẫn trong dòng đó;
--   "CHƯA BẬT ..." thì gửi dòng đó cho người hỗ trợ (web vẫn dùng cách cũ, số vẫn đúng).
select public.stock_fast_check_part() as ket_qua;
