// Tự lấy giá nhập hàng từ Google Sheet theo dõi đặt hàng (file chia sẻ "Bất kỳ ai có đường liên kết đều xem được")
// rồi ghi vào bảng purchases — cùng chỗ với "Tải dữ liệu nhập hàng" ở Cài đặt → Giá vốn.
//   - Đọc tab trong link (gid), nhận cột giống trang Cài đặt → Giá vốn: Mã sản phẩm, Tên tiếng Anh, Ngày về hàng
//     (trống thì Ngày đặt hàng), Số lượng, Đơn giá (VND) (trống thì Tổng thanh toán / số lượng), NCC, Trạng thái.
//   - Chỉ lấy dòng có trạng thái "Đã về" (nếu file có cột trạng thái).
//   - Dòng tự lấy được đánh dấu note = "Google Sheet". Mỗi lần chạy, bảng giữ đúng như file: dòng mới thì thêm,
//     dòng bị sửa / xoá trong file thì bỏ bản cũ. Dòng đã có sẵn do tải file tay (cùng mã, ngày, đơn giá) thì không thêm trùng.
//   - Xong thì tính lại giá vốn các đơn (recompute_batch) như khi tải file tay.
// Gọi bởi: lịch pg_cron mỗi giờ (header x-cron-secret) hoặc admin / kế toán ở Cài đặt → Giá vốn.
// Body: { action: "get" } | { action: "save", url } | { action: "sync" } | { action: "off" }
import { adminClient, cors, getCaller, json, withCors } from "../_shared/common.ts";

const AUTO = "Google Sheet";
const KEY = "cost_sheet";
const ROLES = ["admin", "ke_toan"];

export const norm = (x: unknown) => String(x ?? "").normalize("NFD").replace(/[̀-ͯ]/g, "").replace(/đ/gi, "d").toLowerCase().replace(/\s+/g, " ").trim();

// CSV của Google: ô có dấu phẩy / xuống dòng nằm trong ngoặc kép, "" là một dấu ngoặc kép.
export function parseCsv(text: string): string[][] {
  const out: string[][] = []; let row: string[] = [], cell = "", q = false;
  const s = text.replace(/^﻿/, "");
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (q) { if (c === '"') { if (s[i + 1] === '"') { cell += '"'; i++; } else q = false; } else cell += c; continue; }
    if (c === '"') q = true;
    else if (c === ",") { row.push(cell); cell = ""; }
    else if (c === "\n" || c === "\r") { if (c === "\r" && s[i + 1] === "\n") i++; row.push(cell); out.push(row); row = []; cell = ""; }
    else cell += c;
  }
  if (cell !== "" || row.length) { row.push(cell); out.push(row); }
  return out;
}

// Số kiểu Việt Nam ("13.864", "2,95") hoặc kiểu Anh ("13,864.5").
export function parseNum(v: unknown): number {
  let s = String(v ?? "").replace(/[^\d.,-]/g, "");
  if (!s) return NaN;
  if (/^-?\d{1,3}(\.\d{3})+(,\d+)?$/.test(s)) s = s.replace(/\./g, "").replace(",", ".");
  else if (/^-?\d{1,3}(,\d{3})+(\.\d+)?$/.test(s)) s = s.replace(/,/g, "");
  else s = s.replace(",", ".");
  return parseFloat(s);
}
// "05 /02 /2025", "5/2/25", "2025-02-05" → "2025-02-05".
export function parseDate(v: unknown): string | null {
  const s = String(v ?? "").replace(/\s+/g, ""); let m;
  const ok = (y: number, mo: number, d: number) => mo >= 1 && mo <= 12 && d >= 1 && d <= 31 && y > 2000 && y < 2100
    ? `${y}-${String(mo).padStart(2, "0")}-${String(d).padStart(2, "0")}` : null;
  if ((m = s.match(/^(\d{1,2})[\/.-](\d{1,2})[\/.-](\d{2,4})/))) return ok(+m[3] < 100 ? 2000 + +m[3] : +m[3], +m[2], +m[1]);
  if ((m = s.match(/^(\d{4})[\/.-](\d{1,2})[\/.-](\d{1,2})/))) return ok(+m[1], +m[2], +m[3]);
  return null;
}

// Cách đoán cột giống hệt trang Cài đặt → Giá vốn (admin.html, GUESS): cột cụ thể trước, cột chung chung sau.
const GUESS: [string, string[]][] = [
  ["code", ["ma san pham", "ma sp", "sku", "ma hang", "product code", "code"]],
  ["nameEn", ["ten san pham tieng anh", "tieng anh", "english name", "name en"]],
  ["name", ["ten san pham tieng viet", "ten san pham", "ten sp", "ten hang", "product name"]],
  ["date", ["ngay ve hang", "ngay nhap kho", "ngay nhap", "ngay ve", "date"]],
  ["date2", ["ngay dat hang", "ngay dat"]],
  ["status", ["trang thai", "status"]],
  ["qty", ["so luong dat", "so luong nhap", "so luong", "sl", "qty", "quantity"]],
  ["cost", ["don gia (vnd)", "don gia vnd", "don gia", "gia von", "gia nhap (vnd)", "unit cost"]],
  ["total", ["tong thanh toan", "thanh tien", "tong tien", "total", "amount"]],
  ["sup", ["nha cung cap", "ncc", "supplier"]],
];
export type Row = { code: string; name: string | null; name_en: string | null; purchase_date: string; qty: number | null; unit_cost: number; currency: string; unit_cost_vnd: number; supplier: string | null };

export function readRows(grid: string[][], status = "da ve") {
  const h = grid.findIndex((r) => r.filter((c) => String(c).trim() && !/^[\d.,\s-]+$/.test(String(c))).length >= 3);
  if (h < 0) return { error: "Không tìm thấy dòng tiêu đề trong file.", ok: [] as Row[], bad: 0, skipped: 0 };
  const H = grid[h].map(norm), used = new Set<number>(), c: Record<string, number> = {};
  for (const [id, keys] of GUESS) {
    let f = -1;
    for (const k of keys) { f = H.findIndex((x, j) => !used.has(j) && x === k); if (f >= 0) break; }
    if (f < 0) for (const k of keys) { f = H.findIndex((x, j) => !used.has(j) && x.includes(k)); if (f >= 0) break; }
    c[id] = f; if (f >= 0) used.add(f);
  }
  if (c.code < 0 && c.nameEn < 0) return { error: "File chưa có cột Mã sản phẩm hoặc Tên sản phẩm tiếng Anh.", ok: [], bad: 0, skipped: 0 };
  if (c.cost < 0 && c.total < 0) return { error: "File chưa có cột Đơn giá (VND) hoặc Tổng thanh toán.", ok: [], bad: 0, skipped: 0 };
  const g = (r: string[], k: string) => c[k] >= 0 ? String(r[c[k]] ?? "").trim() : "";
  const ok: Row[] = []; let bad = 0, skipped = 0;
  for (const r of grid.slice(h + 1)) {
    if (!r.some((x) => String(x).trim())) continue;
    const code = g(r, "code") || g(r, "nameEn");
    if (!code) continue;                                   // dòng trống / dòng tổng
    if (status && c.status >= 0 && !norm(g(r, "status")).includes(status)) { skipped++; continue; }
    const date = parseDate(g(r, "date")) || parseDate(g(r, "date2"));
    const qty = parseNum(g(r, "qty"));
    let cost = parseNum(g(r, "cost"));
    if (!(cost > 0) && qty > 0) cost = parseNum(g(r, "total")) / qty;
    if (!date || !(cost > 0)) { bad++; continue; }
    const uc = Math.round(cost * 10000) / 10000;
    ok.push({ code, name: g(r, "name") || null, name_en: g(r, "nameEn") || null, purchase_date: date, qty: qty > 0 ? qty : null,
      unit_cost: uc, currency: "VND", unit_cost_vnd: Math.round(cost * 100) / 100, supplier: g(r, "sup") || null });
  }
  return { error: "", ok, bad, skipped };
}

// Link Google Sheet → link tải CSV của đúng tab (gid). Trả null nếu không phải link Google Sheet.
export function csvUrl(link: string): string | null {
  const id = (String(link).match(/\/spreadsheets\/d\/([A-Za-z0-9_-]{20,})/) || [])[1];
  if (!id) return null;
  const gid = (String(link).match(/[#?&]gid=(\d+)/) || [])[1];
  return `https://docs.google.com/spreadsheets/d/${id}/export?format=csv${gid ? "&gid=" + gid : ""}`;
}
const semKey = (code: string, d: string, v: number) => `${code.trim().toLowerCase()}|${d}|${Math.round(+v)}`;
async function sha1(s: string) {
  const b = await crypto.subtle.digest("SHA-1", new TextEncoder().encode(s));
  return Array.from(new Uint8Array(b), (x) => x.toString(16).padStart(2, "0")).join("");
}

Deno.serve(async (req) => withCors(req, await handle(req)));

async function handle(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Chỉ nhận POST" }, 405);
  const sb = adminClient();
  let body: Record<string, any> = {};
  try { body = await req.json(); } catch { /* body rỗng */ }
  const cronSecret = req.headers.get("x-cron-secret") || "";
  let who = "Tự động (mỗi giờ)";
  if (cronSecret) {
    const { data: ok } = await sb.rpc("internal_check_cron_secret", { p_secret: cronSecret });
    if (!ok) return json({ error: "Sai mã cron" }, 401);
    body.action = "sync";
  } else {
    const caller = await getCaller(req, sb);
    if (!caller) return json({ error: "Chưa đăng nhập" }, 401);
    if (!ROLES.includes(caller.role || "")) return json({ error: "Chỉ admin hoặc kế toán được dùng chức năng này" }, 403);
    const { data: p } = await sb.from("profiles").select("full_name,email").eq("id", caller.id).maybeSingle();
    who = p?.full_name || p?.email || caller.email;
  }
  const { data: st } = await sb.from("app_settings").select("value").eq("key", KEY).maybeSingle();
  const cfg: Record<string, any> = (st?.value as any) || {};
  const put = async (v: Record<string, any>) => { await sb.from("app_settings").upsert({ key: KEY, value: v, updated_at: new Date().toISOString() }); };
  const action = body.action || "get";

  if (action === "get") return json({ url: cfg.url || "", on: !!cfg.url && cfg.on !== false, last: cfg.last || null });
  if (action === "off") { await put({ ...cfg, on: false }); return json({ ok: true }); }
  if (action === "save") {
    const url = String(body.url || "").trim();
    if (!csvUrl(url)) return json({ error: "Link chưa đúng. Dán link Google Sheet dạng https://docs.google.com/spreadsheets/d/…/edit#gid=… (mở đúng tab cần lấy rồi chép link trên thanh địa chỉ)." }, 400);
    cfg.url = url; cfg.on = true; await put(cfg);
  } else if (action !== "sync") return json({ error: "Action không hỗ trợ" }, 400);
  if (!cfg.url || cfg.on === false) return json({ ok: true, skipped: "Chưa bật tự cập nhật" });

  const t0 = Date.now();
  const last: Record<string, any> = { at: new Date().toISOString(), by: who };
  const done = async (status = 200) => { cfg.last = last; await put(cfg); return json({ url: cfg.url, on: true, last }, status); };
  try {
    // 1) Tải CSV của tab.
    const r = await fetch(csvUrl(cfg.url)!, { redirect: "follow", headers: { "User-Agent": "Mozilla/5.0 (compatible; RosanOperation/1.0)" } });
    const text = await r.text();
    if (!r.ok || /<html/i.test(text.slice(0, 500))) {
      last.error = r.status === 404 ? "Không tìm thấy file / tab (link sai hoặc tab đã bị xoá)."
        : "Chưa đọc được file: file chưa chia sẻ “Bất kỳ ai có đường liên kết đều xem được”. Mở file → Chia sẻ → Quyền truy cập chung → chọn “Bất kỳ ai có đường liên kết”, vai trò Người xem.";
      return done();
    }
    // 2) Đọc dòng.
    const res = readRows(parseCsv(text));
    if (res.error) { last.error = res.error; return done(); }
    last.read = res.ok.length; last.bad = res.bad; last.skipped = res.skipped;
    // 3) So với bảng purchases.
    const have: any[] = [];
    for (let i = 0; ; i += 1000) {
      const { data, error } = await sb.from("purchases").select("id,code,name_en,purchase_date,unit_cost_vnd,row_hash,note").order("id").range(i, i + 999);
      if (error) throw error;
      have.push(...(data || [])); if (!data || data.length < 1000) break;
    }
    const manual = new Set(have.filter((x) => x.note !== AUTO).map((x) => semKey(x.code, x.purchase_date, x.unit_cost_vnd)));
    const auto = new Map(have.filter((x) => x.note === AUTO).map((x) => [x.row_hash, x.id]));
    const byId = new Map(have.map((x) => [x.id, x]));
    const want = new Map<string, any>(), seen = new Map<string, number>();
    for (const x of res.ok) {
      const k = semKey(x.code, x.purchase_date, x.unit_cost_vnd);
      if (manual.has(k)) continue;                          // đã có từ lần tải file tay
      const base = [k, x.qty ?? "", x.supplier ?? ""].join("|"), n = (seen.get(base) || 0) + 1; seen.set(base, n);
      const h = "gs:" + await sha1(base + "#" + n);
      want.set(h, { ...x, row_hash: h, note: AUTO });
    }
    const add = [...want.values()].filter((x) => !auto.has(x.row_hash));
    const del = [...auto.entries()].filter(([h]) => !want.has(h)).map(([, id]) => id);
    // Lần nhập mới nhất ghi trước (cuối file thường là hàng mới về).
    add.sort((a, b) => (a.purchase_date < b.purchase_date ? 1 : a.purchase_date > b.purchase_date ? -1 : 0));
    const isTimeout = (e: any) => /timeout|canceling statement|57014/i.test(String(e?.message || e?.code || e));
    const noFn = (e: any) => /PGRST202|could not find the function|does not exist/i.test(String(e?.message || "") + " " + String(e?.code || ""));
    // Ghi từng nhóm; nhóm nào quá giờ thì chia đôi rồi thử lại; hết giờ thì dừng, lần sau (mỗi giờ) làm tiếp.
    const write = async <T>(items: T[], first: number, run: (part: T[]) => Promise<any>, until = 100_000) => {
      let i = 0, size = first, failed = 0;
      while (i < items.length && Date.now() - t0 < until) {
        const part = items.slice(i, i + size);
        const { error } = await run(part);
        if (!error) { i += part.length; if (size < first) size = Math.min(first, size * 2); continue; }
        if (!isTimeout(error)) throw error;
        if (size > 1) { size = Math.max(1, Math.floor(size / 2)); continue; }
        failed++; i++;                                      // 1 dòng vẫn quá giờ: bỏ qua lần này, lần sau thử lại
      }
      return { done: i - failed, left: items.length - i, failed };
    };
    // Cách nhanh (cần chạy SQL 20261220000000_cost_sheet_fast.sql): ghi không đánh dấu đơn, đánh dấu sau theo từng nhóm mã.
    let d1 = { done: 0, left: del.length, failed: 0 }, a1 = { done: 0, left: add.length, failed: 0 }, fast = true;
    const probe = await sb.rpc("cost_sheet_apply", { p_add: [], p_del: [] });
    if (probe.error && noFn(probe.error)) fast = false;
    else if (probe.error) throw probe.error;
    const pend: [string, string][] = Array.isArray(cfg.mark) ? cfg.mark : [];
    if (fast) {
      d1 = await write(del, 500, (part) => sb.rpc("cost_sheet_apply", { p_add: [], p_del: part }));
      if (!d1.left) a1 = await write(add, 300, (part) => sb.rpc("cost_sheet_apply", { p_add: part, p_del: [] }));
      for (const id of del.slice(0, d1.done)) { const x = byId.get(id); if (x) pend.push([x.code || "", x.name_en || ""]); }
      for (const x of add.slice(0, a1.done + a1.failed)) pend.push([x.code || "", x.name_en || ""]);
      cfg.mark = pend;                                      // lưu ngay, lỡ bước sau lỗi thì lần sau vẫn đánh dấu
    } else {
      d1 = await write(del, 50, (part) => sb.from("purchases").delete().in("id", part));
      if (!d1.left) a1 = await write(add, 50, (part) => sb.from("purchases").upsert(part, { onConflict: "row_hash", ignoreDuplicates: true }));
    }
    last.added = a1.done; last.removed = d1.done; last.kept = want.size - add.length; last.same_as_manual = res.ok.length - want.size;
    last.write_left = d1.left + a1.left + d1.failed + a1.failed;
    last.fast = fast;
    // Đánh dấu tính lại giá vốn các đơn có sản phẩm vừa đổi giá nhập (từng nhóm mã nhỏ).
    if (pend.length) {
      const seenK = new Set<string>(), uniq = pend.filter(([c, n]) => { const k = c.toLowerCase() + "|" + n.toLowerCase(); if (seenK.has(k)) return false; seenK.add(k); return true; });
      const m1 = await write(uniq, 20, (part) => sb.rpc("mark_orders_by_products",
        { p_codes: part.map((x) => x[0]).filter(Boolean), p_names: part.map((x) => x[1]).filter(Boolean), p_pos_keys: [] }), 115_000);
      cfg.mark = uniq.slice(m1.done + m1.failed);   // phần chưa kịp đánh dấu: lần sau làm tiếp
      last.mark_left = cfg.mark.length;
    } else cfg.mark = [];
    // 4) Tính lại giá vốn các đơn (như khi tải file tay), tối đa ~90 giây; phần còn lại lần sau làm tiếp.
    let rc = 0, remaining = 0;
    while (Date.now() - t0 < 125_000) {
      const { data, error } = await sb.rpc("recompute_batch", { p_limit: 2000 });
      if (error) break;
      const x = data && data[0]; if (!x) break;
      rc += Number(x.done) || 0; remaining = Number(x.remaining) || 0;
      if (!remaining) break;
    }
    last.recomputed = rc; last.recompute_left = remaining;
  } catch (e) {
    last.error = "Lỗi khi ghi dữ liệu: " + String((e as Error).message || e).slice(0, 200);
  }
  return done();
}
