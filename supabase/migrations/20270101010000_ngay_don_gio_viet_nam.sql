-- Chia ngày của đơn theo giờ Việt Nam để số đơn theo ngày / tháng trên web khớp màn hình POS (POS đang hiện giờ Việt Nam).
--   * Chạy file này CHƯA đổi số nào. Số chỉ đổi khi chạy tiếp: select public.order_day_run('ngày bắt đầu áp dụng');
--   * Chỉ đổi NGÀY của đơn tạo lúc 23:00 - 24:00 giờ Việt Nam (lùi về đúng ngày Việt Nam). Không tính lại giá vốn, nhân sự, kênh.
--   * Tồn kho, đối soát COD tính theo ngày gửi / ngày hoàn nên giữ nguyên. Múi giờ của thị trường trong Cài đặt giữ nguyên.
--   * Quay lại cách cũ: select public.order_day_run(null);
begin;
-- Ngày của đơn. p_cut = ngày bắt đầu dùng giờ Việt Nam; đơn trước mốc theo giờ thị trường như cũ nhưng không vượt sang mốc mới,
-- nên không đơn nào bị đếm hai lần hay mất ở chỗ giao nhau.
create or replace function public.order_day(p_at timestamptz, p_tz text, p_cut date) returns date language sql stable as $$
  select case when p_cut is null then (p_at at time zone p_tz)::date
              when (p_at at time zone 'Asia/Ho_Chi_Minh')::date >= p_cut then (p_at at time zone 'Asia/Ho_Chi_Minh')::date
              else least((p_at at time zone p_tz)::date, p_cut - 1) end
$$;
create or replace function public.order_day_cut() returns date language sql stable security definer set search_path = public as $$
  select (value->>'from')::date from public.app_settings where key = 'order_day_vn'
$$;

do $$
declare s text; a text; b text;
begin
  s := pg_get_functiondef('public.order_derive()'::regprocedure);
  if position('order_day_cut' in s) = 0 then
    a := $a$new.local_day := (coalesce(new.inserted_at, now()) at time zone coalesce((select m.timezone from public.markets m where m.id = new.market_id), 'Asia/Ho_Chi_Minh'))::date;$a$;
    b := $b$new.local_day := public.order_day(coalesce(new.inserted_at, now()), coalesce((select m.timezone from public.markets m where m.id = new.market_id), 'Asia/Ho_Chi_Minh'), public.order_day_cut());$b$;
    if (length(s) - length(replace(s, a, ''))) <> length(a) then raise exception 'Hàm order_derive khác bản dự kiến nên chưa sửa gì.'; end if;
    s := replace(s, a, b);
    a := E'\nbegin\n';
    if position(a in s) = 0 then raise exception 'Hàm order_derive khác bản dự kiến nên chưa sửa gì.'; end if;
    -- order_day_run chỉ đổi ngày: bỏ qua mọi phần tính lại khác.
    s := overlay(s placing E'\nbegin\n  if tg_op = ''UPDATE'' and current_setting(''app.only_day'', true) = ''1'' then return new; end if;\n' from position(a in s) for length(a));
    execute s;
  end if;
  s := pg_get_functiondef('public.order_utm_channel()'::regprocedure);
  if position('app.only_day' in s) = 0 then
    a := E'\nbegin\n';
    if position(a in s) = 0 then raise exception 'Hàm order_utm_channel khác bản dự kiến nên chưa sửa gì.'; end if;
    execute overlay(s placing E'\nbegin\n  if tg_op = ''UPDATE'' and current_setting(''app.only_day'', true) = ''1'' then return new; end if;\n' from position(a in s) for length(a));
  end if;
end $$;

-- Đổi dần theo ngày, mỗi lần chạy khoảng 20 giây. Kết quả báo còn bao nhiêu ngày; còn thì chạy lại đúng câu đó.
create or replace function public.order_day_run(p_from date) returns text language plpgsql security definer set search_path = public as $$
declare c jsonb; old_cut date; d date; last_day date; t0 timestamptz := clock_timestamp(); k int; n int := 0; rest bigint;
begin
  if p_from < date '2026-01-01' or p_from > current_date + 60 then raise exception 'Ngày bắt đầu không hợp lệ.'; end if;
  perform pg_advisory_xact_lock(hashtext('order_day_run'));
  select value into c from public.app_settings where key = 'order_day_vn';
  old_cut := (c->>'from')::date;
  if c is null or old_cut is distinct from p_from then
    c := jsonb_build_object('from', p_from, 'next', least(old_cut, p_from) - 1);
    insert into public.app_settings (key, value, updated_at) values ('order_day_vn', c, now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  end if;
  d := (c->>'next')::date;
  select max(local_day) into last_day from public.orders;
  perform set_config('app.only_day', '1', true);
  while d <= last_day and clock_timestamp() - t0 < interval '10 seconds' loop
    update public.orders o set local_day = x.day
    from (select y.shop_id, y.pos_order_id, public.order_day(y.inserted_at, coalesce(m.timezone, 'Asia/Ho_Chi_Minh'), p_from) as day
          from public.orders y left join public.markets m on m.id = y.market_id
          where y.local_day = d and y.inserted_at is not null) x
    where o.shop_id = x.shop_id and o.pos_order_id = x.pos_order_id and x.day <> d;
    get diagnostics k = row_count; n := n + k; d := d + 1;
  end loop;
  perform set_config('app.only_day', '', true);
  update public.app_settings set value = value || jsonb_build_object('next', d), updated_at = now() where key = 'order_day_vn';
  select r.remaining into rest from public.order_daily_refresh(8000) r;
  return case when d <= last_day then format('Vừa đổi ngày %s đơn. Còn %s ngày chưa xong, bấm Run lần nữa.', n, last_day - d + 1)
              when rest > 0 then format('Vừa đổi ngày %s đơn. Đơn đã xong, còn %s phần tổng hợp, bấm Run lần nữa.', n, rest)
              else format('XONG. Lần này đổi ngày %s đơn. Đang tính ngày theo %s.', n, case when p_from is null then 'giờ của thị trường như cũ' else 'giờ Việt Nam từ ' || to_char(p_from, 'DD/MM/YYYY') end) end;
end $$;
revoke all on function public.order_day_run(date), public.order_day_cut() from public, anon, authenticated;
grant execute on function public.order_day_cut() to service_role;
commit;
select 'Đã cài xong, số trên web chưa đổi. Chạy tiếp câu chọn ngày bắt đầu.' as ket_qua;
