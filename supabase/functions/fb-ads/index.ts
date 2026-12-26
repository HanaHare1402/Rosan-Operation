// Lấy chi phí quảng cáo Facebook theo chiến dịch × ngày, rồi ghi vào chi phí ads kênh Facebook (fb_apply).
// Token đọc từ Edge Function Secrets: FB_ACCESS_TOKEN (System User, quyền ads_read). Không bao giờ trả token về trình duyệt.
//   action "sync"  (cron; admin, quản lý, kế toán): tìm các tài khoản quảng cáo token xem được, lấy chi phí
//                  `days` ngày gần nhất (mặc định 3, vì Facebook chốt số muộn) hoặc khoảng from–to (tối đa 92 ngày).
//   action "apply" (admin, quản lý, kế toán): ghi lại chi phí từ số đã lấy (sau khi gán tay chiến dịch), khoảng from–to.
import { adminClient, cors, getCaller, json, withCors } from "../_shared/common.ts";

const VER = Deno.env.get("FB_API_VERSION") || "v24.0";
const GRAPH = `https://graph.facebook.com/${VER}`;
const ROLES = ["admin", "quan_ly", "ke_toan"];
const TIME_BUDGET_MS = 100_000;

const iso = (d: Date) => d.toISOString().slice(0, 10);
const addDays = (s: string, n: number) => { const d = new Date(s + "T00:00:00Z"); d.setUTCDate(d.getUTCDate() + n); return iso(d); };

async function graph(url: string, token: string): Promise<any> {
  for (let attempt = 0; attempt < 4; attempt++) {
    let r: Response, text: string;
    // Facebook không trả lời trong 25 giây thì bỏ lượt gọi, tránh treo cả lần lấy mà không để lại lỗi.
    try { r = await fetch(url, { headers: { Authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(25_000) }); text = await r.text(); }
    catch (_) { if (attempt < 1) continue; throw new Error("Facebook không trả lời, lượt sau lấy lại."); }
    let body: any; try { body = JSON.parse(text); } catch { throw new Error(`Facebook trả về không phải JSON (HTTP ${r.status})`); }
    const e = body?.error;
    if (e) {
      // 4, 17, 32, 613, 80000–80014: giới hạn số lần gọi → chờ rồi thử lại.
      if ([4, 17, 32, 613].includes(e.code) || (e.code >= 80000 && e.code <= 80014)) { await new Promise((s) => setTimeout(s, 3000 * (attempt + 1))); continue; }
      if (e.code === 190) throw new Error("Token Facebook hết hạn hoặc sai. Tạo token mới cho System User của BM rồi dán lại (token chung: thay FB_ACCESS_TOKEN trong Supabase).");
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

type Tok = { id: string | null; name: string; token: string };

// Các token: token chung (FB_ACCESS_TOKEN, nếu có) + token từng BM (bảng fb_tokens, Vault). Chưa chạy SQL thì chỉ token chung.
async function tokens(sb: any): Promise<Tok[]> {
  const out: Tok[] = [];
  const env = Deno.env.get("FB_ACCESS_TOKEN") || "";
  if (env) out.push({ id: null, name: "Token chung", token: env });
  const { data, error } = await sb.rpc("internal_fb_tokens");
  if (!error) for (const t of data || []) if (t?.token) out.push({ id: String(t.id), name: String(t.name || ""), token: String(t.token) });
  return out;
}

async function sync(sb: any, toks: Tok[], from: string, to: string) {
  const deadline = Date.now() + TIME_BUDGET_MS;
  // 1) Mỗi token xem được tài khoản nào. Tài khoản nhiều BM cùng thấy: lấy bằng token đầu tiên thấy nó.
  const owner = new Map<string, { a: any; t: Tok }>(); const errors: string[] = []; let okTok = 0;
  for (const t of toks) {
    try {
      const accs = await all(`${GRAPH}/me/adaccounts?fields=id,name,currency,timezone_name,account_status&limit=200`, t.token, deadline);
      for (const a of accs) if (!owner.has(a.id)) owner.set(a.id, { a, t });
      okTok++;
      if (t.id) await sb.from("fb_tokens").update({ accounts: accs.length, last_ok_at: new Date().toISOString(), last_error: accs.length ? null : "Token không xem được tài khoản quảng cáo nào: gán tài khoản cho System User của BM (quyền xem hiệu quả)." }).eq("id", t.id);
    } catch (e) {
      const m = (e as Error).message || String(e); errors.push(`${t.name}: ${m}`);
      if (t.id) await sb.from("fb_tokens").update({ last_error: m.slice(0, 500) }).eq("id", t.id);
    }
  }
  if (!owner.size) throw new Error(errors.length ? `Không token nào lấy được tài khoản quảng cáo - ${errors.slice(0, 3).join("; ")}` : "Token không xem được tài khoản quảng cáo nào. Gán tài khoản cho System User (quyền xem hiệu quả) rồi tạo lại token.");
  const list = [...owner.values()];
  await sb.from("fb_ad_accounts").upsert(list.map(({ a, t }) => ({ id: a.id, name: a.name, currency: a.currency, timezone: a.timezone_name, status: a.account_status, token_id: t.id, updated_at: new Date().toISOString() })));
  const { data: meta } = await sb.from("fb_ad_accounts").select("id,active,last_synced_at");
  const skip = new Set((meta || []).filter((x: any) => x.active === false).map((x: any) => x.id));
  const last = new Map((meta || []).map((x: any) => [x.id, x.last_synced_at || ""]));
  // Lâu chưa lấy nhất làm trước: lượt này không kịp thì lượt sau lấy tiếp, không bỏ sót.
  list.sort((x, y) => String(last.get(x.a.id) || "").localeCompare(String(last.get(y.a.id) || "")));
  let rows = 0, done = 0, left = 0;
  // 2) Chi phí từng tài khoản, mỗi lần 4 tài khoản song song.
  const one = async ({ a, t }: { a: any; t: Tok }) => {
    if (skip.has(a.id)) return;
    if (Date.now() > deadline - 15_000) { left++; return; }   // để dành thời gian cho bước ghi vào chi phí
    try {
      const tr = encodeURIComponent(JSON.stringify({ since: from, until: to }));
      const ins = await all(`${GRAPH}/${a.id}/insights?level=campaign&fields=campaign_id,campaign_name,spend,account_currency,date_start&time_range=${tr}&time_increment=1&limit=500`, t.token, deadline);
      const data = ins.filter((x) => x.campaign_id && x.date_start).map((x) => ({
        campaign_id: String(x.campaign_id), day: x.date_start, account_id: a.id, campaign_name: x.campaign_name || "",
        spend: +x.spend || 0, currency: (x.account_currency || a.currency || "USD").toUpperCase(), fetched_at: new Date().toISOString(),
      }));
      const del = await sb.from("fb_campaign_spend").delete().eq("account_id", a.id).gte("day", from).lte("day", to);
      if (del.error) throw del.error;
      for (let i = 0; i < data.length; i += 500) { const r = await sb.from("fb_campaign_spend").upsert(data.slice(i, i + 500)); if (r.error) throw r.error; }
      rows += data.length; done++;
      await sb.from("fb_ad_accounts").update({ last_synced_at: new Date().toISOString(), last_error: null }).eq("id", a.id);
    } catch (e) {
      const m = (e as Error).message || String(e); errors.push(`${a.name || a.id}: ${m}`);
      await sb.from("fb_ad_accounts").update({ last_error: m.slice(0, 500) }).eq("id", a.id);
    }
  };
  const queue = [...list];
  await Promise.all(Array.from({ length: 4 }, async () => { while (queue.length) await one(queue.shift()!); }));
  if (left) errors.push(`còn ${left} tài khoản chưa kịp lấy trong lượt này, lượt sau (hoặc bấm Lấy ngay) lấy tiếp`);
  return { accounts: owner.size, tokens: toks.length, tokens_ok: okTok, done, rows, errors };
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
  // Lịch tự chạy: nếu các lượt trước hụt thì lấy bù từ trước lần thành công gần nhất 2 ngày (tối đa 31 ngày), không để trống ngày nào.
  if (cronSecret && !body.from) {
    const { data: s0 } = await sb.from("fb_sync_state").select("last_ok_at").eq("id", 1).maybeSingle();
    if (s0?.last_ok_at) {
      const back = addDays(iso(new Date(Date.parse(s0.last_ok_at) + 7 * 3600_000)), -2), max = addDays(today, -30);
      if (back < from) from = back < max ? max : back;
    }
  }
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
      const toks = await tokens(sb);
      if (!toks.length) return json({ error: "Chưa có token Facebook: admin thêm token của BM ở Chi phí ads → khung Facebook (hoặc FB_ACCESS_TOKEN ở Supabase → Edge Functions → Secrets)." }, 400);
      await sb.from("fb_sync_state").update({ last_run_at: new Date().toISOString(), range_from: from, range_to: to }).eq("id", 1);
      let res;
      try { res = await sync(sb, toks, from, to); }
      catch (e) { await sb.from("fb_sync_state").update({ message: (e as Error).message }).eq("id", 1); throw e; }
      const { data: ap, error } = await applyChunks(sb, from, to);
      if (error) {
        const m = `Đã lấy ${res.rows} dòng từ Facebook nhưng chưa ghi được vào chi phí: ${error.message}`;
        await sb.from("fb_sync_state").update({ message: m, accounts: res.accounts, rows: res.rows }).eq("id", 1);
        throw new Error(/statement timeout/i.test(error.message) ? `Đã lấy ${res.rows} dòng từ Facebook nhưng ghi vào chi phí bị quá giờ. Admin chạy file SQL 20261212010000_fb_resolve_fast.sql rồi bấm Lấy ngay lại.` : m);
      }
      const msg = res.errors.length ? `Chưa lấy được hết (${res.errors.length}): ${res.errors.slice(0, 3).join("; ")}` : null;
      await sb.from("fb_sync_state").update({ last_ok_at: new Date().toISOString(), message: msg, accounts: res.accounts, rows: res.rows }).eq("id", 1);
      return json({ ok: true, from, to, ...res, ...ap });
    }
    return json({ error: "Thiếu action (sync / apply)" }, 400);
  } catch (e) {
    return json({ error: (e as Error).message || String(e) }, 500);
  }
}
