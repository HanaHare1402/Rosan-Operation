-- Mua hàng: nhập danh sách đơn đặt hàng từ file Excel (tải từ Google Sheet đặt hàng).
--   * Tải lại cùng file: đơn cũ được cập nhật, không sinh đơn trùng. Đơn đã sửa tay trên web thì giữ bản trên web.
--   * Có chạy thử (p_dry): database làm thật rồi huỷ, nên lỗi báo ra đúng như khi nhập thật mà chưa lưu gì.
--   * Đơn nhập từ file chưa có "bán theo" thì chưa báo cho marketing (sell_checked = false) tới khi kế toán chọn cách bán.
-- Chạy sau 20261226020000_mua_hang.sql. Chỉ đụng tới phần Mua hàng. Chạy lại nhiều lần không lỗi.

begin;

alter table public.po_orders add column if not exists src_key text;
alter table public.po_orders add column if not exists src_edited boolean not null default false;
alter table public.po_orders add column if not exists sell_checked boolean not null default true;
create unique index if not exists po_orders_src on public.po_orders (src_key);

-- Đánh dấu đơn nhập từ file đã được sửa tay (trừ việc chọn cách bán và đánh dấu đã báo team).
create or replace function public.po_orders_src_trg() returns trigger
language plpgsql security definer set search_path = public as $$
declare bo text[] := array['sell_unit', 'set_size', 'sell_note', 'sell_checked', 'told_at', 'told_by', 'sell_cost', 'unit_cost', 'total_vnd', 'src_key', 'src_edited', 'updated_at', 'updated_by_name', 'created_at', 'created_by_name'];
begin
  if coalesce(current_setting('po.import', true), '') = '1' then return new; end if;
  if tg_op = 'INSERT' then new.src_key := null; new.src_edited := false; return new; end if;
  new.src_key := old.src_key; new.src_edited := old.src_edited;
  if old.src_key is not null and (to_jsonb(new) - bo) is distinct from (to_jsonb(old) - bo) then new.src_edited := true; end if;
  return new;
end $$;
revoke all on function public.po_orders_src_trg() from public, anon, authenticated;
drop trigger if exists po_orders_src on public.po_orders;
create trigger po_orders_src before insert or update on public.po_orders for each row execute function public.po_orders_src_trg();

-- Hàng sắp về: bỏ qua đơn chưa chọn cách bán. Vá trên bản đang chạy, khác bản đã kiểm tra thì dừng.
do $$
declare d text := pg_get_functiondef('public.po_incoming()'::regprocedure);
  a text := 'where o.status = ''da_dat'' or (o.status = ''da_ve'' and o.recv_date >= (now() at time zone ''Asia/Ho_Chi_Minh'')::date - 14)';
begin
  if strpos(d, 'o.sell_checked and') > 0 then return; end if;
  if strpos(d, a) = 0 then raise exception 'Hàm po_incoming khác bản đã kiểm tra, dừng lại, chưa đổi gì.'; end if;
  execute replace(d, a, 'where o.sell_checked and (' || substr(a, 7) || ')');
end $$;

-- p_rows: [{i, src_key, code, name_vi, name_en, wh, cat, finder, tester, <các cột của po_orders>}]
-- Trả về [{i, kq, msg}] — kq: moi / sua / nhu_cu / giu (đã sửa trên web) / trung (đã nhập tay) / loi.
create or replace function public.po_import(p_rows jsonb, p_dry boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; x jsonb; res jsonb := '[]'; o public.po_orders; v public.po_orders; c text; kq text; m text; pn text; en text; ks text[] := array[
  'attr', 'order_date', 'eta', 'buyer', 'shipper', 'reason', 'channel', 'link', 'note', 'status', 'qty', 'unit', 'price_cny', 'ship_cny', 'pack_cny', 'other_cny', 'rate',
  'freight_est', 'recv_date', 'qty_recv', 'freight_real', 'freight_ref', 'freight_date', 'claim_kind', 'claim_done', 'claim_qty', 'refund_cny', 'claim_note'];
  df jsonb := '{"attr":"","buyer":"","shipper":"","reason":"","channel":"","link":"","note":"","status":"cho_dat","unit":"pcs","sell_note":"","price_cny":0,"ship_cny":0,"pack_cny":0,"other_cny":0,"freight_est":0,"freight_ref":"","claim_kind":"","claim_done":false,"claim_qty":0,"refund_cny":0,"claim_note":"","src_edited":false}';
begin
  if not public.po_can() then raise exception 'Tài khoản này không có quyền nhập đơn mua hàng.'; end if;
  if jsonb_array_length(p_rows) > 500 then raise exception 'Mỗi lượt tối đa 500 dòng.'; end if;
  perform set_config('po.import', '1', true);
  begin
    for r in select value from jsonb_array_elements(p_rows) loop
      begin
        m := null; c := btrim(coalesce(r ->> 'code', ''));
        if coalesce(r ->> 'src_key', '') = '' then raise exception 'Thiếu khoá của dòng.'; end if;
        select i.code into c from public.po_items i where upper(i.code) = upper(btrim(r ->> 'code'));
        if not found then
          c := btrim(r ->> 'code');
          -- file không có tên thì lấy tên trên POS
          pn := (select min(p.name) from public.pos_products p where lower(p.code) = lower(c) or lower(p.vcode) = lower(c));
          en := coalesce(nullif(btrim(r ->> 'name_en'), ''), nullif(btrim(pn), ''));
          insert into public.po_items (code, name_vi, name_en, wh, cat, finder, tester) values (c,
            coalesce(nullif(btrim(r ->> 'name_vi'), ''), (select nullif(btrim(n.name_vi), '') from public.product_names n where n.product_key = lower(en)), en, c), coalesce(en, nullif(btrim(r ->> 'name_vi'), ''), c),
            coalesce(r ->> 'wh', ''), coalesce(r ->> 'cat', ''), coalesce(r ->> 'finder', ''), coalesce(r ->> 'tester', ''));
        end if;
        select * into o from public.po_orders where src_key = r ->> 'src_key' for update;
        if found then
          if o.src_edited then kq := 'giu';
          else
            select jsonb_object_agg(k, r -> k) into x from unnest(ks) k where r ? k;
            if x <@ to_jsonb(o) then kq := 'nhu_cu';
            else
              v := jsonb_populate_record(o, x);
              -- đổi đơn vị mua trong file mà chưa ai chọn cách bán: cách bán đi theo
              if not o.sell_checked then v.sell_unit := v.unit; end if;
              update public.po_orders t set attr = v.attr, order_date = v.order_date, eta = v.eta, buyer = v.buyer, shipper = v.shipper, reason = v.reason, channel = v.channel, link = v.link,
                note = v.note, status = v.status, qty = v.qty, unit = v.unit, sell_unit = v.sell_unit, price_cny = v.price_cny, ship_cny = v.ship_cny, pack_cny = v.pack_cny, other_cny = v.other_cny,
                rate = v.rate, freight_est = v.freight_est, recv_date = v.recv_date, qty_recv = v.qty_recv, freight_real = v.freight_real, freight_ref = v.freight_ref, freight_date = v.freight_date,
                claim_kind = v.claim_kind, claim_done = v.claim_done, claim_qty = v.claim_qty, refund_cny = v.refund_cny, claim_note = v.claim_note where t.id = o.id;
              kq := 'sua';
            end if;
          end if;
        elsif exists (select 1 from public.po_orders t where t.src_key is null and t.code = c and t.order_date = (r ->> 'order_date')::date and t.qty = (r ->> 'qty')::numeric) then kq := 'trung';
        else
          v := jsonb_populate_record(null::public.po_orders, df || jsonb_strip_nulls(r - 'i'));
          insert into public.po_orders (code, src_key, src_edited, sell_checked, sell_unit, set_size, sell_note, attr, order_date, eta, buyer, shipper, reason, channel, link, note, status, qty, unit,
            price_cny, ship_cny, pack_cny, other_cny, rate, freight_est, recv_date, qty_recv, freight_real, freight_ref, freight_date, claim_kind, claim_done, claim_qty, refund_cny, claim_note)
          values (c, v.src_key, false, v.sell_unit is not null, coalesce(v.sell_unit, v.unit), v.set_size, v.sell_note, v.attr, v.order_date, v.eta, v.buyer, v.shipper, v.reason, v.channel, v.link, v.note, v.status, v.qty, v.unit,
            v.price_cny, v.ship_cny, v.pack_cny, v.other_cny, v.rate, v.freight_est, v.recv_date, v.qty_recv, v.freight_real, v.freight_ref, v.freight_date, v.claim_kind, v.claim_done, v.claim_qty, v.refund_cny, v.claim_note);
          kq := 'moi';
        end if;
      exception when others then kq := 'loi'; m := sqlerrm;
      end;
      res := res || jsonb_build_object('i', r -> 'i', 'kq', kq, 'msg', m);
    end loop;
    if p_dry then raise exception using errcode = 'P0DRY', message = 'dry'; end if;
  exception when sqlstate 'P0DRY' then null;   -- chạy thử: huỷ mọi thay đổi, giữ kết quả
  end;
  perform set_config('po.import', '', true);
  return res;
end $$;
revoke all on function public.po_import(jsonb, boolean) from public, anon;
grant execute on function public.po_import(jsonb, boolean) to authenticated;

commit;
notify pgrst, 'reload schema';
select 'Đã bật nhập đơn mua hàng từ Excel.' as ket_qua;
