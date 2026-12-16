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
  const VIEWS = {
    admin: ["tongquan", "team", "nhansu", "sanpham", "tonkho", "donhang", "kqkd", "kpi", "chiphi", "canhbao", "caidat", "dongtien", "congviec", "tygia", "giavon"],
    // Ban lãnh đạo: xem mọi báo cáo và số chi phí, không có màn nhập liệu (chi phí ads, cài đặt). Database cũng không cho ghi.
    lanh_dao: ["tongquan", "team", "nhansu", "sanpham", "tonkho", "donhang", "kqkd", "kpi", "canhbao", "dongtien", "congviec", "tygia"],
    quan_ly: ["tongquan", "team", "nhansu", "sanpham", "tonkho", "donhang", "kqkd", "kpi", "chiphi", "canhbao", "caidat", "congviec", "tygia", "giavon"],
    truong_team: ["tongquan", "team", "nhansu", "sanpham", "tonkho", "donhang", "kpi", "chiphi", "canhbao"],
    marketing: ["tongquan", "nhansu", "sanpham", "tonkho", "donhang", "kpi", "chiphi", "canhbao"],
    ke_toan: ["tongquan", "tonkho", "donhang", "kqkd", "kpi", "chiphi", "canhbao", "caidat", "dongtien", "congviec", "tygia", "giavon"],
    // Kế toán viên: chỉ Nhập xuất tồn (nhập phiếu, gửi phiếu kiểm kho), Sổ thu chi của Dòng tiền (thêm, sửa giao dịch) và việc của mình.
    // Không xoá được phiếu kho, giao dịch, chứng từ nào; database chặn cả xoá lẫn đọc số liệu khác (file SQL 20261223010000_ke_toan_vien.sql).
    ke_toan_vien: ["tonkho", "dongtien", "congviec"],
    van_don: ["donhang", "canhbao", "congviec"],
    kho: ["sanpham", "tonkho", "donhang", "canhbao", "congviec"],
    sale: ["tongquan", "nhansu", "donhang", "sanpham"],
    // Trưởng team R&D: nghiên cứu sản phẩm, chọn ngách hàng. KPI chỉ xem bản R&D; sửa nhóm sản phẩm ở Quản trị.
    truong_rd: ["sanpham", "kpi", "tonkho", "canhbao"],
    // Nhân viên R&D: xem sản phẩm của dự án, KPI R&D của chính mình (database chỉ trả số của người đó).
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
  // Theo dõi tiến trình tải số liệu (thanh % do js/shell.js vẽ): đếm phần đã tải xong / tổng số phần, số byte đã nhận.
  // Chỉ tính các lần đọc / ghi số liệu (/rest/v1/), không tính đăng nhập hay hàm nền.
  const NET = { n: 0, d: 0, b: 0, t0: 0 };
  let netT = 0;
  const netEmit = (now) => { if (!now && Date.now() - netT < 120) return; netT = Date.now(); try { window.dispatchEvent(new CustomEvent("tv-net", { detail: { ...NET } })); } catch (e) {} };
  // Một đợt tải = các lần hỏi nối nhau, cách nhau dưới 0,7 giây (trang hay tải nhiều bước liền nhau): đếm chung để % không nhảy về 0.
  let netLast = 0;
  const netStart = () => { if (NET.n === NET.d && Date.now() - netLast > 700) Object.assign(NET, { n: 0, d: 0, b: 0, t0: Date.now() }); NET.n++; netEmit(true); };
  const netEnd = () => { NET.d++; netLast = Date.now(); netEmit(true); };
  window.TVNet = { start: netStart, end: netEnd, bytes: (k) => { NET.b += k; netEmit(); } };
  async function trackFetch(url, opt) {
    if (!/\/rest\/v1\//.test(String((url && url.url) || url))) return fetch(url, opt);
    netStart();
    try {
      const r = await fetch(url, opt);
      if (!r.body || r.status === 204 || r.status === 304) { netEnd(); return r; }
      const rd = r.body.getReader(), parts = [];
      for (;;) { const { done, value } = await rd.read(); if (done) break; parts.push(value); NET.b += value.length; netEmit(); }
      netEnd();
      return new Response(new Blob(parts), { status: r.status, statusText: r.statusText, headers: r.headers });
    } catch (e) { netEnd(); throw e; }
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
    if (!configured) { location.replace("login"); return new Promise(() => {}); }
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
