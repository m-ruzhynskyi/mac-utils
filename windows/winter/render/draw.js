"use strict";
// Отрисовка «Зимы» на canvas — перенесена из утверждённого макета v6 (.audit/winter-design/winter-mockup.html):
// спрайты снежинок и свечения, сугробы (заливка, полосы света, кромка, сосульки, искорки, осевшие снежинки),
// гирлянда, комья и снежная пыль. Геометрию даёт ядро (core/*.js): Drift.top/bottom, Garland.arc/bulbs/level.
// Координаты — DIP монитора; масштаб на пиксели экрана ставит вызывающий (setTransform).
(function (root) {
  const TAU = Math.PI * 2;
  const clamp = (v, a, b) => (v < a ? a : v > b ? b : v);
  const prng = (s) => { s = Math.floor(Math.abs(s)) % 2147483646 + 1; return () => (s = s * 16807 % 2147483647) / 2147483647; };

  const PAL = {
    light: { top: "#FFFFFF", mid: "#EEF3F9", shade: "#C5D4E5", deep: "#9DB2CB", topA: (a) => `rgba(255,255,255,${a})`, sh: (a) => `rgba(44,70,108,${a})`,
      rim: "rgba(255,255,255,.95)", wire: "#2D4A37", night: 0 },
    dark: { top: "#E4ECF7", mid: "#BACADD", shade: "#7990AF", deep: "#506687", topA: (a) => `rgba(228,236,247,${a})`, sh: (a) => `rgba(2,8,22,${Math.min(1, a * 1.6)})`,
      rim: "rgba(240,246,255,.8)", wire: "#4E7459", night: 1 },
  };
  const hex = (n) => "#" + (n >>> 0).toString(16).padStart(6, "0").toUpperCase();
  const hexA = (h, a) => { const n = parseInt(h.slice(1), 16); return `rgba(${n >> 16},${(n >> 8) & 255},${n & 255},${a})`; };
  const hexMul = (h, f) => { const n = parseInt(h.slice(1), 16), ch = (v) => Math.round(clamp(v * f, 0, 255)); return `rgb(${ch(n >> 16)},${ch((n >> 8) & 255)},${ch(n & 255)})`; };

  // ---------- спрайты: рисуются один раз на тему, в кадре только drawImage ----------
  const canvasOf = (n) => {
    if (typeof OffscreenCanvas === "function") return new OffscreenCanvas(n, n);
    const c = document.createElement("canvas"); c.width = c.height = n; return c;
  };
  const mk = (n, fn) => { const c = canvasOf(n); fn(c.getContext("2d"), n); return c; };
  const radial = (x, n, stops) => { const g = x.createRadialGradient(n / 2, n / 2, 0, n / 2, n / 2, n / 2); for (const [o, c] of stops) g.addColorStop(o, c); x.fillStyle = g; x.fillRect(0, 0, n, n); };

  const spriteCache = {};
  function sprites(dark) {
    const key = dark ? "d" : "l";
    if (spriteCache[key]) return spriteCache[key];
    const e = dark ? "255,255,255" : "120,150,190";
    const S = {
      glow: {},
      far: mk(48, (x, n) => radial(x, n, [[0, "rgba(255,255,255,1)"], [0.28, "rgba(255,255,255,.8)"], [0.6, `rgba(${e},${dark ? 0.18 : 0.2})`], [1, `rgba(${e},0)`]])),
      mid: mk(48, (x, n) => radial(x, n, [[0, "#fff"], [0.38, "rgba(255,255,255,.95)"], [0.6, `rgba(${e},${dark ? 0.25 : 0.28})`], [1, `rgba(${e},0)`]])),
      bokeh: mk(96, (x, n) => radial(x, n, [[0, "rgba(255,255,255,.5)"], [0.45, "rgba(255,255,255,.42)"], [0.72, `rgba(${dark ? "255,255,255" : "235,242,250"},.2)`], [1, "rgba(255,255,255,0)"]])),
      crystal: mk(64, (x, n) => {
        x.translate(n / 2, n / 2); x.strokeStyle = "#fff"; x.lineCap = "round"; x.shadowColor = dark ? "rgba(255,255,255,.7)" : "rgba(110,140,185,.9)"; x.shadowBlur = 4;
        for (let i = 0; i < 6; i++) {
          x.rotate(TAU / 6); x.lineWidth = 2.6; x.beginPath(); x.moveTo(0, 0); x.lineTo(0, -26); x.moveTo(0, -11); x.lineTo(-6, -17); x.moveTo(0, -11); x.lineTo(6, -17);
          x.moveTo(0, -19); x.lineTo(-4, -23); x.moveTo(0, -19); x.lineTo(4, -23); x.stroke();
        }
        x.beginPath(); x.arc(0, 0, 3.5, 0, TAU); x.fillStyle = "#fff"; x.fill();
      }),
    };
    spriteCache[key] = S;
    return S;
  }
  const glow = (S, col) => S.glow[col] || (S.glow[col] = mk(64, (x, n) => radial(x, n, [[0, col], [0.16, hexA(col, 0.8)], [0.42, hexA(col, 0.22)], [1, hexA(col, 0)]])));

  // ---------- сугробы ----------
  /** Украшения сугроба, которых нет в ядре (только вид): искорки и только что осевшие снежинки. */
  function driftAux(d) {
    const r = prng(d.seed * 7919 + 17), w = d.width, floor = d.isFloor;
    return {
      sparks: Array.from({ length: Math.min(260, Math.round(w / 14)) }, () => ({ x: r() * w, dy: 1 + r() * (floor ? 16 : 4), f: 0.35 + r() * 0.9, p: r() * TAU })),
      settled: [],
      width: w,
    };
  }

  function smooth(c, P) {
    for (let i = 1; i < P.length - 1; i++) { const p = P[i], q = P[i + 1]; c.quadraticCurveTo(p[0], p[1], (p[0] + q[0]) / 2, (p[1] + q[1]) / 2); }
    const L = P[P.length - 1]; c.lineTo(L[0], L[1]);
  }
  function band(c, P, o) { c.beginPath(); c.moveTo(P[0][0], P[0][1]); smooth(c, P); for (let i = P.length - 1; i >= 0; i--) c.lineTo(P[i][0], P[i][1] + o); c.closePath(); }

  function outline(c, d, P, H) {
    c.beginPath();
    const L = P[P.length - 1];
    if (d.kind === "ground") { c.moveTo(d.left, H + 2); c.lineTo(P[0][0], P[0][1]); smooth(c, P); c.lineTo(d.right, H + 2); }
    else {
      const ax = d.left - d.overhang, bx = d.right + d.overhang;
      c.moveTo(ax, d.bottom(ax)); c.quadraticCurveTo(ax - 1, P[0][1] + 1, P[0][0], P[0][1]); smooth(c, P);
      c.quadraticCurveTo(bx + 1, L[1] + 1, bx, d.bottom(bx));
      for (let x = bx; x >= ax; x -= 2.5) c.lineTo(x, d.bottom(x));
      c.lineTo(ax, d.bottom(ax));
    }
    c.closePath();
  }

  /** Сугроб окна виден только кусками (окна впереди заслоняют): рисуем в клипе по видимым кускам. */
  function clipVisible(c, d) {
    if (d.kind !== "window") return false;
    const full = d.visible.length === 1 && d.visible[0].a <= d.left + 0.5 && d.visible[0].b >= d.right - 0.5;
    if (full) return false;
    c.save(); c.beginPath();
    for (const s of d.visible) {
      const a = s.a <= d.left + 0.5 ? s.a - d.overhang - 2 : s.a, b = s.b >= d.right - 0.5 ? s.b + d.overhang + 2 : s.b;
      c.rect(a, d.edgeY - d.maxHeight - 30, b - a, d.maxHeight + 60);
    }
    c.clip();
    return true;
  }

  /** Тело сугроба (то, что меняется медленно): рисуется в кэш-слой, не в каждом кадре. */
  function drawDriftBody(c, d, pal, H, breath = 0.8) {
    const fill = d.fill;
    if (fill < 0.001 || d.width < 2) return;
    const clipped = clipVisible(c, d);
    const P = [];
    const step = d.width > 1200 ? 6 : 4;
    for (let x = d.left; x < d.right; x += step) P.push([x, d.top(x)]);
    P.push([d.right, d.top(d.right)]);
    if (P.length < 2) { if (clipped) c.restore(); return; }
    let hm = 0; for (const p of P) hm = Math.max(hm, d.edgeY - p[1]);
    const gr = d.kind === "ground";
    if (d.kind === "window") { // мягкая тень шапки на окно
      const sg = c.createLinearGradient(0, d.edgeY, 0, d.edgeY + 13); sg.addColorStop(0, pal.sh(0.26)); sg.addColorStop(1, pal.sh(0));
      c.fillStyle = sg; c.fillRect(d.left - 3, d.edgeY, d.width + 6, 13);
    }
    outline(c, d, P, H);
    const lg = c.createLinearGradient(0, d.edgeY - hm, 0, gr ? H : d.edgeY + 6);
    lg.addColorStop(0, pal.mid); lg.addColorStop(gr ? 0.5 : 0.6, pal.shade); lg.addColorStop(1, pal.deep);
    c.fillStyle = lg; c.fill();
    c.save(); c.clip();
    const om = gr || d.kind === "bar" ? 24 : 8, nb = gr || d.kind === "bar" ? 12 : 7;
    for (let j = 0; j < nb; j++) { band(c, P, om * (1 - j / nb) + 0.6); c.fillStyle = pal.topA(gr ? 0.11 : 0.16); c.fill(); }
    if (pal.night) {
      if (d.kind === "window") {
        const a = 0.26 * Math.exp(-Math.max(0, d.edgeY - 30) / 90) * breath; band(c, P, 7); c.fillStyle = `rgba(255,190,100,${a})`; c.fill();
        const wg = c.createLinearGradient(0, d.edgeY + 6, 0, d.edgeY - 5); wg.addColorStop(0, "rgba(190,210,255,.22)"); wg.addColorStop(1, "rgba(190,210,255,0)");
        c.fillStyle = wg; c.fillRect(d.left - d.overhang, d.edgeY - 6, d.width + d.overhang * 2, 14);
      }
      if (d.kind === "bar") {
        const wg = c.createLinearGradient(0, d.edgeY + 6, 0, d.edgeY - 12); wg.addColorStop(0, "rgba(150,190,255,.34)"); wg.addColorStop(1, "rgba(150,190,255,0)");
        c.fillStyle = wg; c.fillRect(d.left, d.edgeY - 30, d.width, 38);
      }
    }
    c.restore();
    c.beginPath(); c.moveTo(P[0][0], P[0][1]); smooth(c, P); c.strokeStyle = pal.rim; c.lineWidth = 0.9; c.stroke();
    // сосульки (панель задач)
    for (const [rx, len, w] of d.icicles) {
      const x = d.left + rx, y = d.bottom(x) - 1.2, l = len * (0.7 + 0.3 * fill);
      const ig = c.createLinearGradient(0, y, 0, y + l); ig.addColorStop(0, pal.topA(0.95)); ig.addColorStop(1, "rgba(185,215,255,.25)");
      c.beginPath(); c.moveTo(x - w, y); c.quadraticCurveTo(x - w * 0.3, y + l * 0.6, x + 0.2, y + l); c.quadraticCurveTo(x + w * 0.4, y + l * 0.5, x + w, y); c.closePath();
      c.fillStyle = ig; c.fill();
      c.strokeStyle = "rgba(255,255,255,.85)"; c.lineWidth = 0.45; c.beginPath(); c.moveTo(x - w * 0.35, y + 0.6); c.lineTo(x - w * 0.05, y + l * 0.7); c.stroke();
    }
    if (clipped) c.restore();
  }

  /** Живое на сугробе (каждый кадр): редкие вспышки-искорки и только что осевшие снежинки. */
  function drawDriftLive(c, d, aux, S, T, calm) {
    if (d.fill < 0.02) return;
    const clipped = clipVisible(c, d);
    const k = calm ? 0.5 : 1.6;
    for (const s of aux.sparks) {
      const a = Math.pow(Math.max(0, Math.sin(T * s.f * k + s.p)), 40);
      if (a < 0.05) continue;
      const x = d.left + s.x * (d.width / aux.width), y = d.top(x) + s.dy, rr = 1.2 + a * 2.2;
      c.globalAlpha = a;
      c.drawImage(glow(S, "#FFFFFF"), x - rr * 1.6, y - rr * 1.6, rr * 3.2, rr * 3.2);
      c.strokeStyle = "#fff"; c.lineWidth = 0.55; c.beginPath(); c.moveTo(x - rr, y); c.lineTo(x + rr, y); c.moveTo(x, y - rr); c.lineTo(x, y + rr); c.stroke();
    }
    for (const s of aux.settled) {
      const age = T - s.t0; if (age > 6 || age < 0) continue;
      c.globalAlpha = Math.min(1, (6 - age) / 2.5);
      const x = d.left + s.x;
      c.drawImage(S.far, x - s.r * 0.7, d.top(x) - s.r * 0.55, s.r * 1.4, s.r * 1.4);
    }
    c.globalAlpha = 1;
    if (clipped) c.restore();
  }

  // ---------- снег в воздухе ----------
  /** layer: 0 — дальний слой (под сугробами), 1 — средний и ближний (поверх). */
  function drawFlakes(c, flakes, which, S, T, sway, H) {
    const draw = (f) => {
      const xd = f.x + f.swayAmp * sway * Math.sin(T * f.swayFreq + f.phase);
      c.globalAlpha = f.alpha * clamp(1.12 - 0.34 * f.y / H, 0.3, 1);
      if (f.crystal) { c.save(); c.translate(xd, f.y); c.rotate(f.rotation); c.drawImage(S.crystal, -f.radius, -f.radius, f.radius * 2, f.radius * 2); c.restore(); }
      else c.drawImage(f.layer === 0 ? S.far : f.layer === 1 ? S.mid : S.bokeh, xd - f.radius, f.y - f.radius, f.radius * 2, f.radius * 2);
    };
    for (let i = 0; i < flakes.length; i++) { const f = flakes[i]; if (which === 0 ? f.layer === 0 : f.layer !== 0) draw(f); }
    c.globalAlpha = 1;
  }

  // ---------- гирлянда ----------
  function drawGarland(c, g, T, gust, pal, dark, S) {
    const bulbs = g.bulbs(T, gust);
    const B = (root.WinterCore && root.WinterCore.WinterConstants.garlandBulbScale) || 1; // огоньки крупнее макета (контракт v2)
    for (let i = 0; i < g.spans; i++) {
      const a = g.arc(i, T, gust);
      c.strokeStyle = pal.wire; c.lineWidth = 1.5; c.beginPath(); c.moveTo(a.ax, g.y0); c.quadraticCurveTo(a.cx, a.cy, a.bx, g.y0); c.stroke();
      c.strokeStyle = "rgba(255,255,255,.18)"; c.lineWidth = 0.5; c.beginPath(); c.moveTo(a.ax, g.y0 - 0.4); c.quadraticCurveTo(a.cx, a.cy - 0.4, a.bx, g.y0 - 0.4); c.stroke();
    }
    const L = bulbs.map((b) => ({ ...b, col: b.kind === "tree" ? "#5FB36B" : hex(b.color), b: g.level(b, T), ang: (g.calm ? 0 : 0.18 * Math.sin(T * 1.3 + b.index * 2)) + gust * 0.25 }));
    c.globalCompositeOperation = dark ? "lighter" : "source-over";
    for (const b of L) {
      const rr = (dark ? 17 : 12) * (0.75 + 0.4 * b.b) * B;
      c.globalAlpha = (dark ? 0.95 : 0.55) * b.b;
      c.drawImage(glow(S, b.kind === "tree" ? "#9BE07A" : b.col), b.x - rr, b.y + 5 * B - rr, rr * 2, rr * 2);
    }
    c.globalCompositeOperation = "source-over"; c.globalAlpha = 1;
    for (const b of L) {
      c.save(); c.translate(b.x, b.y); c.rotate(b.ang); c.scale(B, B);
      c.fillStyle = "#2B3B30"; c.fillRect(-1.6, 0, 3.2, 2.6);
      if (b.kind === "star") { c.beginPath(); for (let i = 0; i < 10; i++) { const a = -Math.PI / 2 + i * Math.PI / 5, rr = i % 2 ? 2 : 4.6; c.lineTo(Math.cos(a) * rr, 7 + Math.sin(a) * rr); } c.closePath(); }
      else if (b.kind === "tree") { c.beginPath(); c.moveTo(0, 2.4); c.lineTo(4.4, 10.5); c.lineTo(-4.4, 10.5); c.closePath(); }
      else { c.beginPath(); c.ellipse(0, 7, 3.3, 4.8, 0, 0, TAU); }
      const gg = c.createRadialGradient(-0.8, 5.6, 0.3, 0, 7, 5.4);
      const hot = b.kind === "tree" ? "#C9F2C0" : "#FFF8E0";
      gg.addColorStop(0, hot); gg.addColorStop(0.35 + 0.25 * (1 - b.b), b.col); gg.addColorStop(1, hexMul(b.col, 0.62));
      c.fillStyle = gg; c.fill();
      c.fillStyle = "rgba(255,255,255,.7)"; c.beginPath(); c.ellipse(-1.2, 5.2, 0.8, 1.6, -0.3, 0, TAU); c.fill();
      c.restore();
    }
  }

  // ---------- осыпание ----------
  function clump(c, x, y, r, w, seed, rot, pal, flat = 1) {
    const R = prng(seed * 17 + 3), n = 11;
    c.save(); c.translate(x, y); c.rotate(rot); c.scale(w, flat);
    c.beginPath(); const pts = [];
    for (let i = 0; i < n; i++) { const a = i / n * TAU, k = r * (0.8 + R() * 0.35); pts.push([Math.cos(a) * k, Math.sin(a) * k]); }
    c.moveTo((pts[n - 1][0] + pts[0][0]) / 2, (pts[n - 1][1] + pts[0][1]) / 2);
    for (let i = 0; i < n; i++) { const p = pts[i], q = pts[(i + 1) % n]; c.quadraticCurveTo(p[0], p[1], (p[0] + q[0]) / 2, (p[1] + q[1]) / 2); }
    c.restore();
    const g = c.createLinearGradient(0, y - r * flat, 0, y + r * flat); g.addColorStop(0, pal.top); g.addColorStop(0.55, pal.mid); g.addColorStop(1, pal.shade);
    c.fillStyle = g; c.fill();
  }

  function drawShed(c, parts, pal, S) {
    for (const p of parts) {
      if (p.kind === "powder") { c.globalAlpha = clamp(p.life / p.life0, 0, 1) * 0.85; c.drawImage(S.far, p.x - p.radius * 1.3, p.y - p.radius * 1.3, p.radius * 2.6, p.radius * 2.6); continue; }
      if (p.kind === "landed") { // лёг на сугроб: приплюснутый, тает (как 'l' в макете)
        const v = clamp(p.life / p.life0, 0, 1);
        c.globalAlpha = Math.min(1, v * 1.6);
        clump(c, p.x, p.y + p.radius * 0.45, p.radius * (0.6 + 0.4 * v), p.stretch * 1.3, p.seed, 0, pal, 0.45);
        continue;
      }
      c.globalAlpha = clamp(p.life / 0.5, 0, 1);
      clump(c, p.x, p.y, p.radius, p.stretch, p.seed, p.rotation, pal);
    }
    c.globalAlpha = 1;
  }

  root.WinterDraw = { PAL, TAU, clamp, prng, hex, hexA, hexMul, sprites, glow, driftAux, drawDriftBody, drawDriftLive, drawFlakes, drawGarland, clump, drawShed, smooth };
})(globalThis);
