-- Lịch tự lấy tỷ giá BÁN của Vietcombank (USD, CNY, THB) lúc 9:00 sáng giờ Việt Nam (02:00 giờ UTC) mỗi ngày.
-- Mỗi lần lấy lại 3 ngày gần nhất (bù hôm trước nếu lỗi). Ngày kế toán đã nhập tay thì giữ số của kế toán.
-- Chạy trong SQL Editor sau khi: (1) đã chạy migration 20261215000000_fx_rates.sql, (2) function fx-vcb đã deploy (tự deploy khi gộp vào main).
-- Chạy lại file này thì lịch được thay bằng lịch mới.
-- Dự án khác thì thay aiigqdwhqstnyiopdxrt trong URL bên dưới bằng mã dự án (https://<mã>.supabase.co).

create extension if not exists pg_cron;
create extension if not exists pg_net;

select vault.create_secret(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 'cron_secret', 'Mã để pg_cron gọi function')
where not exists (select 1 from vault.secrets where name = 'cron_secret');

select cron.schedule('fx-vcb-daily', '0 2 * * *', $$
  select net.http_post(
    url := 'https://aiigqdwhqstnyiopdxrt.supabase.co/functions/v1/fx-vcb',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret')
    ),
    body := '{"action":"sync","days":3}'::jsonb,
    timeout_milliseconds := 60000
  );
$$);

-- Xem lịch đã chạy chưa:   select * from cron.job_run_details where jobid = (select jobid from cron.job where jobname = 'fx-vcb-daily') order by start_time desc limit 10;
-- Xem kết quả lần gọi:     select status_code, content from net._http_response order by created desc limit 5;
-- Tắt lịch:                select cron.unschedule('fx-vcb-daily');
