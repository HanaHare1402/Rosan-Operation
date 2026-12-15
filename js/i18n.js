// Ngôn ngữ giao diện: Tiếng Việt (mặc định) hoặc English.
// Cách làm: các trang vẫn viết bằng tiếng Việt; khi chọn English, file này dịch chữ ngay khi trang hiện ra
// (chữ trong trang, ô nhập gợi ý, chú thích khi rê chuột, hộp xác nhận), theo từ điển js/i18n-en.js.
//   - Câu có số / tên ở giữa ("Đã chọn 2 sản phẩm") khớp theo mẫu "Đã chọn {0} sản phẩm".
//   - Câu không có trong từ điển: dịch các cụm từ quen thuộc bên trong, phần còn lại giữ tiếng Việt.
//   - Phần tử có class "notranslate" hoặc thuộc tính translate="no" thì giữ nguyên (VD tên sản phẩm, dữ liệu).
// Đặt thẻ <script src="js/i18n.js"> ở đầu <head> mọi trang. Đổi ngôn ngữ: I18N.set("en" | "vi").
(function () {
  const KEY = "rosan_lang";
  let lang = "vi";
  try { lang = localStorage.getItem(KEY) === "en" ? "en" : "vi"; } catch (e) {}
  const I18N = window.I18N = {
    lang,
    set(l) { try { localStorage.setItem(KEY, l === "en" ? "en" : "vi"); } catch (e) {} location.reload(); },
    t: (s) => s,
  };
  if (lang !== "en") return;
  document.documentElement.lang = "en";
  // Từ điển nạp ngay sau file này (đồng bộ, trước khi trang hiện) rồi gọi I18N._start().
  const me = document.currentScript, v = me && me.src.includes("?") ? me.src.slice(me.src.indexOf("?")) : "";
  document.write('<script src="js/i18n-en.js' + v + '"><\/script>');

  const VI = /[àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđÀÁẠẢÃÂẦẤẬẨẪĂẰẮẶẲẴÈÉẸẺẼÊỀẾỆỂỄÌÍỊỈĨÒÓỌỎÕÔỒỐỘỔỖƠỜỚỢỞỠÙÚỤỦŨƯỪỨỰỬỮỲÝỴỶỸĐ]/;
  const PH = /\{\d+\}/g;
  const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  let EX = null, TPL = [], PHR = null, PMAP = null;
  const cache = new Map();

  function build(dict) {
    EX = new Map(); TPL = []; const phr = [];
    for (const [k, v] of Object.entries(dict)) {
      if (!v) continue;
      if (/\{\d+\}/.test(k)) {
        const lits = k.split(PH), lit = lits.map((x) => x.trim()).sort((a, b) => b.length - a.length)[0] || "";
        if (lits.join("").replace(/[\s\p{P}]/gu, "").length < 2) continue;      // mẫu toàn chỗ trống: bỏ
        try { TPL.push({ re: new RegExp("^" + lits.map(esc).join("([\\s\\S]+?)") + "$"), v, lit, len: lits.join("").length }); } catch (e) {}
      } else {
        EX.set(k, v);
        if (k.includes(" ") && k.length >= 4 && k.length <= 80) phr.push(k);
      }
    }
    TPL.sort((a, b) => b.len - a.len);
    phr.sort((a, b) => b.length - a.length);
    PMAP = new Map(phr.map((k) => [k, EX.get(k)]));
    try { PHR = phr.length ? new RegExp("(?<![\\p{L}\\p{N}])(?:" + phr.map(esc).join("|") + ")(?![\\p{L}\\p{N}])", "gu") : null; } catch (e) { PHR = null; }
  }

  function tr(s, depth) {
    if (!s) return s;
    if (cache.has(s)) return cache.get(s);
    if (!VI.test(s) && !EX.has(s.trim())) return s;   // chữ không dấu chỉ dịch khi khớp đúng (VD "Kho")
    const m = s.match(/^(\s*)([\s\S]*?)(\s*)$/), core = m[2].replace(/\s+/g, " ");
    let out = EX.get(core);
    if (out == null) {
      for (const t of TPL) {
        if (t.lit && !core.includes(t.lit)) continue;
        const r = core.match(t.re);
        if (!r) continue;
        out = t.v.replace(PH, (p) => { const g = r[+p.slice(1, -1) + 1]; return g == null ? "" : (depth < 2 ? tr(g, depth + 1) : g); });
        break;
      }
    }
    // Danh sách ghép bằng " · " hoặc ", " (VD "Admin · Toàn công ty"): dịch từng phần.
    if (out == null && depth < 2) {
      const sep = core.includes(" · ") ? " · " : core.includes(", ") && core.length < 200 ? ", " : core.includes(" / ") ? " / " : null;
      if (sep) {
        const parts = core.split(sep), tp = parts.map((x) => { const y = x.trim(); return !y || !VI.test(y) ? x : EX.has(y) ? x.replace(y, EX.get(y)) : null; });
        if (tp.every((x) => x != null) && tp.join(sep) !== core) out = tp.join(sep);
      }
    }
    if (out == null) I18N.miss.add(core);
    if (out == null && PHR) { const x = core.replace(PHR, (w) => PMAP.get(w) || w); if (x !== core) out = x; }
    const res = out == null ? s : m[1] + out + m[3];
    if (cache.size > 20000) cache.clear();
    cache.set(s, res); cache.set(res, res);   // chữ đã dịch xong không dịch lại khi trang báo thay đổi
    return res;
  }
  I18N.miss = new Set();   // câu chưa có trong từ điển (xem trong Console: [...I18N.miss])
  I18N.t = (s) => (EX ? tr(String(s), 0) : s);

  const ATTRS = ["placeholder", "title", "aria-label", "alt", "data-tip"];
  const SKIP = new Set(["SCRIPT", "STYLE", "TEXTAREA", "CODE", "NOSCRIPT"]);
  const skipEl = (el) => !el || SKIP.has(el.nodeName) || (el.closest && el.closest('.notranslate,[translate="no"],[contenteditable="true"]'));
  function doText(n) {
    const p = n.parentNode; if (!p || skipEl(p)) return;
    const v = n.nodeValue; if (!v || !/[a-zA-ZÀ-ỹ]/.test(v)) return;
    const t = tr(v, 0); if (t !== v) n.nodeValue = t;
  }
  function doAttrs(el) {
    if (skipEl(el)) return;
    for (const a of ATTRS) { const v = el.getAttribute(a); if (v) { const t = tr(v, 0); if (t !== v) el.setAttribute(a, t); } }
    if (el.nodeName === "INPUT" && /^(button|submit|reset)$/i.test(el.type) && VI.test(el.value)) el.value = tr(el.value, 0);
  }
  function walk(root) {
    if (root.nodeType === 3) return doText(root);
    if (root.nodeType !== 1 && root.nodeType !== 9) return;
    if (root.nodeType === 1) { if (skipEl(root)) return; doAttrs(root); }
    const it = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
      acceptNode: (n) => n.nodeType === 1 && (SKIP.has(n.nodeName) || n.classList.contains("notranslate") || n.getAttribute("translate") === "no") ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT,
    });
    let n; while ((n = it.nextNode())) { if (n.nodeType === 3) doText(n); else doAttrs(n); }
  }

  I18N._start = function () {
    build(window.I18N_EN || {});
    walk(document.documentElement);
    new MutationObserver((list) => {
      for (const r of list) {
        if (r.type === "childList") r.addedNodes.forEach(walk);
        else if (r.type === "characterData") doText(r.target);
        else if (r.type === "attributes" && r.target.nodeType === 1) doAttrs(r.target);
      }
    }).observe(document.documentElement, { childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ATTRS.concat("value") });
    document.addEventListener("DOMContentLoaded", () => walk(document.documentElement));
    // Hộp thoại của trình duyệt.
    const wrap = (f) => function (msg, ...a) { return f.call(window, msg == null ? msg : tr(String(msg), 0), ...a); };
    window.alert = wrap(window.alert); window.confirm = wrap(window.confirm); window.prompt = wrap(window.prompt);
  };
})();
