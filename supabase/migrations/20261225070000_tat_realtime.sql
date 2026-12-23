-- Giảm tải database: tắt phần "nghe thay đổi trực tiếp" (Supabase Realtime - postgres_changes) không còn dùng.
--
-- Vì sao: lệnh tốn nhất trong pg_stat_statements là "SELECT wal->>... as type, ... as schema, ... as table" - đó là Realtime
-- đọc liên tục nhật ký ghi (WAL) của CẢ database (mỗi lần đồng bộ POS ghi hàng nghìn đơn) để tìm thay đổi của các bảng
-- đã đăng ký nghe. Web đã bỏ nghe thay đổi từ trước (js/settings-db.js), nhưng các bảng vẫn còn đăng ký, và tab trình duyệt
-- mở bản web cũ vẫn có thể giữ đăng ký → máy chủ vẫn đọc nhật ký liên tục.
--
-- File này: bỏ mọi bảng public khỏi publication supabase_realtime và xoá các đăng ký nghe còn sót.
-- Không ảnh hưởng: hiển thị "ai đang online" (presence) không cần phần này; dữ liệu không thay đổi.
-- Chạy lại nhiều lần không lỗi.

do $$
declare t record; n int := 0;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    for t in select schemaname, tablename from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' loop
      execute format('alter publication supabase_realtime drop table %I.%I', t.schemaname, t.tablename);
      n := n + 1;
    end loop;
  end if;
  raise notice 'Đã bỏ % bảng khỏi Realtime', n;
  -- Đăng ký nghe còn sót (tab cũ): xoá; tab cũ tải lại trang sẽ dùng bản web mới (không nghe nữa).
  if to_regclass('realtime.subscription') is not null then
    begin
      execute 'delete from realtime.subscription where true';
    exception when others then raise notice 'Không xoá được đăng ký cũ (%), bỏ qua - không ảnh hưởng.', sqlerrm;
    end;
  end if;
end $$;

-- Kiểm tra: phải ra 0 dòng.
select schemaname, tablename from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public';
