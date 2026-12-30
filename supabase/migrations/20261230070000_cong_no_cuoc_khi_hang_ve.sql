-- Công nợ mua hàng: cộng cước đã nhập trên đơn vào số phải trả NGAY KHI HÀNG VỀ, không chờ chốt hoá đơn cước. Bật cho AFG; HCE, TTH giữ nguyên.
--   * Chỉ đơn do chính nhà cung cấp đó vận chuyển. Đơn AFG mua hộ nhưng TTH chở: AFG chỉ tính tiền hàng.
--   * Khi hoá đơn cước được chốt sau: hoá đơn vào công nợ như cũ, kèm một dòng trừ lại cước đã tính lúc hàng về, cùng ngày hoá đơn.
--     Nhờ vậy không tính hai lần và số của tháng cũ không đổi.
--   * Chỉ đổi cách cộng báo cáo, không sửa đơn hàng, hoá đơn hay sổ thu chi. Chạy lại nhiều lần không lỗi, không ghi đè lựa chọn đã sửa trên web.
begin;
do $$ declare d text; a text; n int; begin
  if to_regclass('public.ap_partners') is null then raise exception 'Hãy chạy file 20261230000000_cong_no_mua_hang.sql trước, rồi chạy lại file này.'; end if;
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'ap_partners' and column_name = 'ship_ve') then
    alter table public.ap_partners add column ship_ve boolean not null default false;
    update public.ap_partners set ship_ve = true where id = 'AFG';
  end if;

  d := pg_get_functiondef('public.ap_report()'::regprocedure);
  if position('p.ship_ve' in d) = 0 then
    a := '    -- cước đã xác nhận trong file nhập';
    n := (length(d) - length(replace(d, a, ''))) / length(a); if n <> 1 then raise exception 'Hàm công nợ trên database khác bản đã biết (%). Chưa thay đổi gì, gửi thông báo này cho người hỗ trợ.', n; end if;
    d := replace(d, a, $x$    -- cước nhập trên đơn, tính khi hàng về
    select p.id, o.recv_date, 1, 'cuoc', o.code, 'Cước ' || o.nm, case p.cur when 'CNY' then round(y.v / o.rate, 2) else round(y.v) end, round(y.v), o.id, false
    from p join o on o.sh = p.id cross join lateral (select case when o.freight_bill is null then case when o.freight_date is null then o.freight_real end
        else case when o.freight_prev ->> 'date' is null then (o.freight_prev ->> 'real')::numeric end end v) y
    where p.ship_ve and o.status = 'da_ve' and y.v > 0
    union all
    -- hoá đơn cước chốt sau: trừ lại phần đã tính lúc hàng về
    select p.id, greatest(h.d, o.recv_date), 1, 'cuoc', o.code, 'Trừ cước đã tính khi hàng về, thay bằng hoá đơn ' || h.ref, -(case p.cur when 'CNY' then round(z.v / o.rate, 2) else round(z.v) end), -round(z.v), o.id, false
    from p join o on o.sh = p.id cross join lateral (select case when o.freight_prev ->> 'date' is null then (o.freight_prev ->> 'real')::numeric end v) y
      cross join lateral (
        select g.*, sum(g.v) over (order by g.d, g.id) cum, row_number() over (order by g.d desc, g.id desc) rn
        from (select b.id, b.bill_date d, b.ref, sum(case l.decision when 'khieu_nai' then coalesce(l.accept, 0) else l.amount end * case b.cur when 'CNY' then o.rate else 1 end) v
              from public.po_ship_lines l join public.po_ship_bills b on b.id = l.bill_id where l.order_id = o.id and b.status = 'chot' and l.decision <> 'chi_phi' group by b.id) g) h
      cross join lateral (select case when h.rn = 1 and o.freight_real is not null then y.v else least(y.v, h.cum) end - least(y.v, h.cum - h.v) v) z
    where p.ship_ve and o.status = 'da_ve' and o.freight_bill is not null and o.recv_date >= p.d0 and y.v > 0 and z.v <> 0
    union all
$x$ || a);
    a := 'and o.freight_date is null and o.freight_bill is null and o.recv_date >= p.d0';
    n := (length(d) - length(replace(d, a, ''))) / length(a); if n <> 1 then raise exception 'Hàm công nợ trên database khác bản đã biết (chờ chốt %). Chưa thay đổi gì, gửi thông báo này cho người hỗ trợ.', n; end if;
    d := replace(d, a, a || ' and not (p.ship_ve and coalesce(o.freight_real, 0) > 0)');
    execute d;
  end if;
end $$;
commit;
notify pgrst, 'reload schema';
select id as nha_cung_cap, case when ship_ve then 'Cước tính khi hàng về' else 'Cước tính khi chốt hoá đơn (như cũ)' end as cach_tinh_cuoc from public.ap_partners where not off order by sort;
