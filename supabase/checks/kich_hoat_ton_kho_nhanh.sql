-- Bật cách tính nhanh cho Tồn kho và Nhập xuất tồn - CHỈ bật khi mọi số khớp cách cũ.
-- Chạy sau khi đã chạy 20261223210000_sua_ton_kho_theo_shop_mau_ma.sql và bảng tổng hợp đã làm xong.
-- Kết quả là 1 dòng chữ: "ĐÃ BẬT ..." là xong; "Chưa kiểm tra được ..." thì làm theo hướng dẫn trong dòng đó;
-- "CHƯA BẬT ..." thì gửi dòng đó cho người hỗ trợ (web vẫn dùng cách cũ, số vẫn đúng).
select public.stock_fast_check() as ket_qua;
