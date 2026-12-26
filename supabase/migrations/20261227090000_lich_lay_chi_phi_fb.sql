-- Đặt lại lịch tự lấy chi phí Facebook (2 tiếng một lần, phút 20) và cho biết trước đó lịch đang thế nào.
-- Lý do: hai lần lấy gần nhất ghi trên web đều là lượt bấm "Lấy ngay", không có lượt nào của lịch tự chạy.
-- File này: (1) ghi lại tình trạng cũ, (2) đặt lịch, (3) gọi thử một lượt ngay. Không sửa số chi phí nào.
-- Chạy lại nhiều lần không lỗi (lịch cùng tên được thay, không bị nhân đôi).

create extension if not exists pg_cron;
create extension if not exists pg_net;

drop table if exists pg_temp.fb_tt;
create temp table fb_tt (stt serial, muc text, ket_qua text);

do $$
declare j record; r record; n int := 0;
begin
  for j in execute 'select jobid, schedule, active, command from cron.job where command like ''%/functions/v1/fb-ads%''' loop
    n := n + 1;
    insert into fb_tt (muc, ket_qua) values ('Lịch trước khi chạy file', format('đã có (%s), %s', j.schedule, case when j.active then 'đang bật' else 'ĐANG TẮT' end));
    for r in execute format('select status, start_time, left(coalesce(return_message, ''''), 160) as m from cron.job_run_details where jobid = %s order by runid desc limit 3', j.jobid) loop
      insert into fb_tt (muc, ket_qua) values ('Lượt gọi gần đây', format('%s · %s · %s', to_char(r.start_time at time zone 'Asia/Ho_Chi_Minh', 'DD/MM HH24:MI'), r.status, r.m));
    end loop;
  end loop;
  if n = 0 then insert into fb_tt (muc, ket_qua) values ('Lịch trước khi chạy file', 'CHƯA CÓ LỊCH: web chỉ lấy khi có người bấm Lấy ngay'); end if;
exception when others then insert into fb_tt (muc, ket_qua) values ('Lịch trước khi chạy file', 'không đọc được: ' || sqlerrm);
end $$;

-- Máy chủ trả lời gì cho các lượt gọi lúc phút 20–24 (chỉ giữ vài giờ gần nhất).
do $$
declare r record;
begin
  for r in execute 'select created, status_code, timed_out, left(coalesce(error_msg, content, ''''), 220) as m from net._http_response
                    where extract(minute from created) between 20 and 24 order by id desc limit 3' loop
    insert into fb_tt (muc, ket_qua) values ('Máy chủ trả lời', format('%s · mã %s%s · %s', to_char(r.created at time zone 'Asia/Ho_Chi_Minh', 'DD/MM HH24:MI'), coalesce(r.status_code::text, '-'), case when r.timed_out then ' · quá giờ' else '' end, r.m));
  end loop;
exception when others then insert into fb_tt (muc, ket_qua) values ('Máy chủ trả lời', 'không đọc được: ' || sqlerrm);
end $$;

insert into fb_tt (muc, ket_qua)
select 'Trạng thái trên web', format('thử gần nhất %s · thành công gần nhất %s · %s', coalesce(to_char(last_run_at at time zone 'Asia/Ho_Chi_Minh', 'DD/MM HH24:MI'), 'chưa'),
  coalesce(to_char(last_ok_at at time zone 'Asia/Ho_Chi_Minh', 'DD/MM HH24:MI'), 'chưa'), coalesce(left(message, 300), 'không có lỗi ghi lại'))
from public.fb_sync_state where id = 1;

select vault.create_secret(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 'cron_secret', 'Mã để pg_cron gọi function')
where not exists (select 1 from vault.secrets where name = 'cron_secret');

-- Lịch cũ trỏ cùng chỗ nhưng khác tên (nếu có) thì bỏ, tránh gọi hai lần.
select cron.unschedule(jobid) from cron.job where command like '%/functions/v1/fb-ads%' and jobname is distinct from 'fb-ads-sync';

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
select cron.alter_job(jobid, active := true) from cron.job where jobname = 'fb-ads-sync' and not active;

-- Gọi thử ngay một lượt, đúng câu lệnh của lịch.
do $$ declare c text; begin
  select command into c from cron.job where jobname = 'fb-ads-sync';
  execute c;
  insert into fb_tt (muc, ket_qua) values ('Bây giờ', 'Đã đặt lịch 2 tiếng một lần và gọi thử một lượt. Chờ 3 phút rồi tải lại trang Chi phí ads.');
end $$;

select muc, ket_qua from fb_tt order by stt;
