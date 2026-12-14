// Lấy tỷ giá BÁN của Vietcombank (USD, CNY, THB — các loại tiền đang bật trên trang Tỷ giá mà Vietcombank có niêm yết)
// rồi ghi vào fx_daily với người nhập "Tự động – Vietcombank".
//   - Ngày kế toán đã nhập tay thì giữ nguyên số của kế toán, không ghi đè.
//   - Tháng đã chốt thì bỏ qua.
//   - Thứ 7, chủ nhật, ngày lễ: Vietcombank trả tỷ giá đang hiệu lực (của ngày làm việc gần nhất) nên vẫn có số.
// Gọi bởi: lịch pg_cron (header x-cron-secret) hoặc admin / kế toán trên trang Tỷ giá.
// Body: { action: "sync", days?: 3 } hoặc { action: "sync", from: "YYYY-MM-DD", to: "YYYY-MM-DD" } (tối đa 62 ngày).
import { adminClient, cors, getCaller, json, withCors } from "../_shared/common.ts";

const AUTO = "Tự động – Vietcombank";
const ROLES = ["admin", "ke_toan"];
const iso = (d: Date) => d.toISOString().slice(0, 10);
const addDays = (s: string, n: number) => { const d = new Date(s + "T00:00:00Z"); d.setUTCDate(d.getUTCDate() + n); return iso(d); };

// "26,238.00" / "26238" / 26238 → 26238. Vietcombank dùng dấu phẩy ngăn nghìn, dấu chấm thập phân.
export function vnum(v: unknown): number | null {
  if (v == null) return null;
  if (typeof v === "number") return v > 0 ? v : null;
  const s = String(v).trim().replace(/,/g, "");
  if (!s || s === "-") return null;
  const n = Number(s);
  return Number.isFinite(n) && n > 0 ? n : null;
}

// Đọc JSON của https://www.vietcombank.com.vn/api/exchangerates?date=YYYY-MM-DD → { USD: 26238, ... } (giá Bán).
export function parseJson(body: any): Record<string, number> {
  const list = Array.isArray(body) ? body : body?.Data || body?.data || [];
  const out: Record<string, number> = {};
  for (const x of list) {
    const code = String(x.currencyCode || x.CurrencyCode || x.code || "").trim().toUpperCase();
    const sell = vnum(x.sell ?? x.Sell ?? x.sellRate);
    if (/^[A-Z]{3}$/.test(code) && sell) out[code] = sell;
  }
  return out;
}

// Đọc XML cũ https://portal.vietcombank.com.vn/Usercontrols/TVPortal.TyGia/pXML.aspx (chỉ có tỷ giá hôm nay).
export function parseXml(xml: string): Record<string, number> {
  const out: Record<string, number> = {};
  for (const m of xml.matchAll(/<Exrate\b([^>]*)\/?>/gi)) {
    const attr = (k: string) => (m[1].match(new RegExp(`\\b${k}="([^"]*)"`, "i")) || [])[1];
    const code = (attr("CurrencyCode") || "").trim().toUpperCase(), sell = vnum(attr("Sell"));
    if (/^[A-Z]{3}$/.test(code) && sell) out[code] = sell;
  }
  return out;
}

const UA = { "User-Agent": "Mozilla/5.0 (compatible; RosanOperation/1.0)", "Accept": "application/json, text/xml, */*" };
async function fetchDay(day: string, today: string): Promise<Record<string, number>> {
  let err = "";
  try {
    const r = await fetch(`https://www.vietcombank.com.vn/api/exchangerates?date=${day}`, { headers: UA });
    if (r.ok) { const rates = parseJson(await r.json()); if (Object.keys(rates).length) return rates; err = "không có số"; }
    else err = `HTTP ${r.status}`;
  } catch (e) { err = (e as Error).message; }
  if (day === today) {          // dự phòng: bản XML cũ, chỉ cho ngày hôm nay
    try {
      const r = await fetch("https://portal.vietcombank.com.vn/Usercontrols/TVPortal.TyGia/pXML.aspx", { headers: UA });
      if (r.ok) { const rates = parseXml(await r.text()); if (Object.keys(rates).length) return rates; }
    } catch (_) { /* bỏ qua, báo lỗi chung bên dưới */ }
  }
  throw new Error(`Không lấy được tỷ giá Vietcombank ngày ${day} (${err}).`);
}

Deno.serve(async (req) => withCors(req, await handle(req)));

async function handle(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Chỉ nhận POST" }, 405);
  const sb = adminClient();
  let body: Record<string, any> = {};
  try { body = await req.json(); } catch { /* body rỗng */ }
  const cronSecret = req.headers.get("x-cron-secret") || "";
  if (cronSecret) {
    const { data: ok } = await sb.rpc("internal_check_cron_secret", { p_secret: cronSecret });
    if (!ok) return json({ error: "Sai mã cron" }, 401);
  } else {
    const caller = await getCaller(req, sb);
    if (!caller) return json({ error: "Chưa đăng nhập" }, 401);
    if (!ROLES.includes(caller.role || "")) return json({ error: "Chỉ admin hoặc kế toán được lấy tỷ giá" }, 403);
  }
  if ((body.action || "sync") !== "sync") return json({ error: "Chỉ hỗ trợ action sync" }, 400);

  const today = iso(new Date(Date.now() + 7 * 3600_000));   // giờ Việt Nam
  const re = /^\d{4}-\d{2}-\d{2}$/;
  let from: string, to: string;
  if (re.test(body.from || "") && re.test(body.to || "")) { from = body.from; to = body.to < today ? body.to : today; }
  else { const n = Math.min(Math.max(Math.round(+body.days || 3), 1), 31); to = today; from = addDays(today, -(n - 1)); }
  if (from > to) return json({ error: "Khoảng ngày chưa đúng" }, 400);
  if ((Date.parse(to) - Date.parse(from)) / 864e5 > 62) return json({ error: "Mỗi lần lấy tối đa 62 ngày" }, 400);

  const { data: curs, error: ce } = await sb.from("fx_currencies").select("code").eq("active", true);
  if (ce) return json({ error: ce.message }, 500);
  const want = (curs || []).map((c: any) => c.code).filter((c: string) => c !== "VND");
  const [{ data: have }, { data: closed }] = await Promise.all([
    sb.from("fx_daily").select("day,currency,updated_by_name").gte("day", from).lte("day", to),
    sb.from("fx_month_close").select("month,currency").gte("month", from.slice(0, 8) + "01").lte("month", to),
  ]);
  const manual = new Set((have || []).filter((x: any) => x.updated_by_name !== AUTO).map((x: any) => `${x.day}|${x.currency}`));
  const lock = new Set((closed || []).map((x: any) => `${String(x.month).slice(0, 7)}|${x.currency}`));

  const rows: any[] = [], errors: string[] = [], missing = new Set<string>();
  let kept = 0;
  for (let d = from; d <= to; d = addDays(d, 1)) {
    let rates: Record<string, number>;
    try { rates = await fetchDay(d, today); } catch (e) { errors.push((e as Error).message); continue; }
    for (const c of want) {
      if (lock.has(`${d.slice(0, 7)}|${c}`)) continue;
      if (manual.has(`${d}|${c}`)) { kept++; continue; }
      if (!rates[c]) { missing.add(c); continue; }
      rows.push({ day: d, currency: c, rate: rates[c], note: "Tỷ giá bán Vietcombank", updated_by_name: AUTO });
    }
  }
  if (rows.length) {
    const { error } = await sb.from("fx_daily").upsert(rows, { onConflict: "day,currency" });
    if (error) return json({ error: error.message, errors }, 500);
  }
  return json({ from, to, saved: rows.length, kept_manual: kept, not_listed: [...missing], errors });
}
