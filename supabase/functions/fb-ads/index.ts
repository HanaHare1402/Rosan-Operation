// Lấy chi phí quảng cáo Facebook theo chiến dịch × ngày, rồi ghi vào chi phí ads kênh Facebook (fb_apply).
// Token đọc từ Edge Function Secrets: FB_ACCESS_TOKEN (System User, quyền ads_read). Không bao giờ trả token về trình duyệt.
//   action "sync"  (cron; admin, quản lý, kế toán): tìm các tài khoản quảng cáo token xem được, lấy chi phí
//                  `days` ngày gần nhất (mặc định 3, vì Facebook chốt số muộn) hoặc khoảng from–to (tối đa 92 ngày).
//   action "apply" (admin, quản lý, kế toán): ghi lại chi phí từ số đã lấy (sau khi gán tay chiến dịch), khoảng from–to.
import { adminClient, cors, getCaller, json, withCors } from "../_shared/common.ts";

const VER = Deno.env.get("FB_API_VERSION") || "v24.0";
const GRAPH = `https://graph.facebook.com/${VER}`;
const ROLES = ["admin", "quan_ly", "ke_toan"];
const TIME_BUDGET_MS = 110_000;

const iso = (d: Date) => d.toISOString().slice(0, 10);
const addDays = (s: string, n: number) => { const d = new Date(s + "T00:00:00Z"); d.setUTCDate(d.getUTCDate() + n); return iso(d); };

async function graph(url: string, token: string): Promise<any> {
  for (let attempt = 0; attempt < 4; attempt++) {
    const r = await fetch(url, { headers: { Authorization: `Bearer ${token}` } });
    const text = await r.text();
    let body: any; try { body = JSON.parse(text); } catch { throw new Error(`Facebook trả về không phải JSON (HTTP ${r.status})`); }
    const e = body?.error;
    if (e) {
      // 4, 17, 32, 613, 80000–80014: giới hạn số lần gọi → chờ rồi thử lại.
      if ([4, 17, 32, 613].includes(e.code) || (e.code >= 80000 && e.code <= 80014)) { await new Promise((s) => setTimeout(s, 3000 * (attempt + 1))); continue; }
      if (e.code === 190) throw new Error("Token Facebook hết hạn hoặc sai. Tạo token mới cho System User rồi thay FB_ACCESS_TOKEN trong Supabase.");
      if (e.code === 10 || e.code === 200) throw new Error("Token chưa có quyền ads_read với tài khoản này. Gán tài khoản quảng cáo cho System User rồi tạo lại token.");
      throw new Error(`Facebook báo lỗi ${e.code}: ${e.message}`);
    }
    return body;
  }
  throw new Error("Facebook báo gọi quá nhiều lần, thử lại sau ít phút.");
}

async function all(url: string, token: string, deadline: number): Promise<any[]> {
  const out: any[] = [];
  let next: string | null = url;
  while (next) {
    if (Date.now() > deadline) throw new Error("Hết thời gian chờ, lấy lại với khoảng ngày ngắn hơn.");
    const b = await graph(next, token);
    out.push(...(b.data || []));
    next = b.paging?.next || null;
  }
  return out;
}

async function sync(sb: any, token: string, from: string, to: string) {
  const deadline = Date.now() + TIME_BUDGET_MS;
  const accs = await all(`${GRAPH}/me/adaccounts?fields=id,name,currency,timezone_name,account_status&limit=200`, token, deadline);
  if (!accs.length) throw new Error("Token không xem được tài khoản quảng cáo nào. Gán tài khoản cho System User (quyền xem hiệu quả) rồi tạo lại token.");
  await sb.from("fb_ad_accounts").upsert(accs.map((a) => ({ id: a.id, name: a.name, currency: a.currency, timezone: a.timezone_name, status: a.account_status, updated_at: new Date().toISOString() })));
  const { data: off } = await sb.from("fb_ad_accounts").select("id").eq("active", false);
  const skip = new Set((off || []).map((x: any) => x.id));
  let rows = 0; const errors: string[] = [];
  // Mỗi lần 4 tài khoản song song (nhiều tài khoản lấy tuần tự dễ quá thời gian chờ).
  const one = async (a: any) => {
    if (skip.has(a.id)) return;
    try {
      const tr = encodeURIComponent(JSON.stringify({ since: from, until: to }));
      const list = await all(`${GRAPH}/${a.id}/insights?level=campaign&fields=campaign_id,campaign_name,spend,account_currency,date_start&time_range=${tr}&time_increment=1&limit=500`, token, deadline);
      const data = list.filter((x) => x.campaign_id && x.date_start).map((x) => ({
        campaign_id: String(x.campaign_id), day: x.date_start, account_id: a.id, campaign_name: x.campaign_name || "",
        spend: +x.spend || 0, currency: (x.account_currency || a.currency || "USD").toUpperCase(), fetched_at: new Date().toISOString(),
      }));
      const del = await sb.from("fb_campaign_spend").delete().eq("account_id", a.id).gte("day", from).lte("day", to);
      if (del.error) throw del.error;
      for (let i = 0; i < data.length; i += 500) { const r = await sb.from("fb_campaign_spend").upsert(data.slice(i, i + 500)); if (r.error) throw r.error; }
      rows += data.length;
      await sb.from("fb_ad_accounts").update({ last_synced_at: new Date().toISOString(), last_error: null }).eq("id", a.id);
    } catch (e) {
      const m = (e as Error).message || String(e); errors.push(`${a.name || a.id}: ${m}`);
      await sb.from("fb_ad_accounts").update({ last_error: m.slice(0, 500) }).eq("id", a.id);
    }
  };
  const queue = [...accs];
  await Promise.all(Array.from({ length: 4 }, async () => { while (queue.length) await one(queue.shift()); }));
  return { accounts: accs.length, rows, errors };
}

// Ghi vào chi phí ads theo từng đợt 3 ngày (cả tháng một lần dễ quá thời gian chờ của database).
async function applyChunks(sb: any, from: string, to: string): Promise<{ data: any; error: any }> {
  const tot = { deleted: 0, inserted: 0, unmatched: 0 };
  for (let a = from; a <= to; a = addDays(a, 3)) {
    const b = addDays(a, 2) < to ? addDays(a, 2) : to;
    const { data, error } = await sb.rpc("fb_apply", { p_from: a, p_to: b });
    if (error) return { data: tot, error };
    tot.deleted += +data?.deleted || 0; tot.inserted += +data?.inserted || 0; tot.unmatched = Math.max(tot.unmatched, +data?.unmatched || 0);
  }
  return { data: tot, error: null };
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
    if (body.action !== "sync") return json({ error: "Lịch chỉ được gọi sync" }, 403);
  } else {
    const caller = await getCaller(req, sb);
    if (!caller) return json({ error: "Chưa đăng nhập" }, 401);
    if (!ROLES.includes(caller.role || "")) return json({ error: "Chỉ admin, quản lý hoặc kế toán" }, 403);
  }

  // Khoảng ngày: from–to (tối đa 92 ngày) hoặc `days` ngày gần nhất tính tới hôm nay (giờ Việt Nam).
  const today = iso(new Date(Date.now() + 7 * 3600_000));
  let from = typeof body.from === "string" ? body.from : "", to = typeof body.to === "string" ? body.to : "";
  if (!/^\d{4}-\d{2}-\d{2}$/.test(from) || !/^\d{4}-\d{2}-\d{2}$/.test(to)) { to = today; from = addDays(today, -Math.max(0, Math.min(30, +body.days || 3) - 1)); }
  if (to > today) to = today;
  if (from > to) return json({ error: "Ngày bắt đầu phải trước ngày kết thúc" }, 400);
  if ((Date.parse(to) - Date.parse(from)) / 864e5 > 92) return json({ error: "Mỗi lần lấy tối đa 92 ngày" }, 400);

  try {
    if (body.action === "apply") {
      const { data, error } = await applyChunks(sb, from, to);
      if (error) throw error;
      return json({ ok: true, from, to, ...data });
    }
    if (body.action === "sync") {
      const token = Deno.env.get("FB_ACCESS_TOKEN") || "";
      if (!token) return json({ error: "Chưa có token Facebook: thêm FB_ACCESS_TOKEN ở Supabase → Edge Functions → Secrets." }, 400);
      await sb.from("fb_sync_state").update({ last_run_at: new Date().toISOString(), range_from: from, range_to: to }).eq("id", 1);
      let res;
      try { res = await sync(sb, token, from, to); }
      catch (e) { await sb.from("fb_sync_state").update({ message: (e as Error).message }).eq("id", 1); throw e; }
      const { data: ap, error } = await applyChunks(sb, from, to);
      if (error) {
        const m = `Đã lấy ${res.rows} dòng từ Facebook nhưng chưa ghi được vào chi phí: ${error.message}`;
        await sb.from("fb_sync_state").update({ message: m, accounts: res.accounts, rows: res.rows }).eq("id", 1);
        throw new Error(/statement timeout/i.test(error.message) ? `Đã lấy ${res.rows} dòng từ Facebook nhưng ghi vào chi phí bị quá giờ. Admin chạy file SQL 20261212010000_fb_resolve_fast.sql rồi bấm Lấy ngay lại.` : m);
      }
      const msg = res.errors.length ? `Lỗi ${res.errors.length} tài khoản: ${res.errors.slice(0, 3).join("; ")}` : null;
      await sb.from("fb_sync_state").update({ last_ok_at: new Date().toISOString(), message: msg, accounts: res.accounts, rows: res.rows }).eq("id", 1);
      return json({ ok: true, from, to, ...res, ...ap });
    }
    return json({ error: "Thiếu action (sync / apply)" }, 400);
  } catch (e) {
    return json({ error: (e as Error).message || String(e) }, 500);
  }
}
