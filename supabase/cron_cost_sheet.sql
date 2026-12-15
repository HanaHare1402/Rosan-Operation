-- Lịch tự lấy giá nhập hàng từ Google Sheet theo dõi đặt hàng, MỖI GIỜ (phút thứ 17).
-- Link file dán ở Cài đặt → Giá vốn → "Tự cập nhật từ Google Sheet" (file chia sẻ "Bất kỳ ai có đường liên kết đều xem được").
-- Chạy trong SQL Editor sau khi function cost-sheet đã deploy (tự deploy khi gộp vào main). Chạy lại file này thì lịch được thay bằng lịch mới.
-- Dự án khác thì thay aiigqdwhqstnyiopdxrt trong URL bên dưới bằng mã dự án (https://<mã>.supabase.co).

create extension if not exists pg_cron;
create extension if not exists pg_net;

select vault.create_secret(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 'cron_secret', 'Mã để pg_cron gọi function')
where not exists (select 1 from vault.secrets where name = 'cron_secret');

select cron.schedule('cost-sheet-hourly', '17 * * * *', $$
  select net.http_post(
    url := 'https://aiigqdwhqstnyiopdxrt.supabase.co/functions/v1/cost-sheet',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret')
    ),
    body := '{"action":"sync"}'::jsonb,
    timeout_milliseconds := 120000
  );
$$);

-- Xem lịch đã chạy chưa:   select * from cron.job_run_details where jobid = (select jobid from cron.job where jobname = 'cost-sheet-hourly') order by start_time desc limit 10;
-- Xem kết quả lần gọi:     select status_code, content from net._http_response order by created desc limit 5;
-- Tắt lịch:                select cron.unschedule('cost-sheet-hourly');
