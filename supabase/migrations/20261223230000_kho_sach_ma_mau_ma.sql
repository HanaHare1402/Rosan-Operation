-- Kho bật "Lấy mã hàng theo mã mẫu mã" (Kho sách): MỌI số của kho đó đều tính theo mã mẫu mã. Các kho khác giữ nguyên 100%.
--
-- Vì sao trước đây Kho sách vẫn lẫn mã sản phẩm:
--   * Đơn đã đổi sang mã mẫu mã, nhưng bước "gộp mã cũ về mã hiện tại" (product_aliases) coi mã mẫu mã là mã cũ
--     và đổi ngược về mã sản phẩm.
--   * Số kiểm kho, phiếu nhập / chuyển / điều chỉnh của Kho sách đang lưu theo mã sản phẩm.
--
-- Cách sửa (chỉ áp dụng khi kho bật mã mẫu mã; kho khác đi đúng đường cũ, không đổi số, không chậm hơn):
--   * stock_vkey(mã): mã mẫu mã giữ nguyên; mã sản phẩm (hoặc mã cũ) có đúng 1 mã mẫu mã trên POS → đổi sang mã mẫu mã đó;
--     sản phẩm có nhiều mẫu mã thì giữ mã sản phẩm (không đoán). Mã đã gộp tay vẫn theo lựa chọn gộp tay.
--   * Đơn, kiểm kho, phiếu kho của Kho sách đều quy qua stock_vkey khi TÍNH (không sửa, không xoá dữ liệu đã lưu).
--   * Giá vốn của mã mẫu mã: không có giá theo mã mẫu mã thì lấy giá của mã sản phẩm tương ứng.
-- Mỗi hàm chỉ được sửa khi bản đang chạy GIỐNG HỆT bản đã kiểm tra; khác là huỷ cả file, không đổi gì.
-- Sau khi chạy: chạy lại supabase/checks/kich_hoat_ton_kho_nhanh.sql để bật lại cách tính nhanh.
-- Chạy sau 20261223220000_bot_tong_hop_lai.sql. Chạy lại nhiều lần không lỗi.

begin;
set local statement_timeout = '2min';

create index if not exists pos_products_lcode on public.pos_products (lower(code));
create index if not exists pos_products_lvcode on public.pos_products (lower(vcode)) where vcode is not null;

-- Mã dùng cho kho bật mã mẫu mã.
create or replace function public.stock_vkey(p_code text) returns text
language sql stable as $$
  with c1 as (   -- mã đã gộp tay: theo lựa chọn gộp tay
    select coalesce((select a.code from public.product_aliases a where a.alias_key = lower(btrim(p_code)) and a.manual), btrim(p_code)) as c
  ),
  pc as (        -- mã cũ → mã sản phẩm hiện tại
    select coalesce((select a.code from public.product_aliases a, c1 where a.alias_key = lower(c1.c)), (select c from c1)) as c
  )
  select case
    when exists (select 1 from public.pos_products p, c1 where p.vcode is not null and lower(p.vcode) = lower(c1.c)) then (select c from c1)
    else coalesce((select min(p.vcode) from public.pos_products p, pc
                   where lower(p.code) = lower(pc.c) and p.vcode is not null having count(distinct lower(p.vcode)) = 1),
                  (select c from pc))
  end
$$;
revoke all on function public.stock_vkey(text) from public, anon, authenticated;

-- Phiếu kho / số kiểm kho khi TÍNH: kho bật mã mẫu mã thì quy mã qua stock_vkey; kho khác giữ nguyên. Không sửa dữ liệu đã lưu.
create or replace view public.stock_moves_v as
  select m.id, m.day, m.wh_id, m.kind,
         case when w.code_variant then lower(public.stock_vkey(m.code)) else m.product_key end as product_key,
         case when w.code_variant then public.stock_vkey(m.code) else m.code end as code,
         m.name, m.qty, m.transfer_id, m.note, m.created_by, m.created_by_name, m.created_at
  from public.stock_moves m
  left join public.warehouses w on w.id = m.wh_id;
revoke all on public.stock_moves_v from public, anon, authenticated;

create or replace view public.stock_counts_v as
  select c.id, c.wh_id, c.as_of,
         case when w.code_variant then lower(public.stock_vkey(c.code)) else c.product_key end as product_key,
         case when w.code_variant then public.stock_vkey(c.code) else c.code end as code,
         c.name, c.qty, c.created_by, c.created_by_name, c.created_at
  from public.stock_counts c
  left join public.warehouses w on w.id = c.wh_id;
revoke all on public.stock_counts_v from public, anon, authenticated;

-- Giá vốn: kho thường như cũ; mã mẫu mã chưa có giá riêng thì lấy giá của mã sản phẩm tương ứng.
create or replace function public.stock_cost_v(p_code text, p_name text, p_cv boolean) returns numeric
language sql stable as $$
  select case when not coalesce(p_cv, false) then public.cost_at(p_code, p_name, current_date)
    else coalesce(public.cost_at(p_code, p_name, current_date),
                  public.cost_at((select min(p.code) from public.pos_products p
                                  where p.vcode is not null and lower(p.vcode) = lower(btrim(p_code)) having count(distinct lower(p.code)) = 1),
                                 p_name, current_date)) end
$$;
revoke all on function public.stock_cost_v(text, text, boolean) from public, anon, authenticated;

-- Các hàm kho: chỉ đổi đúng các chỗ trên. Đơn: vẫn tách mã bằng stock_parts như cũ, rồi kho bật mã mẫu mã mới quy qua
-- stock_vkey (kho khác bỏ qua bước này); phiếu / kiểm kho → bản _v; giá vốn → stock_cost_v.
do $$
declare h text; d text;
begin
  -- stock_report_old
  select md5(prosrc), pg_get_functiondef(oid) into h, d from pg_proc where oid = to_regprocedure('public.stock_report_old()');
  if h is null then raise exception 'Chưa có hàm public.stock_report_old() trên database - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.'; end if;
  if h <> '36aba62f381347fad9659a2d4e727050' then
    if h <> 'e2e80cdc41b4d5f37809010c8e44e358' then
      raise exception 'Hàm public.stock_report_old() trên database khác bản đã kiểm tra - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
    d := replace(d, $r$public.stock_counts c join w on w.id = c.wh_id and c.as_of = w.as_of$r$, $r$public.stock_counts_v c join w on w.id = c.wh_id and c.as_of = w.as_of$r$);
    d := replace(d, $r$public.stock_moves m join w on w.id = m.wh_id$r$, $r$public.stock_moves_v m join w on w.id = m.wh_id$r$);
    d := replace(d, $r$public.cost_at(coalesce(c.code, m.code, s.code, pe.code), coalesce(c.name, m.name, s.name, pe.name), current_date)$r$, $r$case when w.cv then public.stock_cost_v(coalesce(c.code, m.code, s.code, pe.code), coalesce(c.name, m.name, s.name, pe.name), true) else public.cost_at(coalesce(c.code, m.code, s.code, pe.code), coalesce(c.name, m.name, s.name, pe.name), current_date) end$r$);
    d := replace(d, $r$  s as (
    select wid as wh_id, pk as product_key$r$, $r$  s0 as (
    select wid as wh_id, pk as product_key$r$);
    d := replace(d, $r$  -- Chờ gửi:$r$, $r$  -- Kho bật mã mẫu mã: quy mã về mã mẫu mã trên bảng đã cộng (kho khác: mỗi nhóm đúng 1 dòng, giữ nguyên).
  s as (
    select x.wh_id, x.product_key, max(x.code) as code, max(x.name) as name, sum(x.ban) as ban, sum(x.hoan) as hoan,
           sum(x.sold_30d) as sold_30d, max(x.last_sale) as last_sale
    from (select s0.wh_id, case when w.cv then lower(public.stock_vkey(s0.code)) else s0.product_key end as product_key,
                 case when w.cv then public.stock_vkey(s0.code) else s0.code end as code, s0.name, s0.ban, s0.hoan, s0.sold_30d, s0.last_sale
          from s0 join w on w.id = s0.wh_id) x
    group by 1, 2
  ),
  -- Chờ gửi:$r$);
    d := replace(d, $r$  pe as (
    select pi.wid as wh_id$r$, $r$  pe0 as (
    select pi.wid as wh_id$r$);
    d := replace(d, $r$  k as (select wh_id, product_key from c$r$, $r$  pe as (
    select x.wh_id, x.product_key, max(x.code) as code, max(x.name) as name, sum(x.q) as q
    from (select pe0.wh_id, case when w.cv then lower(public.stock_vkey(pe0.code)) else pe0.product_key end as product_key,
                 case when w.cv then public.stock_vkey(pe0.code) else pe0.code end as code, pe0.name, pe0.q
          from pe0 join w on w.id = pe0.wh_id) x
    group by 1, 2
  ),
  k as (select wh_id, product_key from c$r$);
    execute d;
    if (select md5(prosrc) from pg_proc where oid = to_regprocedure('public.stock_report_old()')) <> '36aba62f381347fad9659a2d4e727050' then
      raise exception 'Sửa hàm public.stock_report_old() ra kết quả khác dự kiến - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
  end if;
  -- stock_report_new
  select md5(prosrc), pg_get_functiondef(oid) into h, d from pg_proc where oid = to_regprocedure('public.stock_report_new()');
  if h is null then raise exception 'Chưa có hàm public.stock_report_new() trên database - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.'; end if;
  if h <> '5cbec6c668c7fd7e2b9a7c2fccb159d9' then
    if h <> '18247c56b85a623babd91f8a92b99379' then
      raise exception 'Hàm public.stock_report_new() trên database khác bản đã kiểm tra - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
    d := replace(d, $r$public.stock_counts c join w on w.id = c.wh_id and c.as_of = w.as_of$r$, $r$public.stock_counts_v c join w on w.id = c.wh_id and c.as_of = w.as_of$r$);
    d := replace(d, $r$public.stock_moves m join w on w.id = m.wh_id$r$, $r$public.stock_moves_v m join w on w.id = m.wh_id$r$);
    d := replace(d, $r$public.cost_at(coalesce(c.code, m.code, s.code, pe.code), coalesce(c.name, m.name, s.name, pe.name), current_date)$r$, $r$case when w.cv then public.stock_cost_v(coalesce(c.code, m.code, s.code, pe.code), coalesce(c.name, m.name, s.name, pe.name), true) else public.cost_at(coalesce(c.code, m.code, s.code, pe.code), coalesce(c.name, m.name, s.name, pe.name), current_date) end$r$);
    d := replace(d, $r$  s as (
    select wid as wh_id, pk as product_key$r$, $r$  s0 as (
    select wid as wh_id, pk as product_key$r$);
    d := replace(d, $r$  -- Chờ gửi:$r$, $r$  -- Kho bật mã mẫu mã: quy mã về mã mẫu mã trên bảng đã cộng (kho khác: mỗi nhóm đúng 1 dòng, giữ nguyên).
  s as (
    select x.wh_id, x.product_key, max(x.code) as code, max(x.name) as name, sum(x.ban) as ban, sum(x.hoan) as hoan,
           sum(x.sold_30d) as sold_30d, max(x.last_sale) as last_sale
    from (select s0.wh_id, case when w.cv then lower(public.stock_vkey(s0.code)) else s0.product_key end as product_key,
                 case when w.cv then public.stock_vkey(s0.code) else s0.code end as code, s0.name, s0.ban, s0.hoan, s0.sold_30d, s0.last_sale
          from s0 join w on w.id = s0.wh_id) x
    group by 1, 2
  ),
  -- Chờ gửi:$r$);
    d := replace(d, $r$  pe as (
    select pi.wid as wh_id$r$, $r$  pe0 as (
    select pi.wid as wh_id$r$);
    d := replace(d, $r$  k as (select wh_id, product_key from c$r$, $r$  pe as (
    select x.wh_id, x.product_key, max(x.code) as code, max(x.name) as name, sum(x.q) as q
    from (select pe0.wh_id, case when w.cv then lower(public.stock_vkey(pe0.code)) else pe0.product_key end as product_key,
                 case when w.cv then public.stock_vkey(pe0.code) else pe0.code end as code, pe0.name, pe0.q
          from pe0 join w on w.id = pe0.wh_id) x
    group by 1, 2
  ),
  k as (select wh_id, product_key from c$r$);
    execute d;
    if (select md5(prosrc) from pg_proc where oid = to_regprocedure('public.stock_report_new()')) <> '5cbec6c668c7fd7e2b9a7c2fccb159d9' then
      raise exception 'Sửa hàm public.stock_report_new() ra kết quả khác dự kiến - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
  end if;
  -- stock_flow_old
  -- So bản không tính quyền kế toán viên (file 20261225010000 có thể đã thêm trước).
  select md5(replace(prosrc, ', ''ke_toan_vien''', '')), pg_get_functiondef(oid) into h, d from pg_proc where oid = to_regprocedure('public.stock_flow_old(text,date,date)');
  if h is null then raise exception 'Chưa có hàm public.stock_flow_old(text,date,date) trên database - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.'; end if;
  if h <> '10b9431f0f31ee807ee10e93623d2846' then
    if h <> '1af4214693ad6c519485a3620cb13d6a' then
      raise exception 'Hàm public.stock_flow_old(text,date,date) trên database khác bản đã kiểm tra - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
    d := replace(d, $r$public.stock_moves m join w on w.id = m.wh_id$r$, $r$public.stock_moves_v m join w on w.id = m.wh_id$r$);
    d := replace(d, $r$public.stock_parts(i->>'code') p$r$, $r$public.stock_parts(i->>'code') p0 cross join lateral (select case when w.cv then public.stock_vkey(p0.code) else p0.code end as code, p0.qty) p$r$);
    execute d;
    if (select md5(replace(prosrc, ', ''ke_toan_vien''', '')) from pg_proc where oid = to_regprocedure('public.stock_flow_old(text,date,date)')) <> '10b9431f0f31ee807ee10e93623d2846' then
      raise exception 'Sửa hàm public.stock_flow_old(text,date,date) ra kết quả khác dự kiến - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
  end if;
  -- stock_flow_new
  -- So bản không tính quyền kế toán viên (file 20261225010000 có thể đã thêm trước).
  select md5(replace(prosrc, ', ''ke_toan_vien''', '')), pg_get_functiondef(oid) into h, d from pg_proc where oid = to_regprocedure('public.stock_flow_new(text,date,date)');
  if h is null then raise exception 'Chưa có hàm public.stock_flow_new(text,date,date) trên database - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.'; end if;
  if h <> '4a4dc2ec3deb9a64d4ac6c726cfec75f' then
    if h <> '74f9200f82ebdc5d34afd0c2a1aa3f44' then
      raise exception 'Hàm public.stock_flow_new(text,date,date) trên database khác bản đã kiểm tra - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
    d := replace(d, $r$public.stock_moves m join w on w.id = m.wh_id$r$, $r$public.stock_moves_v m join w on w.id = m.wh_id$r$);
    d := replace(d, $r$cross join lateral public.stock_parts(f.code) p$r$, $r$cross join lateral public.stock_parts(f.code) p0 cross join lateral (select case when (select w.cv from w) then public.stock_vkey(p0.code) else p0.code end as code, p0.qty) p$r$);
    execute d;
    if (select md5(replace(prosrc, ', ''ke_toan_vien''', '')) from pg_proc where oid = to_regprocedure('public.stock_flow_new(text,date,date)')) <> '4a4dc2ec3deb9a64d4ac6c726cfec75f' then
      raise exception 'Sửa hàm public.stock_flow_new(text,date,date) ra kết quả khác dự kiến - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
  end if;
  -- stock_ledger
  select md5(prosrc), pg_get_functiondef(oid) into h, d from pg_proc where oid = to_regprocedure('public.stock_ledger(text,date,date)');
  if h is null then raise exception 'Chưa có hàm public.stock_ledger(text,date,date) trên database - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.'; end if;
  if h <> '3ba5369a7b5f49e9b9b626e5eb71fd5c' then
    if h <> '731a7d9210cbde70b2ee06abd86a0a57' then
      raise exception 'Hàm public.stock_ledger(text,date,date) trên database khác bản đã kiểm tra - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
    d := replace(d, $r$public.stock_moves m join w on w.id = m.wh_id$r$, $r$public.stock_moves_v m join w on w.id = m.wh_id$r$);
    d := replace(d, $r$public.stock_parts(i->>'code') p$r$, $r$public.stock_parts(i->>'code') p0 cross join lateral (select case when w.cv then public.stock_vkey(p0.code) else p0.code end as code, p0.qty) p$r$);
    execute d;
    if (select md5(prosrc) from pg_proc where oid = to_regprocedure('public.stock_ledger(text,date,date)')) <> '3ba5369a7b5f49e9b9b626e5eb71fd5c' then
      raise exception 'Sửa hàm public.stock_ledger(text,date,date) ra kết quả khác dự kiến - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
  end if;
  -- stock_ledger_orders
  select md5(prosrc), pg_get_functiondef(oid) into h, d from pg_proc where oid = to_regprocedure('public.stock_ledger_orders(text,text,date,text)');
  if h is null then raise exception 'Chưa có hàm public.stock_ledger_orders(text,text,date,text) trên database - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.'; end if;
  if h <> '6474a344ae4e387f6671c4f710cee946' then
    if h <> '0055529419fecaa8a75a8e153d7b785e' then
      raise exception 'Hàm public.stock_ledger_orders(text,text,date,text) trên database khác bản đã kiểm tra - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
    d := replace(d, $r$public.stock_parts(i->>'code') p$r$, $r$public.stock_parts(i->>'code') p0 cross join lateral (select case when w.cv then public.stock_vkey(p0.code) else p0.code end as code, p0.qty) p$r$);
    execute d;
    if (select md5(prosrc) from pg_proc where oid = to_regprocedure('public.stock_ledger_orders(text,text,date,text)')) <> '6474a344ae4e387f6671c4f710cee946' then
      raise exception 'Sửa hàm public.stock_ledger_orders(text,text,date,text) ra kết quả khác dự kiến - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
  end if;
  -- stock_since
  select md5(prosrc), pg_get_functiondef(oid) into h, d from pg_proc where oid = to_regprocedure('public.stock_since(text,date)');
  if h is null then raise exception 'Chưa có hàm public.stock_since(text,date) trên database - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.'; end if;
  if h <> 'd32c14336a1938cadb6ec393c4d10248' then
    if h <> '8c27a80b05afd5f5f93e9532e38ada74' then
      raise exception 'Hàm public.stock_since(text,date) trên database khác bản đã kiểm tra - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
    d := replace(d, $r$public.stock_moves m join w on w.id = m.wh_id$r$, $r$public.stock_moves_v m join w on w.id = m.wh_id$r$);
    d := replace(d, $r$public.stock_parts(i->>'code') p$r$, $r$public.stock_parts(i->>'code') p0 cross join lateral (select case when w.cv then public.stock_vkey(p0.code) else p0.code end as code, p0.qty) p$r$);
    execute d;
    if (select md5(prosrc) from pg_proc where oid = to_regprocedure('public.stock_since(text,date)')) <> 'd32c14336a1938cadb6ec393c4d10248' then
      raise exception 'Sửa hàm public.stock_since(text,date) ra kết quả khác dự kiến - đã huỷ, không thay đổi gì. Gửi thông báo này cho người hỗ trợ.';
    end if;
  end if;
end $$;

-- Cách tính nhanh phải kiểm tra lại (chạy supabase/checks/kich_hoat_ton_kho_nhanh.sql); trong lúc đó dùng cách cũ.
update public.stock_fast set ok = false, checked_at = null, note = 'Chưa kiểm tra (đổi Kho sách sang mã mẫu mã)' where id = 1;

commit;
