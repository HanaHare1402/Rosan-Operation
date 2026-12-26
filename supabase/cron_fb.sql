-- Bản mới có kèm chẩn đoán: supabase/migrations/20261227090000_lich_lay_chi_phi_fb.sql (cùng một lịch, chạy file nào cũng được).
-- Lịch tự lấy chi phí quảng cáo Facebook, 2 tiếng một lần (phút 20, giờ UTC), mỗi lần lấy lại 3 ngày gần nhất.
-- Chạy trong SQL Editor sau khi: (1) đã chạy migration 20261212000000_fb_ads.sql, (2) function fb-ads đã deploy,
-- (3) đã thêm FB_ACCESS_TOKEN ở Edge Functions → Secrets. Chạy lại file này thì lịch được thay bằng lịch mới.
-- Dự án khác thì thay aiigqdwhqstnyiopdxrt trong URL bên dưới bằng mã dự án (https://<mã>.supabase.co).

create extension if not exists pg_cron;
create extension if not exists pg_net;

select vault.create_secret(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 'cron_secret', 'Mã để pg_cron gọi function')
where not exists (select 1 from vault.secrets where name = 'cron_secret');

select cron.schedule('fb-ads-sync', '20 */2 * * *', $$
  select net.http_post(
    url := 'https://aiigqdwhqstnyiopdxrt.supabase.co/functions/v1/fb-ads',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret')
    ),
    body := '{"action":"sync","days":3}'::jsonb,
    timeout_milliseconds := 150000
  );
$$);

-- Xem lịch đã chạy chưa:   select * from cron.job_run_details order by start_time desc limit 10;
-- Tắt lịch:                select cron.unschedule('fb-ads-sync');
