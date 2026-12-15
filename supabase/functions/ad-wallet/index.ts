// Nhận số dư ví quảng cáo do agency gửi sang (VD Bot RBP, mỗi giờ một lần) rồi ghi vào web.
// Agency gọi: POST https://<project>.supabase.co/functions/v1/ad-wallet
//   Mã bí mật: header "x-api-key: <mã>" (hoặc ?key=<mã> trên địa chỉ). Mã xem ở web: Dòng tiền → Quỹ / tài khoản → Ví quảng cáo.
//   Nội dung, một trong hai kiểu:
//     JSON: { "balance": 3989.64, "day_spend": 12032.28, "time": "2026-12-15T09:02:00+07:00" }
//           (nhận cả tên so_du / tong_chi_ngay / spend / at / timestamp; số dạng chữ "3.989,64" cũng được)
//     Chữ: đúng nội dung tin nhắn Telegram, VD "Số Dư: 3.989,64\nTổng Chi Ngày: 12.032,28"
//          (JSON { "text": "..." } hoặc gửi thẳng dạng text/plain). Không có thời điểm thì lấy lúc nhận.
//   Thêm "wallet": "<mã ví>" nếu có nhiều ví (mặc định "rbp").
import { adminClient, json } from "../_shared/common.ts";

// "3.989,64" → 3989.64 · "12.749,8" → 12749.8 · "3989.64" → 3989.64 · 3989.64 → 3989.64
export function vn(v: unknown): number | null {
  if (v == null || v === "") return null;
  if (typeof v === "number") return Number.isFinite(v) ? v : null;
  let s = String(v).replace(/[^\d.,-]/g, "");
  if (!s) return null;
  if (s.includes(",")) s = s.replace(/\./g, "").replace(",", ".");          // kiểu Việt: chấm ngăn nghìn, phẩy thập phân
  else if (/^-?\d{1,3}(\.\d{3})+$/.test(s)) s = s.replace(/\./g, "");       // "3.989" = 3989
  const n = Number(s);
  return Number.isFinite(n) ? n : null;
}

// Đọc từ nội dung tin nhắn: "Số Dư: 3.989,64" và "Tổng Chi Ngày: 12.032,28".
export function fromText(t: string): { balance: number | null; spend: number | null } {
  const norm = t.normalize("NFC");
  const pick = (re: RegExp) => { const m = norm.match(re); return m ? vn(m[1]) : null; };
  return {
    balance: pick(/s[ốo]\s*d[ưu][^:\d-]*[:：]?\s*(-?[\d.,]+)/i),
    spend: pick(/t[ổo]ng\s*chi[^:\d-]*[:：]?\s*(-?[\d.,]+)/i),
  };
}

export function parseTime(v: unknown): Date {
  if (v == null || v === "") return new Date();
  if (typeof v === "number") return new Date(v < 1e12 ? v * 1000 : v);
  const s = String(v).trim();
  if (/^\d+$/.test(s)) { const n = +s; return new Date(n < 1e12 ? n * 1000 : n); }
  // Không ghi múi giờ thì hiểu là giờ Việt Nam.
  const d = new Date(/[zZ]|[+-]\d\d:?\d\d$/.test(s) ? s : s.replace(" ", "T") + "+07:00");
  return isNaN(+d) ? new Date() : d;
}

export function readBody(body: any, rawText: string) {
  const b = body && typeof body === "object" ? body : {};
  const text = typeof b.text === "string" ? b.text : typeof b.message === "string" ? b.message : !body ? rawText : "";
  const t = text ? fromText(text) : { balance: null, spend: null };
  const balance = vn(b.balance ?? b.so_du ?? b.soDu) ?? t.balance;
  const spend = vn(b.day_spend ?? b.spend ?? b.tong_chi_ngay ?? b.tongChiNgay ?? b.daily_spend) ?? t.spend;
  const at = parseTime(b.time ?? b.at ?? b.timestamp ?? b.date);
  // Làm tròn tới phút: agency gửi lại cùng tin thì không thành hai lần báo.
  at.setUTCSeconds(0, 0);
  return { wallet: String(b.wallet || "rbp").trim().toLowerCase(), balance, spend, at, raw: text || JSON.stringify(b) };
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ ok: false, error: "Chỉ nhận POST" }, 405);
  const url = new URL(req.url);
  const key = req.headers.get("x-api-key") || url.searchParams.get("key") || "";
  const rawText = await req.text();
  let body: any = null;
  try { body = rawText ? JSON.parse(rawText) : null; } catch { body = null; }
  const x = readBody(body, rawText);
  if (x.balance == null && x.spend == null) return json({ ok: false, error: "Không đọc được số dư / tổng chi ngày trong nội dung gửi sang" }, 400);
  const sb = adminClient();
  const { data, error } = await sb.rpc("ad_wallet_ingest", { p_secret: key, p_wallet: x.wallet, p_at: x.at.toISOString(), p_balance: x.balance, p_spend: x.spend, p_raw: x.raw });
  if (error) return json({ ok: false, error: error.message }, 500);
  if (data?.error === "bad_key") return json({ ok: false, error: "Sai mã bí mật (x-api-key)" }, 401);
  if (data?.error === "no_wallet") return json({ ok: false, error: `Không có ví "${x.wallet}"` }, 404);
  return json({ ok: true, wallet: x.wallet, at: x.at.toISOString(), balance: x.balance, day_spend: x.spend });
});
