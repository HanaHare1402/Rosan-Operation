// Biểu đồ khối 3D dùng chung: cột khối và vành khuyên nghiêng.
// Màu lấy từ biến CSS của khung .card.cfx (css/app.css): --cf-in/out/bad (cột), --cv0..--cv5, --cvr (vành khuyên).
window.Chart3D = (() => {
  const esc = (s) => String(s == null ? "" : s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

  // Vành khuyên nghiêng: items [{name, v, c: "1"|"2"|"0"|"r", tip}] — mặt trên chia theo tỷ trọng; ghi % lên phần ≥ 5%.
  function donut(items, tot, aria, pct) {
    const l = items.filter((x) => x.v > 0); if (!l.length || !(tot > 0)) return "";
    const X = 120, Y = 70, R = 108, r = 50, k = 0.52, h = 22, PI = Math.PI, dark = { 2: 1, r: 1 };
    const pt = (a, rad, d = 0) => `${(X + rad * Math.sin(a)).toFixed(2)},${(Y - rad * Math.cos(a) * k + d).toFixed(2)}`;
    const wall = (a, b, rad, col) => `<path d="M${pt(a, rad)} A${rad},${rad * k} 0 0 1 ${pt(b, rad)} L${pt(b, rad, h)} A${rad},${rad * k} 0 0 0 ${pt(a, rad, h)} Z" fill="${col}"/>`;
    let a0 = 0, inner = "", outer = "", tops = "", labs = "";
    l.forEach((x) => { const fr = x.v / tot, a1 = a0 + fr * 2 * PI, col = `var(--cv${x.c})`, dk = `var(--cv${x.c}d)`;
      const parts = Math.max(1, Math.ceil((a1 - a0) / (PI * 0.9))), step = (a1 - a0) / parts; let face = "";
      for (let j = 0; j < parts; j++) { const s0 = a0 + j * step, s1 = s0 + step;
        face += `<path d="M${pt(s0, R)} A${R},${R * k} 0 0 1 ${pt(s1, R)} L${pt(s1, r)} A${r},${r * k} 0 0 0 ${pt(s0, r)} Z" fill="${col}" stroke="${col}" stroke-width=".6"/>`;
        const fs = Math.max(s0, PI / 2), fe = Math.min(s1, 1.5 * PI); if (fe > fs) outer += wall(fs, fe, R, dk);
        [[0, PI / 2], [1.5 * PI, 2 * PI]].forEach(([p, q]) => { const bs = Math.max(s0, p), be = Math.min(s1, q); if (be > bs) inner += wall(bs, be, r, dk); }); }
      tops += `<g class="cfseg" tabindex="0" role="img" aria-label="${esc(x.tip)}"><title>${esc(x.tip)}</title>${face}</g>`;
      if (l.length > 1) tops += `<path d="M${pt(a0, r)} L${pt(a0, R)}" stroke="var(--panel)" stroke-width="1.5" pointer-events="none"/>`;
      if (fr >= 0.05) { const am = (a0 + a1) / 2;
        labs += `<text x="${(X + (R + r) / 2 * Math.sin(am)).toFixed(1)}" y="${(Y - (R + r) / 2 * Math.cos(am) * k + 4).toFixed(1)}" text-anchor="middle" font-size="11" font-weight="700" fill="${dark[x.c] ? "#ffffff" : "#10282b"}">${esc(pct(fr))}</text>`; }
      a0 = a1; });
    return `<svg viewBox="0 0 240 150" class="cfdn" role="group" aria-label="${esc(aria)}">${inner}${outer}${tops}<g pointer-events="none">${labs}</g></svg>`;
  }

  // Cột khối: o = {W, items:[{name, v, lab, tip, c:"in"|"out"|"bad", attrs}], max, ticks:[v...], tick:(v)=>text, refs:[{v, l}], aria}
  function columns(o) {
    const n = o.items.length; if (!n) return "";
    const W = Math.max(280, o.W), narrow = W < 480, H = narrow ? 240 : 280, R = o.refs && o.refs.length ? 52 : 18, L = o.L || 44, T = 26, B = 40, iw = W - L - R, ih = H - T - B;
    const y = (v) => T + ih - (Math.max(0, Math.min(v, o.max)) / o.max) * ih, gw = iw / n, bw = Math.max(8, Math.min(56, gw * 0.5)), dp = Math.max(3, Math.min(12, bw * 0.35)), dy = dp * 0.6;
    let g = "", cols = "";
    o.ticks.forEach((v) => { g += `<line x1="${L}" x2="${W - R}" y1="${y(v)}" y2="${y(v)}" stroke="var(--line)"/><text x="${L - 8}" y="${y(v) + 4}" text-anchor="end" font-size="10.5" fill="var(--muted)">${esc(o.tick(v))}</text>`; });
    (o.refs || []).forEach((r) => { g += `<line x1="${L}" x2="${W - R}" y1="${y(r.v)}" y2="${y(r.v)}" stroke="var(--line-2)" stroke-dasharray="5 4"/><text x="${W - R + 6}" y="${y(r.v) + 4}" font-size="10.5" fill="var(--muted)">${esc(r.l)}</text>`; });
    g += `<polygon points="${L},${y(0)} ${L + dp},${y(0) - dy} ${W - R + Math.min(dp, R)},${y(0) - dy} ${W - R},${y(0)}" fill="var(--floor)"/><line x1="${L}" x2="${W - R}" y1="${y(0)}" y2="${y(0)}" stroke="var(--line-2)"/>`;
    o.items.forEach((it, i) => { const c = L + gw * i + gw / 2, x = c - bw / 2 - dp / 2, y0 = y(0), has = it.v != null && it.v > 0, yv = has ? y(it.v) : y0, k = it.c || "in";
      const body = has ? `<polygon points="${x + bw},${yv} ${x + bw + dp},${yv - dy} ${x + bw + dp},${y0 - dy} ${x + bw},${y0}" fill="var(--cf-${k}-d)"/><rect x="${x}" y="${yv}" width="${bw}" height="${y0 - yv}" fill="var(--cf-${k})" stroke="var(--cf-${k}-s)" stroke-width=".8"/><polygon points="${x},${yv} ${x + dp},${yv - dy} ${x + bw + dp},${yv - dy} ${x + bw},${yv}" fill="var(--cf-${k}-t)"/>` : "";
      // Tên dưới cột: hẹp thì xuống dòng ở khoảng trắng cuối.
      const nm = String(it.name || ""), sp = nm.lastIndexOf(" "), two = nm.length * 6.4 > gw - 4 && sp > 0;
      const name = two ? `<tspan x="${c}" dy="0">${esc(nm.slice(0, sp))}</tspan><tspan x="${c}" dy="13">${esc(nm.slice(sp + 1))}</tspan>` : esc(nm);
      cols += `<g class="c3col" tabindex="0" role="${it.attrs ? "button" : "img"}" aria-label="${esc(it.tip)}" ${it.attrs || ""}><title>${esc(it.tip)}</title><rect class="hit" x="${c - gw / 2 + 1}" y="${T - 20}" width="${gw - 2}" height="${ih + 20 + B - 4}" rx="6"/>${body}
        <text x="${c + dp / 2}" y="${yv - dy - 6}" text-anchor="middle" font-size="${narrow ? 10 : 11}" font-weight="650" fill="var(--ink)" stroke="var(--panel)" stroke-width="3" paint-order="stroke">${esc(it.lab)}</text>
        <text x="${c}" y="${H - B + 16}" text-anchor="middle" font-size="${narrow ? 10.5 : 11.5}" fill="var(--ink-2)">${name}</text></g>`; });
    return `<svg class="chart c3" viewBox="0 0 ${W} ${H}" style="max-width:${W}px" role="group" aria-label="${esc(o.aria)}">${g}${cols}</svg>`;
  }
  // Bước chia trục: 1 / 2 / 2,5 / 5 × 10^n, tối đa ~5 vạch.
  const step = (mx) => { const s = Math.pow(10, Math.floor(Math.log10(Math.max(mx, 1)))); return [.2, .25, .5, 1, 2, 2.5, 5, 10].map((x) => x * s).find((x) => mx / x <= 5) || s * 10; };

  // Cột đôi + đường, một trục: o = {W, items:[{name, head, a, b, net}], la, lb, ln, num:(v)=>text, aria}. net có thể âm.
  function pairs(o) {
    const n = o.items.length; if (!n) return "";
    const W = Math.max(280, o.W), narrow = W < 480, H = narrow ? 250 : 290, L = narrow ? 90 : 104, R = 12, T = 18, B = 34, iw = W - L - R, ih = H - T - B, f = o.items;
    const mx = Math.max(1, ...f.map((x) => Math.max(x.a, x.b, x.net))), mn = Math.min(0, ...f.map((x) => Math.min(x.a, x.b, x.net))), st = step(mx - mn), top = Math.ceil(mx / st) * st, bot = Math.floor(mn / st) * st;
    const y = (v) => T + (top - v) / (top - bot) * ih, gw = iw / n, bw = Math.max(5, Math.min(40, gw * 0.27)), dp = Math.max(2, Math.min(10, bw * 0.4)), dy = dp * 0.6, gap = Math.max(1, dp * 0.7), cx = (i) => L + gw * i + gw / 2;
    let g = "", hit = "", bars = "";
    for (let v = bot; v <= top + 1e-6; v += st) g += `<line x1="${L}" x2="${W - R}" y1="${y(v)}" y2="${y(v)}" stroke="var(--line)"/><text x="${L - 8}" y="${y(v) + 4}" text-anchor="end" font-size="10.5" fill="var(--muted)">${esc(o.num(v))}</text>`;
    const bar = (v, x, k) => { if (!v) return ""; const y1 = y(Math.max(v, 0)), y2 = y(Math.min(v, 0));
      return `<polygon points="${x + bw},${y1} ${x + bw + dp},${y1 - dy} ${x + bw + dp},${y2 - dy} ${x + bw},${y2}" fill="var(--cf-${k}-d)"/><rect x="${x}" y="${y1}" width="${bw}" height="${y2 - y1}" fill="var(--cf-${k})" stroke="var(--cf-${k}-s)" stroke-width=".8"/><polygon points="${x},${y1} ${x + dp},${y1 - dy} ${x + bw + dp},${y1 - dy} ${x + bw},${y1}" fill="var(--cf-${k}-t)"/>`; };
    f.forEach((x, i) => { const c = cx(i);
      hit += `<g class="cfm c3p" tabindex="0" role="img" aria-label="${esc(`${x.head}: ${o.la} ${o.num(x.a)}, ${o.lb} ${o.num(x.b)}, ${o.ln} ${o.num(x.net)}`)}" data-tt="${esc(JSON.stringify([x.head, [["in", o.la, o.num(x.a)], ["out", o.lb, o.num(x.b)], ["", o.ln, o.num(x.net)]]]))}"><rect class="hit" x="${c - gw / 2 + 1}" y="${T}" width="${gw - 2}" height="${ih}" rx="6"/></g>`;
      bars += bar(x.a, c - bw - gap / 2 - dp / 2, "in") + bar(x.b, c + gap / 2 - dp / 2, "out");
      g += `<text x="${c}" y="${H - B + 20}" text-anchor="middle" font-size="${narrow ? 10.5 : 12}" fill="var(--ink-2)">${esc(gw < 48 ? x.name.replace("/20", "/") : x.name)}</text>`; });
    const line = n > 1 ? `<path d="${f.map((x, i) => (i ? "L" : "M") + cx(i) + "," + y(x.net)).join(" ")}" fill="none" stroke="var(--cf-net)" stroke-width="2.5" stroke-linejoin="round"/>` : "";
    const dots = f.map((x, i) => `<circle cx="${cx(i)}" cy="${y(x.net)}" r="4.5" fill="var(--cf-net)" stroke="var(--panel)" stroke-width="2"/>`).join("");
    return `<div class="cfmw"><svg class="chart cfmc" viewBox="0 0 ${W} ${H}" style="max-width:${W}px" role="group" aria-label="${esc(o.aria)}">${g}${hit}<g pointer-events="none"><line x1="${L}" x2="${W - R}" y1="${y(0)}" y2="${y(0)}" stroke="var(--line-2)"/>${bars}${line}${dots}</g></svg><div class="cftt" role="status" aria-live="polite" hidden></div></div>
      <div class="chart-legend"><span><i class="sw" style="background:var(--cf-in)"></i>${esc(o.la)}</span><span><i class="sw" style="background:var(--cf-out)"></i>${esc(o.lb)}</span><span><i class="sw ln"></i>${esc(o.ln)}</span></div>`;
  }
  // Khung số của biểu đồ cột đôi: rê chuột, chạm hoặc phím Tab.
  const off = () => document.querySelectorAll(".c3p.on").forEach((x) => { x.classList.remove("on"); const b = x.closest(".cfmw").querySelector(".cftt"); if (b) b.hidden = true; });
  function show(g) {
    off(); const w = g.closest(".cfmw"), box = w.querySelector(".cftt"), [h, l] = JSON.parse(g.dataset.tt); g.classList.add("on");
    box.innerHTML = `<b>${esc(h)}</b>` + l.map(([k, nm, v]) => `<div class="${k ? "" : "nt"}"><i class="sw ${k ? "" : "ln"}"${k ? ` style="background:var(--cf-${k})"` : ""}></i>${esc(nm)}<span>${esc(v)}</span></div>`).join("");
    box.hidden = false; const a = w.getBoundingClientRect(), r = g.getBoundingClientRect(), bw = box.offsetWidth, m = r.left - a.left + r.width / 2;
    let x = m + 14; if (x + bw > a.width) x = m - bw - 14; if (x < 0) x = Math.max(0, Math.min(a.width - bw, m - bw / 2)); box.style.left = x + "px"; box.style.top = "8px";
  }
  ["mouseover", "focusin", "click"].forEach((t) => document.addEventListener(t, (e) => { const g = e.target.closest && e.target.closest(".c3p"); if (g) show(g); else if (t !== "focusin") off(); }));
  document.addEventListener("focusout", (e) => { if (e.target.closest && e.target.closest(".c3p")) off(); });
  document.addEventListener("keydown", (e) => { if (e.key === "Escape") off(); });
  return { donut, columns, pairs, step };
})();
