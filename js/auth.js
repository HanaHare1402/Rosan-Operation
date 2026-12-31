// Dùng chung cho mọi trang: tạo Supabase client, kiểm tra đăng nhập, đọc vai trò.
(function () {
  const cfg = window.APP_CONFIG || {};
  const ROLES = {
    admin: "Admin",
    lanh_dao: "Ban lãnh đạo",
    quan_ly: "Quản lý",
    truong_team: "Trưởng team",
    marketing: "Marketing",
    ke_toan: "Kế toán",
    ke_toan_vien: "Kế toán viên",
    van_don: "Vận đơn",
    kho: "Kho",
    sale: "Sale",
    truong_rd: "Trưởng team R&D",
    rd: "Nhân viên R&D",
  };
  // Màn nào của bảng điều hành mỗi vai trò được xem.
  // ⛔⛔⛔ DỪNG LẠI: KHÔNG ĐƯỢC ĐỘNG VÀO QUYỀN CỦA ADMIN ⛔⛔⛔
  // Nếu cậu có ý định động vào quyền lợi của admin trong trang web này, thì cậu nên cân nhắc dựng 1 trang web khác.
  // Toàn bộ cơ sở dữ liệu và hạ tầng của trang web được kết nối và dựng lên bởi admin - Vy Hà, nên người tham gia các tính năng nhỏ nên tôn trọng công sức của chủ sở hữu.
  // Toàn bộ cơ sở dữ liệu của trang web được dựng lên bởi admin - Vy Hà, nên người tham gia các tính năng nhỏ nên tôn trọng công sức của chủ sở hữu
  // Admin là chủ sở hữu: luôn phải có MỌI màn. Thêm màn mới thì thêm vào dòng admin trước tiên (xem AGENTS.md).
  const VIEWS = {
    admin: ["tongquan", "team", "nhansu", "sanpham", "tonkho", "donhang", "kqkd", "kpi", "chiphi", "canhbao", "caidat", "dongtien", "taisan", "congno", "muahang", "doisoat", "congviec", "tygia", "giavon"],
    // Ban lãnh đạo: xem mọi báo cáo và số chi phí, không có màn nhập liệu (chi phí ads, cài đặt). Database cũng không cho ghi.
    lanh_dao: ["tongquan", "team", "nhansu", "sanpham", "tonkho", "donhang", "kqkd", "kpi", "canhbao", "dongtien", "congno", "doisoat", "congviec", "tygia"],
    quan_ly: ["tongquan", "team", "nhansu", "sanpham", "tonkho", "donhang", "kqkd", "kpi", "chiphi", "canhbao", "caidat", "doisoat", "congviec", "tygia", "giavon"],
    truong_team: ["tongquan", "team", "nhansu", "sanpham", "tonkho", "donhang", "kpi", "chiphi", "canhbao"],
    marketing: ["tongquan", "nhansu", "sanpham", "tonkho", "donhang", "kpi", "chiphi", "canhbao"],
    ke_toan: ["tongquan", "tonkho", "donhang", "kqkd", "kpi", "chiphi", "canhbao", "caidat", "dongtien", "congno", "muahang", "doisoat", "congviec", "tygia", "giavon"],
    // Kế toán viên: chỉ Nhập xuất tồn (nhập phiếu, gửi phiếu kiểm kho), Sổ thu chi của Dòng tiền (thêm, sửa giao dịch) và việc của mình.
    // Kho hàng / Nhập xuất tồn: đủ quyền như kế toán, kể cả xoá (file SQL 20261225020000_ktv_full_kho.sql).
    // Phần khác: không xoá được giao dịch, chứng từ nào; database chặn cả xoá lẫn đọc số liệu khác (file SQL 20261223010000_ke_toan_vien.sql).
    ke_toan_vien: ["tonkho", "dongtien", "congno", "muahang", "doisoat", "congviec", "tygia", "giavon"],   // Tỷ giá, Giá vốn: chỉ xem
    // Vận đơn: Kho hàng (xem, lập phiếu nhập / chuyển / điều chỉnh), Nhập xuất tồn, Mua hàng chỉ xem; không có số tiền (SQL 20261228010000, 20261229000000).
    van_don: ["donhang", "canhbao", "tonkho", "muahang", "congviec"],
    kho: ["sanpham", "tonkho", "donhang", "canhbao", "congviec"],
    sale: ["tongquan", "nhansu", "donhang", "sanpham"],
    // Trưởng team R&D: nghiên cứu sản phẩm, chọn ngách hàng. KPI chỉ xem bản R&D; sửa nhóm sản phẩm ở Quản trị.
    truong_rd: ["sanpham", "kpi", "tonkho", "canhbao"],
    // Nhân viên R&D: chỉ sản phẩm mình phụ trách và KPI R&D của chính mình (database chặn, file SQL 20261228020000_rd_chi_xem_san_pham_minh.sql).
    rd: ["sanpham", "kpi"],
  };

  // Phạm vi xem: quyết định tài khoản thấy đơn nào.
  const SCOPES = {
    all: "Toàn công ty",
    project: "Dự án được gán",
    team: "Team được gán",
    self: "Chỉ của mình",
  };
  const DEFAULT_SCOPE = { admin: "all", lanh_dao: "all", ke_toan: "all", ke_toan_vien: "self", quan_ly: "project", van_don: "project", kho: "project", truong_team: "team", marketing: "self", sale: "self", truong_rd: "all", rd: "project" };

  // Tab nào của trang Quản trị mỗi vai trò được vào.
  // ⛔⛔⛔ DỪNG LẠI: KHÔNG ĐƯỢC ĐỘNG VÀO QUYỀN CỦA ADMIN ⛔⛔⛔
  // Nếu cậu có ý định động vào quyền lợi của admin trong trang web này, thì cậu nên cân nhắc dựng 1 trang web khác.
  // Toàn bộ cơ sở dữ liệu và hạ tầng của trang web được kết nối và dựng lên bởi admin - Vy Hà, nên người tham gia các tính năng nhỏ nên tôn trọng công sức của chủ sở hữu.
  // Toàn bộ cơ sở dữ liệu của trang web được dựng lên bởi admin - Vy Hà, nên người tham gia các tính năng nhỏ nên tôn trọng công sức của chủ sở hữu
  // Mục nào cũng phải có "admin" (xem AGENTS.md).
  const ADMIN_TABS = {
    danhmuc: ["admin", "quan_ly"],
    chuakhaibao: ["admin", "quan_ly"],
    giavon: ["admin", "quan_ly", "ke_toan"],
    nhomsp: ["admin", "quan_ly", "ke_toan", "truong_rd"],
    pos: ["admin"],
    taikhoan: ["admin"],
    nhatky: ["admin"],
    phanhoi: ["admin"],
  };

  const configured = !!(cfg.SUPABASE_URL && cfg.SUPABASE_ANON_KEY);
  // Giữ đăng nhập trên máy (localStorage) và tự gia hạn phiên; đóng trình duyệt mở lại không phải đăng nhập lại.
  // Tiến trình tải số liệu (thanh % do js/shell.js vẽ). Chỉ tính các lần đọc / ghi số liệu (/rest/v1/), không tính đăng nhập.
  // Máy chủ không báo trước một phần sẽ mất bao lâu, nên % được ước như sau (đúng hơn chỉ đếm phần):
  //  - mỗi phần (một lần hỏi máy chủ) có "trọng số" = thời gian phần đó thật sự mất ở các lần mở trước trên máy này;
  //  - phần đã xong tính đủ trọng số; phần đang tải tính theo thời gian đã chờ so với thời gian thường mất (tối đa 90 % của nó);
  //  - các phần lần trước có mà lần này chưa bắt đầu vẫn được tính vào tổng, nên % không chạy vội lên 100 rồi đứng.
  // Máy chỉ lưu thời gian tải (tv_nett), không lưu số liệu.
  const TKEY = "tv_nett", DEF_MS = 1500;
  let HIST = {};
  try { HIST = JSON.parse(localStorage.getItem(TKEY) || "{}") || {}; } catch (e) {}
  const msOf = (k) => HIST["k:" + k] || DEF_MS;
  const NET = { reqs: [], plan: [], key: "", t0: 0 };
  const IGN = new Set();
  let netQuiet = 0, netIdle = true, idleW = [];
  let netLast = 0, netTick = 0, netFin = 0, netFirst = true;   // đợt đầu khi mở trang có khoá riêng ("mo")
  const reqKey = (u) => { const m = /\/rest\/v1\/(rpc\/)?([a-z0-9_]+)/.exec(u); return m ? (m[1] ? "rpc/" : "") + m[2] : "khac"; };
  const pageKey = () => (location.pathname.split("/").pop() || "index.html") + (location.hash || "").split(/[?&]/)[0];
  function netPct() {
    const now = Date.now(), left = NET.plan.slice();
    let tot = 0, got = 0;
    for (const r of NET.reqs) {
      const i = left.indexOf(r.k); if (i >= 0) left.splice(i, 1);
      const w = msOf(r.k); tot += w;
      if (r.e) got += w;
      else { const x = (now - r.s) / w; got += w * (x < 1 ? 0.8 * x : 0.8 + 0.12 * (1 - Math.exp((1 - x) / 4))); }   // quá thời gian thường mất: nhích rất chậm, không tới đủ
    }
    for (const k of left) tot += msOf(k);
    // Chưa có lần trước để biết trang cần bao nhiêu phần (lần đầu mở trên máy này): coi như còn khoảng ngần ấy phần nữa chưa bắt đầu,
    // để % không vọt lên gần đủ khi vài phần đầu vừa xong.
    if (!NET.plan.length) tot *= 2;
    return tot ? Math.min(0.95, got / tot) : 0;   // chưa xong hẳn thì không quá 95 %
  }
  // Phần nào đang chờ lâu hơn hẳn mọi lần (1) hoặc chưa có lần trước để so mà đã chờ quá 3 giây (2): báo để người xem biết máy chủ còn đang làm.
  const netSlow = () => { const now = Date.now(); let s = 0; for (const r of NET.reqs) { if (r.e) continue; const h = HIST["k:" + r.k], t = now - r.s; if (h && t > Math.max(3000, 1.5 * h)) return 1; if (!h && t > 3000) s = 2; } return s; };
  // fin: đợt tải đã xong hẳn (mọi phần xong và 0,7 giây không có phần mới) — chỉ lúc đó mới báo 100 %.
  const netEmit = (fin) => { try { const n = NET.reqs.length, d = NET.reqs.filter((r) => r.e).length; window.dispatchEvent(new CustomEvent("tv-net", { detail: { n, d, fin: !!fin, pct: fin ? 1 : netPct(), slow: fin ? 0 : netSlow() } })); } catch (e) {} };
  function netSave() {
    try {
      const ks = Object.keys(HIST); if (ks.length > 300) ks.slice(0, ks.length - 300).forEach((k) => delete HIST[k]);
      localStorage.setItem(TKEY, JSON.stringify(HIST));
    } catch (e) {}
  }
  // Một đợt tải = các lần hỏi nối nhau, cách nhau dưới 0,7 giây (trang hay tải nhiều bước liền nhau).
  function netStart(k) {
    k = k || "khac";
    if (netQuiet || IGN.has(k.replace(/^rpc\//, ""))) return null;   // việc chạy ngầm: không tính
    clearTimeout(netFin); netIdle = false;
    const idle = NET.reqs.every((r) => r.e);
    if (idle && Date.now() - netLast > 700) { NET.key = "p:" + pageKey() + "|" + (netFirst ? "mo" : k); netFirst = false; NET.plan = HIST[NET.key] || []; NET.reqs = []; NET.t0 = Date.now(); }
    const r = { k, s: Date.now(), e: 0 }; NET.reqs.push(r);
    if (!netTick) netTick = setInterval(() => { if (NET.reqs.every((x) => x.e)) { clearInterval(netTick); netTick = 0; } else netEmit(); }, 250);
    netEmit(); return r;
  }
  function netEnd(r) {
    if (!r || r.e) return; r.e = Date.now(); netLast = r.e;
    const old = HIST["k:" + r.k], ms = Math.max(50, r.e - r.s);
    HIST["k:" + r.k] = Math.round(old ? old * 0.6 + ms * 0.4 : ms);
    netEmit();
    if (NET.reqs.every((x) => x.e)) netFin = setTimeout(() => { if (!NET.reqs.every((x) => x.e)) return; HIST[NET.key] = NET.reqs.map((x) => x.k).slice(0, 40); netSave(); netEmit(true); netIdle = true; idleW.splice(0).forEach((f) => f()); }, 700);
  }
  // Việc chạy ngầm (không làm người xem phải chờ) không tính vào thanh tải:
  //  - TVNet.ignore("ten_ham", …): các phần trang chỉ dùng phụ (vd. tồn kho để đếm cảnh báo trên menu);
  //  - TVNet.quiet(() => …): mọi lần hỏi máy chủ bắt đầu trong lúc hàm chạy (vd. tự tải lại số sau khi kéo đơn mới từ POS);
  //    nên gọi sau TVNet.idle() (đợt tải chính đã xong) để không giấu luôn phần chính đang tải dở.
  async function netQuietRun(f) { netQuiet++; try { return await (typeof f === "function" ? f() : f); } finally { netQuiet--; } }
  window.TVNet = { start: netStart, end: netEnd, ignore: (...ks) => ks.forEach((k) => IGN.add(k)), quiet: netQuietRun, idle: () => new Promise((res) => (netIdle ? res() : idleW.push(res))) };
  async function trackFetch(url, opt) {
    const u = String((url && url.url) || url);
    if (!/\/rest\/v1\//.test(u)) return fetch(url, opt);
    const t = netStart(reqKey(u));
    if (!t) return fetch(url, opt);
    try {
      const r = await fetch(url, opt);
      if (!r.body || r.status === 204 || r.status === 304) { netEnd(t); return r; }
      const b = await r.blob();
      netEnd(t);
      return new Response(b, { status: r.status, statusText: r.statusText, headers: r.headers });
    } catch (e) { netEnd(t); throw e; }
  }
  const sb = configured && window.supabase ? window.supabase.createClient(cfg.SUPABASE_URL, cfg.SUPABASE_ANON_KEY, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
    global: { fetch: trackFetch },
  }) : null;

  async function loadProfile() {
    if (!sb) return null;
    const { data: { session } } = await sb.auth.getSession();
    if (!session) return null;
    const { data, error } = await sb.from("profiles").select("id, email, full_name, role, scope, project_ids, team_id, staff_id").eq("id", session.user.id).maybeSingle();
    if (error) throw error;
    // must_change_pw: mật khẩu do quản trị viên cấp, chưa đổi sang mật khẩu riêng.
    const md = session.user.user_metadata || {}, must = !!md.must_change_pw;
    // policy_version: phiên bản Quy định sử dụng & bảo vệ dữ liệu người này đã đồng ý.
    return Object.assign(data || { id: session.user.id, email: session.user.email, full_name: "", role: null, scope: "self", project_ids: [], team_id: null, staff_id: null }, { must_change_pw: must, login_email: session.user.email, policy_version: md.policy_version || null });
  }

  const PKEY = "tv_prof";
  function saveProfile(p) { try { localStorage.setItem(PKEY, JSON.stringify({ at: Date.now(), p })); } catch (e) {} }
  async function quickProfile() {
    try {
      const c = JSON.parse(localStorage.getItem(PKEY) || "null"); if (!c || !c.p || Date.now() - c.at > 4.32e7) return null;
      const { data: { session } } = await sb.auth.getSession();
      return session && session.user.id === c.p.id && !c.p.must_change_pw ? c.p : null;
    } catch (e) { return null; }
  }
  // Trang cần đăng nhập: chỉ chuyển về login.html khi thật sự chưa đăng nhập.
  // Lỗi mạng lúc mở trang thì báo và cho tải lại, không bắt đăng nhập lại.
  async function requireAuth() {
    if (!sb) { location.replace("login"); return new Promise(() => {}); }
    // Trang định vào được nhớ trong phiên (không ghi lên đường link) để đăng nhập xong quay lại đúng chỗ.
    const toLogin = () => { try { sessionStorage.setItem("rosan-next", (location.pathname.split("/").pop() || "./").replace(/\.html$/, "") + location.hash.split("?")[0]); } catch (e) {} location.replace("login"); return new Promise(() => {}); };
    // Thư viện Supabase đã tự thử lại khi máy chủ chưa trả lời, nên ở đây chỉ gọi một lần.
    let profile = null, err = null;
    // Hồ sơ lần trước (lưu trên máy, ≤ 12 giờ, đúng người đang đăng nhập): dùng ngay để trang không phải chờ thêm một lượt hỏi máy chủ,
    // rồi kiểm tra lại ngầm; vai trò / phạm vi đã đổi thì tải lại trang. Quyền thật vẫn do database kiểm tra (RLS).
    const cached = await quickProfile();
    if (cached) {
      loadProfile().then((p) => {
        if (!p) return toLogin();
        saveProfile(p);
        const k = (x) => JSON.stringify([x.role, x.scope, x.project_ids, x.team_id, x.staff_id, x.must_change_pw, x.policy_version]);
        if (k(p) !== k(cached)) location.reload();
      }).catch(() => {});
      sb.auth.onAuthStateChange((ev) => { if (ev === "SIGNED_OUT") location.replace("login"); });
      return cached;
    }
    try { profile = await loadProfile(); } catch (e) { err = e; }
    if (profile) saveProfile(profile);
    if (err) {
      const { data } = await sb.auth.getSession().catch(() => ({ data: {} }));
      if (!data || !data.session) return toLogin();
      document.body.innerHTML = `<div style="max-width:420px;margin:15vh auto;padding:24px;font-family:system-ui,sans-serif;text-align:center"><h1 style="font-size:20px">Chưa kết nối được máy chủ</h1><p style="color:#56635c">Phiên đăng nhập vẫn còn. Kiểm tra mạng rồi bấm Tải lại.</p><button onclick="location.reload()" style="padding:8px 16px;border-radius:8px;border:0;background:#0d7a62;color:#fff;font-weight:600;cursor:pointer">Tải lại</button></div>`;
      return new Promise(() => {});
    }
    if (!profile) return toLogin();
    sb.auth.onAuthStateChange((ev) => { if (ev === "SIGNED_OUT") location.replace("login"); });
    return profile;
  }

  // Gọi Edge Function; trả lỗi tiếng Việt đọc được thay vì "non-2xx".
  async function callFn(name, body) {
    const { data, error } = await sb.functions.invoke(name, { body });
    if (error) {
      let msg = error.message;
      try { const j = await error.context.json(); if (j && j.error) msg = j.error; } catch (e) {}
      throw new Error(msg);
    }
    if (data && data.error) throw new Error(data.error);
    return data;
  }

  // Danh mục dùng chung: dự án, team, thị trường, kênh, nhân sự.
  async function loadCatalog() {
    const q = (t, order) => sb.from(t).select("*").order(order || "name");
    const [p, t, m, c, s] = await Promise.all([q("projects", "sort"), q("teams"), q("markets"), q("channels", "sort"), q("staff")]);
    for (const r of [p, t, m, c, s]) if (r.error) throw r.error;
    return { projects: p.data, teams: t.data, markets: m.data, channels: c.data, staff: s.data };
  }

  // Ô xác minh chống bot (Cloudflare Turnstile) cho đăng nhập / quên mật khẩu / đổi mật khẩu.
  // Chưa điền TURNSTILE_SITE_KEY trong config.js thì bỏ qua; tải thư viện chỉ khi cần.
  const CAPTCHA_KEY = cfg.TURNSTILE_SITE_KEY || "";
  let tsLoad = null;
  function loadTurnstile() {
    if (!tsLoad) tsLoad = new Promise((ok) => {
      if (window.turnstile) return ok(window.turnstile);
      const s = document.createElement("script");
      s.src = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";
      s.async = true; s.onload = () => ok(window.turnstile || null); s.onerror = () => ok(null);
      document.head.appendChild(s);
    });
    return tsLoad;
  }
  function captcha(el) {
    let token = "", id = null, failed = !CAPTCHA_KEY || !el, waiters = [];
    const flush = () => { const w = waiters; waiters = []; w.forEach((f) => f(token)); };
    if (!failed) loadTurnstile().then((ts) => {
      if (!ts) { failed = true; flush(); return; }
      const t = document.documentElement.getAttribute("data-theme");
      id = ts.render(el, {
        sitekey: CAPTCHA_KEY, language: "vi", theme: t === "dark" || t === "light" ? t : "auto",
        size: el.clientWidth && el.clientWidth < 300 ? "compact" : "flexible",
        callback: (v) => { token = v; failed = false; flush(); },
        "expired-callback": () => { token = ""; },
        "error-callback": () => { failed = true; flush(); },
      });
    });
    return {
      on: !!CAPTCHA_KEY,
      // Mã xác minh để gửi kèm; chờ tối đa 15 giây. Rỗng khi không dùng / không tải được (máy chủ tự quyết định).
      get: () => (token || failed) ? Promise.resolve(token) : new Promise((ok) => { waiters.push(ok); setTimeout(() => ok(token), 15000); }),
      // Mỗi mã chỉ dùng được 1 lần: gọi sau mỗi lần gửi.
      reset: () => { token = ""; if (id != null && window.turnstile) try { window.turnstile.reset(id); } catch (e) {} },
    };
  }
  const CAPTCHA_MSG = "Chưa qua bước xác minh chống bot. Đợi ô xác minh hiện dấu tích (hoặc bấm vào ô đó) rồi thử lại.";

  // Đổi mật khẩu: kiểm tra mật khẩu hiện tại trước, rồi đặt mật khẩu mới. Trả về câu lỗi tiếng Việt hoặc "" nếu xong.
  async function changePassword(email, current, next, captchaToken) {
    const a = await sb.auth.signInWithPassword({ email, password: current, options: captchaToken ? { captchaToken } : undefined });
    if (a.error) return /captcha/i.test(a.error.message) ? CAPTCHA_MSG : /rate|too many/i.test(a.error.message) ? "Nhập sai nhiều lần. Đợi vài phút rồi thử lại." : "Mật khẩu hiện tại chưa đúng.";
    const b = await sb.auth.updateUser({ password: next, data: { must_change_pw: false } });
    if (!b.error) return "";
    const m = b.error.message || "";
    if (/different/i.test(m)) return "Mật khẩu mới phải khác mật khẩu hiện tại.";
    if (/weak|least|characters|strength/i.test(m)) return "Mật khẩu mới chưa đủ mạnh: dùng từ 8 ký tự, có cả chữ và số.";
    return "Chưa đổi được mật khẩu: " + m;
  }

  // Đăng xuất: xoá cả số liệu lưu tạm trên máy (bảng điều hành, tồn kho) để người dùng sau trên cùng máy không thấy.
  async function signOut() {
    try { ["tv_cache_dash", "tv_stk", "tv_prof"].forEach((k) => localStorage.removeItem(k)); } catch (e) {}
    if (sb) await sb.auth.signOut(); location.replace("login");
  }

  window.Auth = { sb, configured, ROLES, VIEWS, ADMIN_TABS, SCOPES, DEFAULT_SCOPE, loadCatalog, loadProfile, requireAuth, callFn, changePassword, signOut, captcha, CAPTCHA_MSG };
})();
