-- Đối soát J&T: phí GIP thực tế khi tiền về là 1% COD (mức 1,25% chỉ dùng cho KPI nhân sự).
-- Đổi mức mặc định, và đổi các đợt đang để 1,25% sang 1%. KPI và Kết quả kinh doanh không đổi.
-- Cần chạy sau 20261229060000_doi_soat_jt_theo_dot.sql. Chạy lại nhiều lần không lỗi.
begin;
do $$ declare fn text := 'public.jt_file_done(text,text,bigint,date,date,numeric,numeric,jsonb,text)'; src text; a text := 'limit 1), 1.25)'; begin
  if to_regclass('public.jt_dots') is null or to_regprocedure(fn) is null then raise exception 'Chạy file 20261229060000_doi_soat_jt_theo_dot.sql trước.'; end if;
  src := pg_get_functiondef(fn::regprocedure);
  if position('limit 1), 1)' in src) = 0 then
    if position(a in src) = 0 then raise exception 'Hàm jt_file_done khác bản đã biết, dừng lại, không sửa gì.'; end if;
    execute replace(src, a, 'limit 1), 1)');
  end if;
end $$;
alter table public.jt_dots alter column mid_pct set default 1;
update public.jt_dots set mid_pct = 1 where mid_pct = 1.25;
commit;
select 'Phí GIP ở đối soát J&T: 1% COD' as ket_qua, (select count(*) from public.jt_dots) as so_dot, (select count(*) from public.jt_dots where mid_pct <> 1) as so_dot_khac_1pt;
