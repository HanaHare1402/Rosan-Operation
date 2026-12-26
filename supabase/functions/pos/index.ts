// Kết nối Pancake POS. API key chỉ được đọc ở đây (từ Vault, qua service role), không bao giờ trả về trình duyệt.
//   action "test"   (admin)            : thử key của một shop, trả về danh sách kho và tổng số đơn
//   action "sample" (admin)            : trả 1 đơn mới nhất dạng thô để xem POS có những trường gì
//   action "sync"   (admin, quản lý, cron): kéo đơn mới/vừa cập nhật về bảng orders
//   action "refresh"(mọi tài khoản có vai trò): gọi khi mở trang, kéo nhanh phần mới nhất của các shop đã đồng bộ xong
import { adminClient, cors, getCaller, json, withCors } from "../_shared/common.ts";

const POS = "https://pos.pages.fm/api/v1";
const PAGE_SIZE = 100;
const PARALLEL = 8; // số trang gọi POS cùng lúc (POS cho 1000 lượt/phút; 8 trang × ~1–2 giây ≈ 250–500 lượt/phút)
const WRITE_CHUNK = 100; // số đơn mỗi lần ghi vào Supabase (nhỏ để mỗi lệnh xong nhanh)
const TIME_BUDGET_MS = 110_000; // dừng sớm, lần chạy sau làm tiếp từ trang đang dở
const OVERLAP_MS = 10 * 60_000; // lùi 10 phút mỗi lần để không sót đơn cập nhật sát mốc
const REFRESH_BUDGET_MS = 25_000; // người dùng đang chờ trên trang
const REFRESH_MIN_GAP_MS = 30_000; // vừa kéo trong 30 giây thì dùng luôn, không gọi POS nữa

type Shop = {
  id: string; name: string; pos_shop_id: string; active: boolean; api_key_secret_id: string | null;
  last_synced_at: string | null; sync_window_start: string | null; sync_window_end: string | null; sync_page: number | null;
  sync_total: number | null;
};

async function posGet(path: string, key: string, params: Record<string, string | number> = {}) {
  const u = new URL(POS + path);
  u.searchParams.set("api_key", key);
  for (const [k, v] of Object.entries(params)) u.searchParams.set(k, String(v));
  for (let attempt = 0; attempt < 3; attempt++) {
    const r = await fetch(u, { headers: { Accept: "application/json" } });
    if (r.status === 429) { await new Promise((s) => setTimeout(s, 2000 * (attempt + 1))); continue; }
    const text = await r.text();
    let body: any;
    try { body = JSON.parse(text); } catch { throw new Error(`POS trả về không phải JSON (HTTP ${r.status}): ${text.slice(0, 200)}`); }
    if (!r.ok || body?.success === false) throw new Error(`POS lỗi HTTP ${r.status}: ${body?.message || body?.error || text.slice(0, 200)}`);
    return body;
  }
  throw new Error("POS báo quá nhiều yêu cầu (429), thử lại sau");
}

// Kéo phiếu nhập kho của mọi shop từ POS thành phiếu nhập trên web (stock_import_purchases).
// Chỉ lấy phiếu đã nhập kho (status 1) và chưa xoá; phiếu ở trạng thái khác thì gỡ khỏi web nếu trước đó đã ghi.
// Mã hàng lấy giống mã trên đơn (mã sản phẩm, rồi mã biến thể) để khớp với phần trừ đơn bán.
// since: chỉ ghi lại phiếu có thay đổi trên POS từ mốc này (lịch tự động); bỏ trống = ghi lại tất cả (nút bấm tay).
async function syncPurchases(sb: any, deadline: number, since = 0) {
  const { data: shops, error } = await sb.from("pos_shops").select("*").eq("active", true).not("api_key_secret_id", "is", null);
  if (error) throw error;
  const out = { purchases: 0, lines: 0, read: 0, removed: 0, by_status: {} as Record<string, number>, no_wh: [] as string[], errors: [] as string[], partial: false, prune_error: "" };
  const seen = new Set<string>(), readShops: string[] = [];
  for (const shop of (shops || []) as Shop[]) {
    if (!shop.pos_shop_id) continue;
    try {
      const { data: key } = await sb.rpc("internal_get_pos_key", { p_shop: shop.id });
      if (!key) continue;
      let full = true;
      for (let page = 1, pages = 1; page <= pages && page <= 200; page++) {
        if (Date.now() > deadline) { out.partial = true; full = false; break; }
        const body = await posGet(`/shops/${encodeURIComponent(shop.pos_shop_id)}/purchases`, key, { page_number: page, page_size: PAGE_SIZE, include_removed: 1 });
        const list: any[] = Array.isArray(body.data) ? body.data : [];
        pages = Number(body.total_pages) || pages;
        const rows = [];
        for (const pu of list) {
          const id = pu?.id != null ? String(pu.id) : "";
          if (!id || seen.has(id)) continue;
          seen.add(id); out.read++;
          const upd = ts(pu.updated_at);
          if (since && upd && +new Date(upd) < since) continue;
          const st = String(pu.status ?? "?");
          out.by_status[st] = (out.by_status[st] || 0) + 1;
          rows.push({
            id, display_id: pu.display_id != null ? String(pu.display_id) : "",
            ok: pu.status === 1 && !pu.is_removed,
            wh_name: pu.warehouse?.name ?? "",
            at: ts(pu.received_at) ?? ts(pu.inserted_at),
            by_name: pu.user?.name ?? null,
            items: (Array.isArray(pu.items) ? pu.items : []).map((it: any) => ({
              code: it?.variation?.product?.display_id || it?.variation?.display_id || it?.product_name || "",
              vcode: it?.variation?.display_id != null ? String(it.variation.display_id) : "",   // mã mẫu mã: kho bật "lấy theo mã mẫu mã" dùng mã này
              name: it?.product_name || it?.variation?.product?.name || "",
              qty: Number(it?.quantity) || 0,
            })),
          });
        }
        if (rows.length) {
          const { data, error: e } = await sb.rpc("stock_import_purchases", { p_shop: shop.id, p_rows: rows });
          if (e) throw new Error(e.message);
          out.purchases += data?.purchases || 0; out.lines += data?.lines || 0;
          for (const n of data?.no_wh || []) if (!out.no_wh.includes(n)) out.no_wh.push(n);
        }
        if (!list.length) break;
        if (page === 200 && pages > 200) { out.partial = true; full = false; }   // quá nhiều trang: chưa đọc hết
      }
      if (full) readShops.push(shop.id);
    } catch (e) { out.errors.push(`${shop.name}: ${String((e as Error).message || e).slice(0, 200)}`); }
  }
  // Lấy lại toàn bộ (bấm tay) và đọc hết mọi shop không lỗi: phiếu nhập POS đã ghi trên web mà POS không còn trả về
  // (đã xoá hẳn trên POS) thì gỡ khỏi web. Chỉ làm khi đọc được ít nhất một phiếu, để lỗi mạng không xoá nhầm cả sổ.
  if (!since && !out.partial && !out.errors.length && seen.size > 0 && readShops.length) {
    // Dòng nhập lấy trước đây chưa ghi shop: chỉ gỡ khi đã đọc hết mọi shop POS (shop tắt / chưa có khoá thì không biết phiếu của nó).
    const { data: allShops } = await sb.from("pos_shops").select("id").not("pos_shop_id", "is", null);
    const all = (allShops || []).every((x: any) => readShops.includes(x.id));
    const { data, error: pe } = await sb.rpc("stock_purchases_prune", { p_ids: [...seen], p_shops: readShops, p_all: all });
    if (pe) out.prune_error = String(pe.message || pe).slice(0, 200); else out.removed = Number(data) || 0;
  }
  await sb.from("app_settings").upsert({ key: "pos_purchases", value: { at: new Date().toISOString(), ...out }, updated_at: new Date().toISOString() });
  return out;
}

// Lấy ảnh sản phẩm từ POS (/products/variations) lưu đường dẫn vào product_images.
// Khoá = mã sản phẩm, mã mẫu mã, tên sản phẩm (viết thường) để web tra theo mã hoặc theo tên đều ra.
async function syncImages(sb: any, deadline: number) {
  const { data: shops, error } = await sb.from("pos_shops").select("*").eq("active", true).not("api_key_secret_id", "is", null);
  if (error) throw error;
  const out = { images: 0, read: 0, errors: [] as string[], partial: false, aliases: null as number | null, merged: 0, counts_left: 0 };
  const map = new Map<string, string>();
  const cat: Record<string, unknown>[] = [];   // danh mục mẫu mã: để gộp mã cũ về mã hiện tại
  const norm = (v: unknown) => String(v ?? "").trim().toLowerCase();
  const pick = (v: any): string => {
    const a = Array.isArray(v) ? v : v ? [v] : [];
    for (const x of a) { const u = typeof x === "string" ? x : x?.url || x?.src || ""; if (/^https:\/\//i.test(u) && u.length < 1000) return u; }
    return "";
  };
  for (const shop of (shops || []) as Shop[]) {
    if (!shop.pos_shop_id) continue;
    try {
      const { data: key } = await sb.rpc("internal_get_pos_key", { p_shop: shop.id });
      if (!key) continue;
      for (let page = 1, pages = 1; page <= pages && page <= 300; page++) {
        if (Date.now() > deadline) { out.partial = true; break; }
        const body = await posGet(`/shops/${encodeURIComponent(shop.pos_shop_id)}/products/variations`, key, { page_number: page, page_size: PAGE_SIZE });
        const list: any[] = Array.isArray(body.data) ? body.data : [];
        pages = Number(body.total_pages) || pages;
        for (const v of list) {
          out.read++;
          if (v?.id && v?.product?.display_id) cat.push({ variation_id: String(v.id), product_id: v.product_id != null ? String(v.product_id) : "",
            code: String(v.product.display_id), vcode: v.display_id != null ? String(v.display_id) : "", name: v.product?.name ?? null });
          const url = pick(v?.images) || pick(v?.product?.images) || pick(v?.product?.image);
          if (!url) continue;
          for (const k of [v?.product?.display_id, v?.display_id, v?.product?.name]) { const n = norm(k); if (n && !map.has(n)) map.set(n, url); }
        }
        if (!list.length) break;
      }
    } catch (e) { out.errors.push(`${shop.name}: ${String((e as Error).message || e).slice(0, 200)}`); }
  }
  const rows = [...map].map(([product_key, image_url]) => ({ product_key, image_url, updated_at: new Date().toISOString() }));
  for (let i = 0; i < rows.length; i += 500) {
    const { error: e } = await sb.from("product_images").upsert(rows.slice(i, i + 500));
    if (e) { out.errors.push(e.message.slice(0, 200)); break; }
    out.images += Math.min(500, rows.length - i);
  }
  // Gộp mã cũ: chỉ làm khi đã đọc trọn danh mục. Database chưa có hàm (chưa chạy SQL) thì bỏ qua, không coi là lỗi.
  if (cat.length && !out.partial) {
    // Gửi cả danh mục trong một lần gọi: hàm cần thấy đủ mọi mã hiện tại mới quyết định mã nào là mã cũ.
    const { data, error: e } = await sb.rpc("stock_set_catalog", { p_rows: cat });
    if (e) { if (!/stock_set_catalog|schema cache/i.test(e.message)) out.errors.push(e.message.slice(0, 200)); }
    else { out.aliases = data?.aliases ?? 0; out.merged = (data?.moves || 0) + (data?.counts || 0); out.counts_left = data?.counts_left || 0; }
  }
  await sb.from("app_settings").upsert({ key: "pos_images", value: { at: new Date().toISOString(), ...out }, updated_at: new Date().toISOString() });
  return out;
}

// Tìm trường "Ví quảng cáo" của đơn Shopee trên POS: chỉ đọc, không ghi gì, chỉ trả TÊN trường và SỐ TIỀN (không có khách hàng, địa chỉ).
// POS ghi total_price_after_sub_discount = COD ở đơn Shopee, nên phần chênh tính từ giá gốc:
//   chênh = total_price − giảm giá đơn − giảm giá từng dòng hàng − COD − phí sàn. Trường nào bằng phần chênh ở gần hết đơn là ví quảng cáo.
async function probeWallet(sb: any, deadline: number) {
  const { data: shops, error } = await sb.from("pos_shops").select("*").eq("active", true).not("api_key_secret_id", "is", null);
  if (error) throw error;
  const num = (v: any) => (typeof v === "number" ? v : typeof v === "string" && /^-?\d+(\.\d+)?$/.test(v.trim()) ? +v : null);
  const eq = (x: number, y: number) => Math.abs(x - y) < 1.01;
  const fee = (o: any) => { const f = o?.fee_marketplace; return num(f) ?? (f && typeof f === "object" ? Object.values(f).reduce((t: number, v: any) => t + (typeof v === "number" ? v : 0), 0) : 0); };
  const isShopee = (o: any) => /shopee/i.test([o?.order_sources_name, o?.ads_source, o?.p_utm_source].join(" "));
  // Bỏ thông tin khách và mã số; so nguyên từ (trước đây "lat" bỏ nhầm cả "platform").
  const SKIP = /(^|_)(customer|customers|address|phone|tel|histories|history|items|note|notes|tags|creator|editor|email|name|id|ids|at|code|lat|lng|latitude|longitude|link|url|birthday)($|_)/i;
  const flat = (o: any, pre = "", dep = 0, out: Record<string, number> = {}) => {
    for (const [k, v] of Object.entries(o || {})) {
      if (SKIP.test(k)) continue;
      const n = num(v); if (n !== null) { if (n && Math.abs(n) < 1e6) out[pre + k] = n; }
      else if (v && typeof v === "object" && dep < 3) flat(v, pre + k + ".", dep + 1, out);
    }
    return out;
  };
  const look = (o: any) => {
    const items: any[] = Array.isArray(o?.items) ? o.items : [];
    const tot = num(o.total_price) ?? 0, dis = num(o.total_discount) ?? 0, cod = num(o.cod) ?? 0, f = fee(o);
    const idis = items.reduce((t, x) => t + (num(x?.total_discount) ?? 0), 0);
    return { st: o.status, tot, dis, idis, cod, fee: f, gap: Math.round((tot - dis - idis - cod - f) * 100) / 100, num: flat(o),
      items: items.slice(0, 4).map((x) => ({ qty: num(x?.quantity), price: num(x?.variation_info?.retail_price) ?? num(x?.retail_price), each: num(x?.discount_each_product), pct: !!x?.is_discount_percent, dis: num(x?.total_discount), bonus: !!x?.is_bonus_product })) };
  };
  const out: any[] = [], days = ["2026-11-03", "2026-11-12", "2026-11-22", "2026-12-02", "2026-12-10", "2026-12-18"];
  await Promise.all(((shops || []) as Shop[]).filter((s) => s.pos_shop_id).map(async (shop) => {
    const r: any = { shop: shop.name, shopee: 0, gap: 0, no_gap: 0, minus: 0, gap_sum: 0, status: {}, fields: {}, seen: {}, samples: [], known: [], errors: [] };
    const fit = new Map<string, number>(), seen = new Map<string, number>(), per = new Map<string, number>();
    const base = `/shops/${encodeURIComponent(shop.pos_shop_id)}/orders`;
    const clean = (e: any) => String(e?.message || e).replace(/api_key=[^&\s)]*/g, "api_key=•••").slice(0, 200);
    let key = "";
    try {
      const k = await sb.rpc("internal_get_pos_key", { p_shop: shop.id }); key = k.data || "";
      if (!key) return;
      for (const d of days) {
        if (Date.now() > deadline) { r.errors.push("hết thời gian"); break; }
        const t = Math.floor(Date.parse(d + "T00:00:00+08:00") / 1000);
        const b = await posGet(base, key, { page_number: 1, page_size: PAGE_SIZE, updateStatus: "inserted_at", startDateTime: t, endDateTime: t + 86399 });
        for (const o of (Array.isArray(b.data) ? b.data : [])) {
          if (!isShopee(o)) continue;
          const x = look(o), st = String(o.status); r.shopee++;
          for (const k of Object.keys(x.num)) seen.set(k, (seen.get(k) || 0) + 1);
          const s = (r.status[st] = r.status[st] || { n: 0, gap: 0, gap_sum: 0 }); s.n++;
          if (eq(x.gap, 0)) { r.no_gap++; continue; }
          if (x.gap < 0) r.minus++; else { r.gap++; r.gap_sum += x.gap; s.gap++; s.gap_sum += x.gap; }
          for (const [k, v] of Object.entries(x.num)) if (eq(v, x.gap)) fit.set(k, (fit.get(k) || 0) + 1);
          if ((per.get(st) || 0) < 2 && r.samples.length < 8) { per.set(st, (per.get(st) || 0) + 1); r.samples.push(x); }
        }
      }
      const top = (m: Map<string, number>, n: number) => Object.fromEntries([...m.entries()].sort((a, b) => b[1] - a[1]).slice(0, n));
      r.fields = top(fit, 12); r.seen = top(seen, 60);
    } catch (e) { r.errors.push(clean(e)); }
    // Đơn mẫu đã biết ví quảng cáo = 275 (COD 233, phí sàn 77): xem chi tiết để biết chắc tên trường.
    if (r.shopee && key) try {
      const { data: kn } = await sb.from("orders").select("pos_order_id").eq("shop_id", shop.id).eq("cod", 233).eq("platform_fee", 77).gte("local_day", "2026-10-01").limit(4);
      for (const w of kn || []) {
        if (Date.now() > deadline) break;
        const b = await posGet(`${base}/${encodeURIComponent(w.pos_order_id)}`, key), o = b.data || b.order || b, x = look(o);
        r.known.push({ ...x, is275: Object.keys(x.num).filter((k) => eq(x.num[k], 275)) });
      }
    } catch (e) { r.errors.push("đơn mẫu: " + clean(e)); }
    if (r.shopee || r.errors.length) out.push(r);
  }));
  return out;
}

// Xem POS tách combo (sản phẩm cha → sản phẩm con) thế nào: chỉ đọc, không ghi gì, chỉ trả thông tin sản phẩm (không có khách hàng).
//   1) danh mục: sản phẩm cha trên POS và món con × số lượng (composite_products);
//   2) đơn mới nhất: dòng hàng nào POS đánh dấu combo (is_composite) và có kèm món con (components) không;
//      mã trông như combo ("A + B", "A x2") mà POS không khai báo món con thì đếm riêng.
async function probeCombo(sb: any, deadline: number) {
  const { data: shops, error } = await sb.from("pos_shops").select("*").eq("active", true).not("api_key_secret_id", "is", null);
  if (error) throw error;
  const like = (c: string) => /\+/.test(c) || /\S\s*[xX×]\s*\d+$/.test(c), arr = (v: any): any[] => (Array.isArray(v) ? v : []), s80 = (v: any) => (v == null ? "" : String(v).slice(0, 80));
  const out: any[] = [], need = new Set<string>();
  const part = (p: any) => {
    const vid = String(p?.variation_id ?? p?.component_id ?? p?.id ?? ""); if (vid) need.add(vid);
    const vi = p?.variation_info || p?.component || p?.variation || {};
    return { vid, qty: Number(p?.quantity ?? p?.count ?? 1), ...(p?.item_quantity != null ? { item_qty: Number(p.item_quantity) } : {}), code: s80(vi?.product_display_id ?? vi?.product?.display_id ?? vi?.display_id), name: s80(vi?.name ?? vi?.product?.name) };
  };
  await Promise.all(((shops || []) as Shop[]).filter((s) => s.pos_shop_id).map(async (shop) => {
    const r: any = { shop: shop.name, catalog: { total: 0, with_parts: 0, partial: false, items: [] }, orders: { read: 0, lines: 0, composite: 0, with_parts: 0, like_combo: 0, like_not_composite: 0, item_keys: [], part_keys: [], samples: [], not_declared: {} }, errors: [] };
    out.push(r);
    const { data: key } = await sb.rpc("internal_get_pos_key", { p_shop: shop.id });
    if (!key) { r.errors.push("Shop chưa có API key"); return; }
    const base = `/shops/${encodeURIComponent(shop.pos_shop_id)}`;
    try {
      for (let page = 1, pages = 1; page <= pages; page++) {
        if (Date.now() > deadline || page > 40) { r.catalog.partial = true; break; }
        const b = await posGet(base + "/products/variations", key, { page_number: page, page_size: PAGE_SIZE, included_composite: "parent" });
        const list = arr(b.data); pages = Number(b.total_pages) || pages;
        for (const v of list) {
          const ps = arr(v?.composite_products);
          if (!v?.is_composite && !ps.length) continue;   // POS bỏ qua bộ lọc thì tự lọc
          r.catalog.total++; if (ps.length) r.catalog.with_parts++;
          if (r.catalog.items.length < 300) r.catalog.items.push({ code: s80(v?.product?.display_id), vcode: s80(v?.display_id), name: s80(v?.product?.name), parts: ps.map(part) });
        }
        if (!list.length) break;
      }
    } catch (e) { r.errors.push("Danh mục: " + String((e as Error).message || e).replace(/api_key=[^&\s)]*/g, "api_key=•••").slice(0, 200)); }
    try {
      const ik = new Set<string>(), pk = new Set<string>(), o = r.orders;
      for (let page = 1; page <= 5 && Date.now() < deadline; page++) {
        const list = arr((await posGet(base + "/orders", key, { page_number: page, page_size: PAGE_SIZE })).data);
        for (const od of list) {
          o.read++; const items = arr(od?.items); let keep = false;
          for (const i of items) {
            o.lines++; Object.keys(i || {}).forEach((k) => ik.add(k));
            const code = String(i?.variation_info?.product_display_id ?? i?.variation_info?.display_id ?? ""), ps = arr(i?.components);
            ps.forEach((p) => Object.keys(p || {}).forEach((k) => pk.add(k)));
            if (i?.is_composite || ps.length) { o.composite++; keep = true; } if (ps.length) o.with_parts++;
            if (like(code)) { o.like_combo++; if (!i?.is_composite && !ps.length) { o.like_not_composite++; o.not_declared[code.slice(0, 80)] = (o.not_declared[code.slice(0, 80)] || 0) + 1; } }
          }
          // Giữ đủ mọi dòng của đơn mẫu để biết POS có ghi thêm món con thành dòng riêng (tính hai lần) không.
          // Ưu tiên giữ đơn mua từ 2 combo trở lên: để biết POS ghi số lượng món con theo 1 combo hay đã nhân.
          const many = items.some((i) => arr(i?.components).length && Number(i?.quantity) > 1);
          if (keep && (many ? (o.multi = (o.multi || 0) + 1) <= 8 : (o.single = (o.single || 0) + 1) <= 4)) o.samples.push(items.map((i) => ({ code: s80(i?.variation_info?.product_display_id ?? i?.variation_info?.display_id), name: s80(i?.variation_info?.name), qty: i?.quantity, is_composite: !!i?.is_composite, parts: arr(i?.components).map(part) })));
        }
        if (list.length < PAGE_SIZE) break;
      }
      o.item_keys = [...ik].sort(); o.part_keys = [...pk].sort();
      o.not_declared = Object.fromEntries(Object.entries(o.not_declared).sort((a: any, b: any) => b[1] - a[1]).slice(0, 40));
    } catch (e) { r.errors.push("Đơn hàng: " + String((e as Error).message || e).replace(/api_key=[^&\s)]*/g, "api_key=•••").slice(0, 200)); }
  }));
  // Món con chỉ có mã biến thể: đổi sang mã sản phẩm theo danh mục đã lưu trên web.
  const names = new Map<string, any>(), ids = [...need];
  for (let i = 0; i < ids.length; i += 200) {
    const { data } = await sb.from("pos_products").select("variation_id,code,name").in("variation_id", ids.slice(i, i + 200));
    (data || []).forEach((x: any) => names.set(String(x.variation_id), x));
  }
  const fill = (p: any) => { const n = names.get(p.vid); if (n) { p.code = p.code || n.code; p.name = p.name || n.name; } if (p.code) delete p.vid; };
  out.forEach((r) => { r.catalog.items.forEach((c: any) => c.parts.forEach(fill)); r.orders.samples.forEach((s: any) => s.forEach((i: any) => i.parts.forEach(fill))); });
  return out;
}

// POS có thể trả giờ không kèm múi giờ; coi là UTC.
function ts(v: unknown): string | null {
  if (v == null || v === "") return null;
  if (typeof v === "number") return new Date(v < 1e12 ? v * 1000 : v).toISOString();
  const s = String(v);
  const d = new Date(/[zZ]|[+-]\d\d:?\d\d$/.test(s) ? s : s + "Z");
  return isNaN(+d) ? null : d.toISOString();
}
const num = (v: unknown) => (v == null || v === "" || isNaN(Number(v)) ? null : Number(v));

// Tên trường lấy theo webhook và tài liệu cộng đồng của POS; cột raw giữ nguyên đơn gốc để chỉnh sau.
function mapOrder(shopId: string, o: any) {
  const items = Array.isArray(o.items) ? o.items.map((i: any) => ({
    name: i.variation_info?.name ?? i.product_name ?? i.name ?? null,
    code: i.variation_info?.product_display_id || i.variation_info?.display_id || i.product_display_id || null,
    product_id: i.product_id ?? null,
    variation_id: i.variation_id ?? null,
    quantity: num(i.quantity),
    price: num(i.variation_info?.retail_price ?? i.retail_price),
  })) : null;
  const addr = o.shipping_address || {};
  return {
    shop_id: shopId,
    pos_order_id: String(o.id ?? o.system_id),
    status: num(o.status),
    status_name: o.status_name ?? null,
    inserted_at: ts(o.inserted_at),
    updated_at: ts(o.updated_at),
    total_price: num(o.total_price_after_sub_discount ?? o.total_price),
    cod: num(o.cod),
    shipping_fee: num(o.shipping_fee),
    bill_full_name: o.bill_full_name ?? null,
    bill_phone_number: o.bill_phone_number ?? null,
    province: addr.province_name ?? addr.province_id ?? null,
    tracking: o.partner?.extend_code ?? o.partner?.tracking_code ?? null,
    warehouse: o.warehouse_info?.name ?? (o.warehouse_id != null ? String(o.warehouse_id) : null),
    seller: o.assigning_seller?.name ?? o.marketer?.name ?? (o.assigning_seller_id != null ? String(o.assigning_seller_id) : null),
    items,
    raw: o,
    synced_at: new Date().toISOString(),
  };
}

// Lọc các đơn thật sự mới / vừa đổi: so giờ cập nhật trên POS với bản đang lưu.
async function onlyChanged(sb: ReturnType<typeof adminClient>, shopId: string, rows: ReturnType<typeof mapOrder>[]) {
  if (!rows.length) return rows;
  const have = new Map<string, number>();
  for (let i = 0; i < rows.length; i += 200) {
    const ids = rows.slice(i, i + 200).map((r) => r.pos_order_id);
    const { data, error } = await sb.from("orders").select("pos_order_id, updated_at").eq("shop_id", shopId).in("pos_order_id", ids);
    if (error) return rows; // không so được thì ghi hết như cũ
    (data || []).forEach((x: any) => have.set(String(x.pos_order_id), x.updated_at ? +new Date(x.updated_at) : NaN));
  }
  return rows.filter((r) => { const t = have.get(r.pos_order_id); return t === undefined || !r.updated_at || !(t === +new Date(r.updated_at)); });
}

// Ghi một nhóm đơn; nếu quá giờ (statement timeout) thì chia đôi ghi lại, tới từng đơn một.
// Một đơn lẻ vẫn quá giờ thì thử lại 1 lần rồi mới báo lỗi, để không kẹt mãi ở một trang.
const isTimeout = (e: any) => /statement timeout|57014/i.test(String(e?.message || e?.code || e));
async function upsertSplit(sb: ReturnType<typeof adminClient>, rows: any[]): Promise<void> {
  if (!rows.length) return;
  const { error } = await sb.from("orders").upsert(rows, { onConflict: "shop_id,pos_order_id" });
  if (!error) return;
  if (!isTimeout(error)) throw error;
  if (rows.length === 1) {
    await new Promise((r) => setTimeout(r, 1500));
    const again = await sb.from("orders").upsert(rows, { onConflict: "shop_id,pos_order_id" });
    if (again.error) throw new Error(`Đơn ${rows[0].pos_order_id}: ${again.error.message}`);
    return;
  }
  const mid = Math.ceil(rows.length / 2);
  await upsertSplit(sb, rows.slice(0, mid));
  await upsertSplit(sb, rows.slice(mid));
}

// Mốc đầu / cuối một ngày (yyyy-mm-dd) theo múi giờ, trả về mili-giây UTC.
function tzOffsetMs(tz: string, at: number) {
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-US", { timeZone: tz, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit" })
    .formatToParts(new Date(at)).map((x) => [x.type, x.value]));
  return Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute, +p.second) - at;
}
function dayBounds(day: string, tz: string): [number, number] {
  const [y, m, d] = day.split("-").map(Number), utc0 = Date.UTC(y, m - 1, d);
  const from = utc0 - tzOffsetMs(tz, utc0), to = Date.UTC(y, m - 1, d + 1) - tzOffsetMs(tz, Date.UTC(y, m - 1, d + 1));
  return [from, to];
}

// Danh sách đơn của POS không kèm lịch sử trạng thái, nên web không biết đơn chuyển sang "Đã hoàn" lúc nào.
// Đơn đang ở Đã hoàn / Hoàn một phần: hỏi POS bản đầy đủ của đơn (có lịch sử) để database lấy đúng thời điểm hoàn.
const hasHistory = (o: any) => Array.isArray(o?.status_history) || Array.isArray(o?.histories);
async function withHistory(shop: Shop, key: string, rows: ReturnType<typeof mapOrder>[], deadline: number) {
  const need = rows.map((r, i) => [r, i] as const).filter(([r]) => (r.status === 5 || r.status === 15) && !hasHistory(r.raw)).slice(0, 60);
  for (let j = 0; j < need.length && Date.now() < deadline - 10000; j += 5) {
    await Promise.all(need.slice(j, j + 5).map(async ([r, i]) => {
      try {
        const b = await posGet(`/shops/${encodeURIComponent(shop.pos_shop_id!)}/orders/${encodeURIComponent(r.pos_order_id)}`, key);
        const o = b && typeof b.data === "object" && !Array.isArray(b.data) ? b.data : b?.order ?? b;
        if (o && (o.id ?? o.system_id) != null && hasHistory(o)) rows[i] = mapOrder(shop.id, o);
      } catch { /* giữ bản rút gọn, database dùng mốc cũ */ }
    }));
  }
  return rows;
}

async function syncShop(sb: ReturnType<typeof adminClient>, shop: Shop, trigger: string, deadline: number) {
  // Lượt khác đang kéo shop này thì bỏ qua, tránh hai lượt ghi chồng nhau.
  const { data: locked, error: le } = await sb.rpc("internal_lock_shop", { p_shop: shop.id });
  if (le) return { shop: shop.name, status: "error", pages: 0, orders: 0, error: "Chưa chạy SQL 20261024010000_sync_lock.sql trên Supabase: " + le.message };
  if (locked !== true) return { shop: shop.name, status: "busy", pages: 0, orders: 0, error: null };
  const { data: run } = await sb.from("sync_runs").insert({ shop_id: shop.id, trigger, status: "running" }).select("id").single();
  let pages = 0, count = 0;
  const finish = async (patch: Record<string, unknown>, status: string, error: string | null) => {
    await sb.from("pos_shops").update({ ...patch, sync_lock_at: null, last_sync_status: status, last_sync_error: error, last_sync_count: count }).eq("id", shop.id);
    if (run) await sb.from("sync_runs").update({ finished_at: new Date().toISOString(), pages, orders: count, status, error }).eq("id", run.id);
    return { shop: shop.name, status, pages, orders: count, error };
  };
  try {
    if (!shop.pos_shop_id) throw new Error("Chưa điền Shop ID POS");
    const { data: key, error: ke } = await sb.rpc("internal_get_pos_key", { p_shop: shop.id });
    if (ke) throw ke;
    if (!key) throw new Error("Chưa có API key");

    // Tiếp tục cửa sổ đang dở, hoặc mở cửa sổ mới từ lần đồng bộ trước (lùi một chút) đến bây giờ.
    // Mốc đồng bộ admin chọn (Quản trị → Kết nối POS): đơn tạo trước mốc thì không kéo, không giữ.
    const { data: cut, error: ce } = await sb.rpc("sync_cutoff", { p_shop: shop.id });
    if (ce) throw new Error("Chưa chạy SQL 20261025020000_sync_range.sql trên Supabase: " + ce.message);
    const cutoff = new Date(cut as string);
    const start = shop.sync_window_start ? new Date(shop.sync_window_start)
      : shop.last_synced_at ? new Date(Math.max(+new Date(shop.last_synced_at) - OVERLAP_MS, +cutoff))
      : cutoff;
    const end = shop.sync_window_end ? new Date(shop.sync_window_end) : new Date();
    // Lùi một trang khi làm tiếp: đơn được cập nhật trong lúc chạy có thể làm các trang dịch đi.
    let page = Math.max(1, (shop.sync_page ?? 1) - (shop.sync_page ? 1 : 0));
    // Lần đầu (chưa đồng bộ xong lần nào): lọc theo NGÀY TẠO trong [mốc, end], chỉ đơn trong khoảng, không phí
    // thời gian vào đơn cũ vừa đổi trạng thái. Sau đó: lọc theo ngày cập nhật để bắt đơn đổi trạng thái.
    const backfill = !shop.last_synced_at;
    // include_removed=1: lấy cả đơn đã xoá trên POS để web đánh dấu "Đã xoá" (mặc định POS ẩn đơn đã xoá).
    const params: Record<string, string | number> = backfill
      ? { updateStatus: "inserted_at", startDateTime: Math.floor(+start / 1000), endDateTime: Math.floor(+end / 1000), include_removed: 1 }
      : { updateStatus: "updated_at", startDateTime: Math.floor(+start / 1000), endDateTime: Math.floor(+end / 1000), option_sort: "last_updated_order_asc", include_removed: 1 };
    let total: number | null = shop.sync_window_start ? (shop.sync_total ?? null) : null, totalPages = 0;

    // Chạy song song: trong lúc ghi nhóm trang trước vào Supabase thì đã tải nhóm trang sau từ POS.
    // Chỉ một lượt ghi chạy cùng lúc; tiến độ (sync_page) chỉ ghi sau khi đơn của các trang đó đã lưu xong,
    // nên dừng giữa chừng thì lần sau làm tiếp đúng chỗ, không sót trang.
    let safePage = page;
    let writing: Promise<void> = Promise.resolve();
    const writeBatch = (rows: ReturnType<typeof mapOrder>[], nextPage: number) => {
      writing = (async () => {
        for (let i = 0; i < rows.length; i += WRITE_CHUNK) await upsertSplit(sb, rows.slice(i, i + WRITE_CHUNK));
        count += rows.length;
        safePage = nextPage;
        // Ghi tiến độ để trang Quản trị hiện thanh tiến độ.
        await sb.from("pos_shops").update({
          sync_total: total, sync_done: Math.min(total ?? Infinity, (nextPage - 1) * PAGE_SIZE),
          sync_window_start: start.toISOString(), sync_window_end: end.toISOString(), sync_page: nextPage,
        }).eq("id", shop.id);
      })();
      writing.catch(() => {}); // lỗi được báo khi chờ lượt ghi (await writing) bên dưới
    };

    while (true) {
      if (Date.now() > deadline) {
        await writing;
        return await finish({ sync_window_start: start.toISOString(), sync_window_end: end.toISOString(), sync_page: safePage }, "partial", null);
      }
      // Gọi vài trang song song; trang vượt quá cuối danh sách trả về rỗng, không sao.
      const n = totalPages ? Math.max(1, Math.min(PARALLEL, totalPages - page + 1)) : (page === 1 ? 1 : PARALLEL);
      const batch = await Promise.all(Array.from({ length: n }, (_, i) =>
        posGet(`/shops/${encodeURIComponent(shop.pos_shop_id)}/orders`, key, { page_number: page + i, page_size: PAGE_SIZE, ...params })));
      let stop = false, last = page;
      const rows: ReturnType<typeof mapOrder>[] = [];
      for (let i = 0; i < batch.length; i++) {
        const body = batch[i];
        const list: any[] = Array.isArray(body.data) ? body.data : Array.isArray(body.orders) ? body.orders : [];
        pages++; last = page + i;
        totalPages = Number(body.total_pages) || totalPages;
        total = Number(body.total_entries) || total;
        // Lọc theo ngày tạo: đơn cũ vừa đổi trạng thái vẫn nằm trong danh sách "vừa cập nhật".
        for (const o of list) {
          if (o && (o.id ?? o.system_id) != null && !(ts(o.inserted_at) && new Date(ts(o.inserted_at)!) < cutoff)) rows.push(mapOrder(shop.id, o));
        }
        if (!list.length || (totalPages ? last >= totalPages : list.length < PAGE_SIZE)) { stop = true; break; }
      }
      await writing;            // lượt ghi trước phải xong (và không lỗi) rồi mới ghi tiếp
      // Kéo định kỳ (không phải kéo lần đầu / kéo lại): bỏ qua đơn không đổi gì so với bản đang lưu (cùng giờ cập nhật trên POS).
      // Mỗi lần ghi đơn, database phải tính lại giá vốn, nhân sự, kênh… nên ghi đè đơn không đổi là phí sức máy chủ.
      writeBatch(backfill ? rows : await withHistory(shop, key as string, await onlyChanged(sb, shop.id, rows), deadline), last + 1);
      if (stop) break;
      page = last + 1;
    }
    await writing;
    return await finish({ last_synced_at: end.toISOString(), sync_window_start: null, sync_window_end: null, sync_page: null, sync_done: total ?? count, sync_total: total }, "ok", null);
  } catch (e) {
    return await finish({}, "error", (e as Error).message || String(e));
  }
}

// Tính lại phân bổ đơn (sau khi sửa nhân sự / kênh / team) theo từng đợt cho tới khi hết giờ.
async function drainRecompute(sb: ReturnType<typeof adminClient>, until: number) {
  let total = 0;
  while (Date.now() < until - 5000) {
    const { data, error } = await sb.rpc("recompute_batch", { p_limit: 1000 });
    if (error || !data?.[0]) break; // chưa chạy SQL 20261025040000_recompute_batches.sql
    total += Number(data[0].done) || 0;
    if (!Number(data[0].remaining)) break;
  }
  return total;
}

// Tổng hợp lại bảng số liệu theo ngày (order_daily) cho các ngày vừa có đơn đổi. Báo cáo vẫn đúng khi chưa kịp
// tổng hợp (phần chưa tổng hợp được tính thẳng từ đơn), việc này chỉ để báo cáo nhanh.
async function drainDaily(sb: ReturnType<typeof adminClient>, until: number) {
  let total = 0;
  while (Date.now() < until - 4000) {
    const { data, error } = await sb.rpc("order_daily_refresh", { p_ms: 3000 });
    if (error || !data?.[0]) break; // chưa chạy SQL 20261112030000_order_daily.sql
    total += Number(data[0].done) || 0;
    if (!Number(data[0].remaining) || !Number(data[0].done)) break;
  }
  return total;
}

Deno.serve(async (req) => withCors(req, await handle(req)));

async function handle(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Chỉ nhận POST" }, 405);
  const deadline = Date.now() + TIME_BUDGET_MS;
  const sb = adminClient();

  let body: Record<string, any> = {};
  try { body = await req.json(); } catch { /* body rỗng */ }

  // Người gọi: lịch đồng bộ (mã bí mật) hoặc người dùng đã đăng nhập.
  const cronSecret = req.headers.get("x-cron-secret") || "";
  let trigger = "cron", role: string | null = null;
  if (cronSecret) {
    const { data: ok } = await sb.rpc("internal_check_cron_secret", { p_secret: cronSecret });
    if (!ok) return json({ error: "Sai mã cron" }, 401);
    if (body.action !== "sync") return json({ error: "Lịch chỉ được gọi sync" }, 403);
  } else {
    const caller = await getCaller(req, sb);
    if (!caller) return json({ error: "Chưa đăng nhập" }, 401);
    role = caller.role;
    trigger = caller.email;
  }
  const isAdmin = role === "admin";

  try {
    if (body.action === "test" || body.action === "sample") {
      if (!isAdmin) return json({ error: "Chỉ admin" }, 403);
      const { data: shop } = await sb.from("pos_shops").select("*").eq("id", body.shop).maybeSingle();
      if (!shop) return json({ error: "Không tìm thấy shop" }, 404);
      if (!shop.pos_shop_id) return json({ error: "Chưa điền Shop ID POS" }, 400);
      const { data: key } = await sb.rpc("internal_get_pos_key", { p_shop: shop.id });
      if (!key) return json({ error: "Shop chưa có API key" }, 400);
      const path = `/shops/${encodeURIComponent(shop.pos_shop_id)}`;
      if (body.action === "sample") {
        const o = await posGet(path + "/orders", key, { page_number: 1, page_size: 1 });
        return json({ ok: true, order: (o.data || o.orders || [])[0] ?? null, keys: Object.keys(o) });
      }
      const [wh, o] = await Promise.all([
        posGet(path + "/warehouses", key),
        posGet(path + "/orders", key, { page_number: 1, page_size: 1 }),
      ]);
      return json({
        ok: true,
        warehouses: (wh.data || []).map((w: any) => ({ id: w.id, name: w.name })),
        total_orders: o.total_entries ?? o.total ?? null,
      });
    }

    // Dò xem POS trả phiếu nhập kho / kiểm kho / chuyển kho / tồn theo kho thế nào (để viết phần kéo nhập kho cho đúng).
    // Chỉ đọc: gọi vài đường dẫn có thể có, trả về tên các trường và một bản ghi mẫu đã cắt gọn.
    if (body.action === "probe_stock") {
      if (!isAdmin) return json({ error: "Chỉ admin" }, 403);
      const { data: shop } = await sb.from("pos_shops").select("*").eq("id", body.shop).maybeSingle();
      if (!shop) return json({ error: "Không tìm thấy shop" }, 404);
      if (!shop.pos_shop_id) return json({ error: "Chưa điền Shop ID POS" }, 400);
      const { data: key } = await sb.rpc("internal_get_pos_key", { p_shop: shop.id });
      if (!key) return json({ error: "Shop chưa có API key" }, 400);
      const base = `/shops/${encodeURIComponent(shop.pos_shop_id)}`;
      // Cắt gọn: chuỗi dài, mảng chỉ giữ 2 phần tử đầu, sâu tối đa 5 tầng.
      const trim = (v: any, d = 0): any => {
        if (v == null || typeof v === "number" || typeof v === "boolean") return v;
        if (typeof v === "string") return v.length > 80 ? v.slice(0, 80) + "…" : v;
        if (d >= 5) return Array.isArray(v) ? `[${v.length} phần tử]` : "{…}";
        if (Array.isArray(v)) return v.slice(0, 2).map((x) => trim(x, d + 1)).concat(v.length > 2 ? [`… còn ${v.length - 2} phần tử`] : []);
        return Object.fromEntries(Object.entries(v).slice(0, 60).map(([k, x]) => [k, trim(x, d + 1)]));
      };
      const paths = ["/purchases", "/purchase_orders", "/stocktakings", "/transfers", "/inventory_histories", "/products/variations", "/warehouses"];
      const out: Record<string, unknown> = {};
      await Promise.all(paths.map(async (p) => {
        try {
          const r = await posGet(base + p, key, { page_number: 1, page_size: 2 });
          const list = Array.isArray(r.data) ? r.data : Array.isArray(r) ? r : null;
          out[p] = { ok: true, keys: Object.keys(r), total: r.total_entries ?? r.total ?? null, total_pages: r.total_pages ?? null,
            count: list ? list.length : null, first: list ? trim(list[0] ?? null) : trim(r) };
        } catch (e) { out[p] = { ok: false, error: String((e as Error).message || e).slice(0, 300) }; }
      }));
      return json({ ok: true, shop: shop.name, probe: out });
    }

    if (body.action === "probe_wallet") {
      if (!isAdmin) return json({ error: "Chỉ admin" }, 403);
      return json({ ok: true, shops: await probeWallet(sb, Date.now() + 60_000) });
    }

    if (body.action === "probe_combo") {
      if (!isAdmin) return json({ error: "Chỉ admin" }, 403);
      return json({ ok: true, shops: await probeCombo(sb, Date.now() + 60_000) });
    }

    if (body.action === "sync") {
      if (trigger !== "cron" && !["admin", "quan_ly"].includes(role || "")) return json({ error: "Chỉ admin hoặc quản lý" }, 403);
      let q = sb.from("pos_shops").select("*").eq("active", true).not("api_key_secret_id", "is", null);
      if (body.shop) q = q.eq("id", body.shop);
      // Kéo lại từ mốc đồng bộ: một shop, hoặc tất cả (sau khi admin đổi khoảng đồng bộ).
      if (body.reset && isAdmin) {
        let r = sb.from("pos_shops").update({ last_synced_at: null, sync_window_start: null, sync_window_end: null, sync_page: null, sync_total: null, sync_done: null });
        r = body.shop ? r.eq("id", body.shop) : r.not("id", "is", null);
        await r;
      }
      // Shop lâu chưa đồng bộ nhất chạy trước, để shop lớn không chiếm hết thời gian của shop khác.
      const { data: shops, error } = await q.order("last_synced_at", { ascending: true, nullsFirst: true });
      if (error) throw error;
      const results = [];
      for (const s of shops as Shop[]) {
        if (Date.now() > deadline) { results.push({ shop: s.name, status: "skipped", error: "Hết thời gian, lần sau làm tiếp" }); continue; }
        results.push(await syncShop(sb, s, trigger, deadline));
      }
      // Lịch tự động dọn đơn cũ hơn mốc (nếu admin bật) và nhật ký cũ.
      let purged: number | null = null;
      if (trigger === "cron" || body.purge) {
        const { data } = await sb.rpc("purge_old_orders");
        purged = typeof data === "number" ? data : null;
      }
      const recomputed = await drainRecompute(sb, deadline + 20_000);
      const summarized = await drainDaily(sb, deadline + 30_000);
      // Lịch tự động: kéo phiếu nhập kho từ POS, cách nhau ít nhất 30 phút. Lỗi ở đây không làm hỏng lượt đồng bộ đơn.
      let purchases: unknown = null;
      if (trigger === "cron") {
        try {
          const { data: last } = await sb.from("app_settings").select("value").eq("key", "pos_purchases").maybeSingle();
          const at = last?.value?.at ? +new Date(last.value.at) : 0;
          if (Date.now() - at > 30 * 60_000) purchases = await syncPurchases(sb, deadline + 40_000, at ? at - 2 * 3600_000 : 0);
        } catch (e) { purchases = { error: String((e as Error).message || e).slice(0, 200) }; }
      }
      // Ảnh sản phẩm: lấy lại mỗi 6 giờ.
      let images: unknown = null;
      if (trigger === "cron") {
        try {
          const { data: last } = await sb.from("app_settings").select("value").eq("key", "pos_images").maybeSingle();
          const at = last?.value?.at ? +new Date(last.value.at) : 0;
          if (Date.now() - at > 6 * 3600_000) images = await syncImages(sb, deadline + 45_000);
        } catch (e) { images = { error: String((e as Error).message || e).slice(0, 200) }; }
      }
      return json({ ok: true, results, purged, recomputed, summarized, purchases, images });
    }

    // Kéo phiếu nhập kho từ POS ngay (nút ở Tồn kho → Phiếu kho).
    if (body.action === "purchases") {
      if (!["admin", "quan_ly", "ke_toan", "ke_toan_vien", "kho"].includes(role || "")) return json({ error: "Chỉ admin, quản lý, kế toán hoặc kho" }, 403);
      // Trước khi lấy phiếu: đọc danh mục sản phẩm để gộp mã cũ về mã hiện tại (lỗi ở đây không chặn việc lấy phiếu).
      let catalog: unknown = null;
      try { catalog = await syncImages(sb, deadline - 30_000); } catch (e) { catalog = { error: String((e as Error).message || e).slice(0, 200) }; }
      return json({ ok: true, ...(await syncPurchases(sb, deadline)), catalog });
    }

    // Lấy ảnh sản phẩm từ POS ngay (nút ở Tồn kho).
    if (body.action === "images") {
      if (!["admin", "quan_ly", "ke_toan", "ke_toan_vien", "kho"].includes(role || "")) return json({ error: "Chỉ admin, quản lý, kế toán hoặc kho" }, 403);
      return json({ ok: true, ...(await syncImages(sb, deadline)) });
    }

    // Đối chiếu số đơn một ngày giữa POS và web, cắt ngày theo giờ của thị trường của shop (như POS và các báo cáo trên web).
    if (body.action === "count") {
      if (!["admin", "quan_ly"].includes(role || "")) return json({ error: "Chỉ admin hoặc quản lý" }, 403);
      const day = String(body.day || "");
      if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) return json({ error: "Ngày không hợp lệ" }, 400);
      const { data: shops, error } = await sb.from("pos_shops").select("id, name, pos_shop_id, market_id, markets(timezone)")
        .eq("active", true).not("api_key_secret_id", "is", null).order("name");
      if (error) throw error;
      const results = await Promise.all((shops as any[]).map(async (s) => {
        const shopTz = s.markets?.timezone || "Asia/Ho_Chi_Minh";
        const tzs = [shopTz];
        const { data: key } = await sb.rpc("internal_get_pos_key", { p_shop: s.id });
        const out: any = { shop: s.name, shop_id: s.id, shop_tz: shopTz, by_tz: [] };
        for (const tz of tzs) {
          const [from, to] = dayBounds(day, tz);
          const q = { updateStatus: "inserted_at", startDateTime: Math.floor(from / 1000), endDateTime: Math.floor(to / 1000) - 1, page_number: 1, page_size: 1 };
          const path = `/shops/${encodeURIComponent(s.pos_shop_id)}/orders`;
          const row: any = { tz, from: new Date(from).toISOString(), to: new Date(to).toISOString() };
          try {
            const [a, b] = await Promise.all([posGet(path, key, q), posGet(path, key, { ...q, include_removed: 1 })]);
            row.pos = Number(a.total_entries ?? a.total ?? NaN); row.pos_with_removed = Number(b.total_entries ?? b.total ?? NaN);
          } catch (e) { row.pos_error = (e as Error).message; }
          // Web: đơn có ngày theo giờ thị trường = ngày đã chọn (cột local_day), không tính đơn đã xoá (7).
          const base = (byDay: boolean) => {
            const q = sb.from("orders").select("pos_order_id", { count: "exact", head: true }).eq("shop_id", s.id).or("status.is.null,status.neq.7");
            return byDay ? q.eq("local_day", day) : q.gte("inserted_at", new Date(from).toISOString()).lt("inserted_at", new Date(to).toISOString());
          };
          let all = await base(true), byDay = true;
          if (all.error) { byDay = false; all = await base(false); }
          const cancel = await base(byDay).eq("status", 6);
          row.web_total = all.count ?? 0; row.web_cancel = cancel.count ?? 0;
          out.by_tz.push(row);
        }
        return out;
      }));
      return json({ ok: true, day, results });
    }

    // So từng đơn của một ngày giữa POS và web: đơn chỉ có trên POS, chỉ có trên web, lệch trạng thái.
    // fix: true → ghi lại bản trên POS của các đơn thiếu / lệch vào web (như đồng bộ, chỉ những đơn đó).
    if (body.action === "diff") {
      if (!["admin", "quan_ly"].includes(role || "")) return json({ error: "Chỉ admin hoặc quản lý" }, 403);
      const day = String(body.day || "");
      if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) return json({ error: "Ngày không hợp lệ" }, 400);
      const { data: s, error } = await sb.from("pos_shops").select("id, name, pos_shop_id, markets(timezone)").eq("id", String(body.shop_id || "")).maybeSingle();
      if (error) throw error;
      if (!s) return json({ error: "Không thấy shop" }, 404);
      const { data: key } = await sb.rpc("internal_get_pos_key", { p_shop: (s as any).id });
      if (!key) return json({ error: "Shop chưa có API key" }, 400);
      const tz = (s as any).markets?.timezone || "Asia/Ho_Chi_Minh";
      const [from, to] = dayBounds(day, tz);
      const path = `/shops/${encodeURIComponent((s as any).pos_shop_id)}/orders`;
      const q = { updateStatus: "inserted_at", startDateTime: Math.floor(from / 1000), endDateTime: Math.floor(to / 1000) - 1, include_removed: 1, page_size: PAGE_SIZE };
      // Tải hết đơn của ngày trên POS (trang 1 cho biết số trang, các trang sau gọi song song).
      const first = await posGet(path, key, { ...q, page_number: 1 });
      const listOf = (b: any): any[] => Array.isArray(b?.data) ? b.data : Array.isArray(b?.orders) ? b.orders : [];
      const posOrders: any[] = [...listOf(first)];
      const totalPages = Number(first.total_pages) || 1;
      for (let p0 = 2; p0 <= totalPages; p0 += PARALLEL) {
        const n = Math.min(PARALLEL, totalPages - p0 + 1);
        const got = await Promise.all(Array.from({ length: n }, (_, i) => posGet(path, key, { ...q, page_number: p0 + i })));
        got.forEach((b) => posOrders.push(...listOf(b)));
      }
      const removed = (o: any) => ["true", "1"].includes(String(o.is_removed ?? o.is_deleted ?? o.removed ?? "false")) || !!(o.removed_at || o.deleted_at);
      const posSt = (o: any) => removed(o) ? 7 : num(o.status);
      const pos = new Map<string, any>();
      for (const o of posOrders) { const id = String(o.id ?? o.system_id ?? ""); if (id) pos.set(id, o); }
      // Đơn trên web của ngày đó (đọc từng trang 1.000 dòng).
      const web = new Map<string, any>();
      for (let i = 0; ; i += 1000) {
        const r = await sb.from("orders").select("pos_order_id, status, status_name, source_name, channel_id, synced_at").eq("shop_id", (s as any).id).eq("local_day", day).range(i, i + 999);
        if (r.error) throw r.error;
        (r.data || []).forEach((x: any) => web.set(String(x.pos_order_id), x));
        if (!r.data || r.data.length < 1000) break;
      }
      const onlyPos: any[] = [], onlyWeb: any[] = [], diff: any[] = [];
      for (const [id, o] of pos) {
        const w = web.get(id), st = posSt(o), src = o.order_sources_name ?? null;
        if (!w) onlyPos.push({ id, pos_status: st, pos_status_name: o.status_name ?? null, source: src });
        else if ((w.status ?? null) !== st) diff.push({ id, pos_status: st, pos_status_name: o.status_name ?? null, web_status: w.status, web_status_name: w.status_name, source: src, synced_at: w.synced_at });
      }
      for (const [id, w] of web) if (!pos.has(id)) onlyWeb.push({ id, web_status: w.status, web_status_name: w.status_name, source: w.source_name });
      // Số đơn không huỷ / không xoá theo nguồn đơn, để so với bộ lọc trên POS.
      const bySrc = new Map<string, { pos: number; web: number }>();
      const bump = (k: string, f: "pos" | "web") => { const v = bySrc.get(k) || { pos: 0, web: 0 }; v[f]++; bySrc.set(k, v); };
      for (const o of pos.values()) if (![6, 7].includes(posSt(o) as number)) bump(o.order_sources_name || "(không có nguồn)", "pos");
      for (const w of web.values()) if (![6, 7].includes(w.status)) bump(w.source_name || "(không có nguồn)", "web");
      let fixed = 0;
      if (body.fix) {
        const ids = new Set([...onlyPos.map((x) => x.id), ...diff.map((x) => x.id)]);
        const rows = [...ids].map((id) => mapOrder((s as any).id, pos.get(id)));
        for (let i = 0; i < rows.length; i += WRITE_CHUNK) await upsertSplit(sb, rows.slice(i, i + WRITE_CHUNK));
        fixed = rows.length;
      }
      const notCancel = (arr: Iterable<any>, f: (x: any) => any) => [...arr].filter((x) => ![6, 7].includes(f(x))).length;
      return json({
        ok: true, day, shop: (s as any).name, tz, fixed,
        pos_total: pos.size, web_total: web.size,
        pos_active: notCancel(pos.values(), posSt), web_active: notCancel(web.values(), (w) => w.status),
        only_pos: onlyPos.slice(0, 300), only_web: onlyWeb.slice(0, 300), diff: diff.slice(0, 300),
        n_only_pos: onlyPos.length, n_only_web: onlyWeb.length, n_diff: diff.length,
        by_source: [...bySrc.entries()].map(([k, v]) => ({ source: k, ...v })).sort((a, b) => b.pos + b.web - a.pos - a.web),
      });
    }

    // Đối chiếu thời điểm hoàn của từng đơn với POS (kéo lại đơn đầy đủ, có lịch sử trạng thái).
    // fix = true: ghi lại đơn từ bản đầy đủ để database tính lại ngày gửi / ngày hoàn theo lịch sử trạng thái của POS.
    if (body.action === "return_ids") {
      if (!role || !["admin", "ke_toan", "ke_toan_vien", "quan_ly"].includes(role)) return json({ error: "Chỉ admin, kế toán, quản lý" }, 403);
      const from = String(body.from || ""), to = String(body.to || "");
      if (!/^\d{4}-\d\d-\d\d$/.test(from) || !/^\d{4}-\d\d-\d\d$/.test(to)) return json({ error: "Thiếu khoảng ngày" }, 400);
      const a = new Date(Date.parse(from + "T00:00:00Z") - 86400000).toISOString(), z = new Date(Date.parse(to + "T00:00:00Z") + 2 * 86400000).toISOString();
      const ids: string[] = [];
      for (let i = 0; ; i += 1000) {
        const { data, error } = await sb.from("orders").select("pos_order_id").in("status", [5, 15]).gte("returned_at", a).lt("returned_at", z).order("pos_order_id").range(i, i + 999);
        if (error) throw error;
        (data || []).forEach((x: any) => ids.push(String(x.pos_order_id)));
        if (!data || data.length < 1000) break;
      }
      return json({ ok: true, ids: [...new Set(ids)] });
    }

    if (body.action === "return_check") {
      // Kế toán viên được đối chiếu và sửa ngày hoàn theo POS: chỉ ghi lại đơn theo bản trên POS, không xoá gì.
      if (!role || !["admin", "ke_toan", "ke_toan_vien", "quan_ly"].includes(role)) return json({ error: "Chỉ admin, kế toán, kế toán viên, quản lý" }, 403);
      const ids = (Array.isArray(body.ids) ? body.ids : []).map((x: unknown) => String(x)).filter(Boolean).slice(0, 25);
      if (!ids.length) return json({ ok: true, rows: [] });
      const { data: web, error } = await sb.from("orders").select("shop_id, pos_order_id, tracking, status, returned_at").in("pos_order_id", ids);
      if (error) throw error;
      const shops = new Map<string, { pos: string; key: string } | null>();
      const shopOf = async (id: string) => {
        if (!shops.has(id)) {
          const { data: s } = await sb.from("pos_shops").select("id, pos_shop_id").eq("id", id).maybeSingle();
          const { data: k } = s ? await sb.rpc("internal_get_pos_key", { p_shop: id }) : { data: null };
          shops.set(id, s && s.pos_shop_id && k ? { pos: String(s.pos_shop_id), key: String(k) } : null);
        }
        return shops.get(id);
      };
      const stNum = (x: any) => { const v = x?.status ?? x?.new_status; const n = Number(v && typeof v === "object" ? v.new ?? v.to : v); return Number.isFinite(n) ? n : null; };
      const rows: any[] = [];
      const work = async (w: any) => {
        const row: any = { id: w.pos_order_id, tracking: w.tracking, web_status: w.status, web_returned_at: w.returned_at };
        try {
          const sh = await shopOf(w.shop_id);
          if (!sh) { row.err = "Shop chưa có API key"; return rows.push(row); }
          const b = await posGet(`/shops/${encodeURIComponent(sh.pos)}/orders/${encodeURIComponent(w.pos_order_id)}`, sh.key);
          const o = b && typeof b.data === "object" && !Array.isArray(b.data) ? b.data : b?.order ?? b;
          const h = Array.isArray(o?.status_history) ? o.status_history : Array.isArray(o?.histories) ? o.histories : null;
          row.has_history = !!h;
          row.history_key = Array.isArray(o?.status_history) ? "status_history" : Array.isArray(o?.histories) ? "histories" : null;
          row.pos_status = o?.status ?? null;
          row.hist = (h || []).map((x: any) => ({ s: stNum(x), at: ts(x?.updated_at ?? x?.inserted_at ?? x?.created_at ?? x?.time) })).filter((x: any) => x.s != null || x.at);
          row.sample = h && h.length ? Object.fromEntries(Object.entries(h[h.length - 1]).filter(([k]) => !/editor|name|phone|email/i.test(k)).slice(0, 8)) : null;
          const ret = row.hist.filter((x: any) => (x.s === 5 || x.s === 15) && x.at).map((x: any) => x.at).sort();
          row.pos_returned_at = ret[0] ?? null;
          row.times = Object.fromEntries(Object.entries(o || {}).filter(([k, v]) => (/(_at$|^time_|_time$|return)/i.test(k)) && (v == null || typeof v !== "object")));
          const lech = !!row.pos_returned_at && Math.abs(+new Date(row.pos_returned_at) - +new Date(w.returned_at || 0)) > 60000;
          row.lech = lech;
          if (body.fix && o && (o.id ?? o.system_id) != null && (body.fix !== "diff" || lech)) {
            row.fixed = true;
            await upsertSplit(sb, [mapOrder(w.shop_id, o)]);
            const { data: a } = await sb.from("orders").select("returned_at").eq("shop_id", w.shop_id).eq("pos_order_id", w.pos_order_id).maybeSingle();
            row.web_after = a?.returned_at ?? null;
          }
        } catch (e) { row.err = (e as Error).message || String(e); }
        rows.push(row);
      };
      const list = web || [];
      for (let i = 0; i < list.length; i += 5) await Promise.all(list.slice(i, i + 5).map(work));
      return json({ ok: true, rows });
    }

    if (body.action === "refresh") {
      if (!role) return json({ error: "Tài khoản chưa được cấp quyền" }, 403);
      const fresh = new Date(Date.now() - REFRESH_MIN_GAP_MS).toISOString();
      // Chỉ shop đã kéo xong lần đầu; shop đang kéo dở lịch sử để lịch tự động làm tiếp.
      const { data: shops, error } = await sb.from("pos_shops").select("*")
        .eq("active", true).not("api_key_secret_id", "is", null)
        .is("sync_window_start", null).not("last_synced_at", "is", null).lt("last_synced_at", fresh);
      if (error) throw error;
      const until = Date.now() + REFRESH_BUDGET_MS;
      const results = await Promise.all((shops as Shop[]).map((s) => syncShop(sb, s, "mở trang: " + trigger, until)));
      // Tổng hợp nhanh các ngày vừa có đơn đổi (tối đa ~3 giây), phần còn lại để lịch tự động làm.
      if (results.some((r: any) => Number(r?.orders) > 0)) await drainDaily(sb, Date.now() + 8000);
      // Mốc dữ liệu = shop cũ nhất trong số shop đang bán và có key.
      const { data: all } = await sb.from("pos_shops").select("name, last_synced_at")
        .eq("active", true).not("api_key_secret_id", "is", null);
      const times = (all || []).map((x) => x.last_synced_at).filter(Boolean).sort();
      return json({ ok: true, shops: (all || []).length, synced_at: times[0] ?? null, results });
    }

    return json({ error: "action không hợp lệ" }, 400);
  } catch (e) {
    return json({ error: (e as Error).message || String(e) }, 500);
  }
}
