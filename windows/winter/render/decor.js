"use strict";
// Снеговики, комья и ёлки на canvas — из макета v6 (drawSnowman, drawTree, snowBall…) с правками Mac (DecorPainter.swift):
// ярусы любого радиуса (1–3), шапка и шарф из зерна, огоньки ёлки отдельно от тела. Тело фигуры рисуется один раз
// в свой битмап (ключ — форма, зерно, тема, масштаб); в кадре — drawImage, мерцание огоньков и поворот зерна кома.
(function (root) {
  const D = root.WinterDraw, C = root.WinterCore.WinterConstants;
  const { TAU, prng } = D;
  const lerp = (a, b, u) => a + (b - a) * u;
  const ease = (u) => (u < 0.5 ? 2 * u * u : 1 - Math.pow(-2 * u + 2, 2) / 2);
  const BOUNCE = { light: "rgba(255,255,255,.6)", dark: "rgba(150,180,230,.28)" };
  const SCARF = { red: ["#D8392E", "#9E231B", "#F2705B"], blue: ["#2F6FD0", "#1B4590", "#5E98F0"], green: ["#2E9A55", "#1B6435", "#5CC27E"] };
  const TREE_LIGHTS = ["#FFC14D", "#FF5E5E", "#6EC1FF", "#FFE08A", "#FF8A4D", "#9BE07A"];
  const TREE_TIERS = [[-14, 34, 30], [-35, 28, 26], [-54, 22, 22], [-71, 16, 19], [-85, 10.5, 15]];
  const STAR_Y = -85 - 15 - 4;

  const lin = (c, x0, y0, x1, y1, stops) => { const g = c.createLinearGradient(x0, y0, x1, y1); for (const [o, col] of stops) g.addColorStop(o, col); return g; };
  const rad = (c, x0, y0, r0, x1, y1, r1, stops) => { const g = c.createRadialGradient(x0, y0, r0, x1, y1, r1); for (const [o, col] of stops) g.addColorStop(o, col); return g; };

  function blob(c, cx, cy, r, seed, lump = 1) {
    const n = 26, q = seed * 1.7, pts = [];
    for (let i = 0; i < n; i++) {
      const a = i / n * TAU, k = 1 + lump * (0.032 * Math.sin(3 * a + q) + 0.022 * Math.sin(5 * a + q * 2.1) + 0.012 * Math.sin(9 * a + q * 0.7));
      pts.push([cx + Math.cos(a) * r * k, cy + Math.sin(a) * r * k]);
    }
    c.beginPath(); c.moveTo((pts[n - 1][0] + pts[0][0]) / 2, (pts[n - 1][1] + pts[0][1]) / 2);
    for (let i = 0; i < n; i++) { const p = pts[i], m = pts[(i + 1) % n]; c.quadraticCurveTo(p[0], p[1], (p[0] + m[0]) / 2, (p[1] + m[1]) / 2); }
    c.closePath();
  }

  /** Снежный шар: объём, отражённый снизу свет; зерно — отдельно (крутится с комом). */
  function snowBall(c, cx, cy, r, seed, pal, { shading = true, grain = true, rot = 0 } = {}) {
    blob(c, cx, cy, r, seed);
    if (shading) {
      c.fillStyle = rad(c, cx - r * 0.38, cy - r * 0.45, r * 0.06, cx, cy, r * 1.08, [[0, pal.top], [0.42, pal.mid], [0.8, pal.shade], [1, pal.deep]]);
      c.fill();
    }
    c.save(); c.clip();
    if (shading) {
      c.fillStyle = rad(c, cx + r * 0.25, cy + r * 1.3, 0, cx + r * 0.25, cy + r * 1.3, r * 0.85, [[0, pal.night ? BOUNCE.dark : BOUNCE.light], [1, "rgba(255,255,255,0)"]]);
      c.fillRect(cx - r, cy, r * 2, r * 1.2);
    }
    if (grain) {
      const R = prng(seed * 13 + 5); c.fillStyle = pal.sh(0.13);
      for (let i = 0; i < Math.round(r * 1.3); i++) {
        const a = R() * TAU + rot, d = Math.sqrt(R()) * r * 0.92, s = 0.35 + R() * 0.7;
        c.beginPath(); c.ellipse(cx + Math.cos(a) * d, cy + Math.sin(a) * d, s * 1.4, s * 0.8, a, 0, TAU); c.fill();
      }
    }
    c.restore();
  }
  function occlusion(c, cx, cy, r, seed, ux, uy, ur, pal) {
    c.save(); blob(c, cx, cy, r, seed); c.clip();
    c.fillStyle = rad(c, ux, uy, ur * 0.15, ux, uy, ur * 1.15, [[0, pal.sh(0.42)], [1, pal.sh(0)]]);
    c.fillRect(ux - ur * 1.3, uy - ur * 1.3, ur * 2.6, ur * 2.6); c.restore();
  }
  function contact(c, x, y, rx, ry, pal, a = 0.4) {
    c.save(); c.translate(x, y); c.scale(1, ry / rx);
    c.fillStyle = rad(c, 0, 0, 0, 0, 0, rx, [[0, pal.sh(a)], [0.6, pal.sh(a * 0.4)], [1, pal.sh(0)]]);
    c.beginPath(); c.arc(0, 0, rx, 0, TAU); c.fill(); c.restore();
  }
  function coal(c, x, y, r, seed) {
    const R = prng(seed * 31 + 7); c.beginPath();
    for (let i = 0; i < 7; i++) { const a = i / 7 * TAU + R() * 0.5, k = r * (0.75 + R() * 0.4); i ? c.lineTo(x + Math.cos(a) * k, y + Math.sin(a) * k) : c.moveTo(x + Math.cos(a) * k, y + Math.sin(a) * k); }
    c.closePath(); c.fillStyle = "#1B1F25"; c.fill();
    c.fillStyle = "rgba(255,255,255,.5)"; c.beginPath(); c.arc(x - r * 0.3, y - r * 0.35, r * 0.26, 0, TAU); c.fill();
  }
  function twig(c, pts, w) {
    c.lineCap = "round"; c.lineJoin = "round";
    for (let i = 0; i < pts.length - 1; i++) { c.lineWidth = w * (1 - i / pts.length * 0.6); c.beginPath(); c.moveTo(...pts[i]); c.lineTo(...pts[i + 1]); c.stroke(); }
  }
  function arm(c, dir, x0, y0, up, pal) {
    c.save(); c.translate(x0, y0); c.scale(dir, 1); c.strokeStyle = "#5A3D2A";
    twig(c, [[0, 0], [7, -2 - up * 0.35], [14, -5 - up * 0.8], [21, -9 - up * 1.3]], 2.5);
    c.lineWidth = 1.1; c.beginPath();
    c.moveTo(8, -2.5 - up * 0.4); c.lineTo(11, -8.5 - up * 0.5); c.moveTo(21, -9 - up * 1.3); c.lineTo(26, -9.5 - up * 1.4);
    c.moveTo(21, -9 - up * 1.3); c.lineTo(23, -14 - up * 1.6); c.moveTo(15, -5.5 - up * 0.8); c.lineTo(19, -3 - up * 0.8); c.stroke();
    c.strokeStyle = "rgba(255,220,180,.28)"; c.lineWidth = 0.6; c.beginPath(); c.moveTo(1, -1); c.lineTo(14, -6 - up * 0.8); c.stroke();
    c.fillStyle = pal.top; c.beginPath(); c.ellipse(10.5, -4.6 - up * 0.6, 2.6, 1, -0.3, 0, TAU); c.fill();
    c.restore();
  }
  function carrot(c, x, y, len, ang) {
    c.save(); c.translate(x, y); c.rotate(ang);
    c.beginPath(); c.moveTo(0, -2.4); c.quadraticCurveTo(len * 0.55, -1.3, len, 0); c.quadraticCurveTo(len * 0.55, 1.6, 0, 2.4); c.closePath();
    c.fillStyle = lin(c, 0, -2.4, 0, 2.4, [[0, "#FFBE70"], [0.45, "#F07D26"], [1, "#B04E0E"]]); c.fill();
    c.strokeStyle = "rgba(120,45,8,.7)"; c.lineWidth = 0.5;
    for (const u of [0.25, 0.45, 0.66]) { const hw = 2.2 * (1 - u); c.beginPath(); c.moveTo(len * u, -hw); c.lineTo(len * u + 0.7, -hw * 0.1); c.stroke(); }
    c.restore();
  }
  function scarf(c, yN, rw, [main, dark, light]) {
    c.beginPath(); c.moveTo(-rw - 1.6, yN - 2.6); c.quadraticCurveTo(0, yN + 1.6, rw + 1.6, yN - 2.6); c.lineTo(rw + 1.2, yN + 2);
    c.quadraticCurveTo(0, yN + 6.8, -rw - 1.2, yN + 2); c.closePath();
    c.fillStyle = lin(c, -rw - 2, 0, rw + 2, 0, [[0, dark], [0.32, light], [0.68, main], [1, dark]]); c.fill();
    c.strokeStyle = "rgba(80,10,6,.45)"; c.lineWidth = 0.7; c.beginPath();
    c.moveTo(-rw + 1.5, yN - 0.4); c.quadraticCurveTo(-1, yN + 3.2, rw - 3, yN - 0.2); c.moveTo(-rw + 3.5, yN + 2.4); c.quadraticCurveTo(-1, yN + 4.6, rw - 5, yN + 2.8); c.stroke();
    const kx = rw * 0.45, ky = yN + 2.6;
    for (const [ln, wd, dx] of [[16, 4.4, 1], [12.5, 3.8, 4]]) {
      const tx = kx + dx, ty = ky + ln - Math.abs(dx) * 0.3, mx = kx + dx * 0.3, my = ky + ln * 0.5;
      c.beginPath(); c.moveTo(kx - wd / 2, ky); c.quadraticCurveTo(mx - wd / 2, my, tx - wd / 2, ty); c.lineTo(tx + wd / 2, ty + 0.6);
      c.quadraticCurveTo(mx + wd / 2, my, kx + wd / 2, ky); c.closePath();
      c.fillStyle = lin(c, kx, ky, tx, ty, [[0, main], [1, dark]]); c.fill();
      c.strokeStyle = main; c.lineWidth = 0.7; c.beginPath();
      for (let k = 0; k < 4; k++) { const fx = tx - wd / 2 + 0.5 + k * (wd - 1) / 3; c.moveTo(fx, ty + 0.2); c.lineTo(fx + dx * 0.06, ty + 2.4); }
      c.stroke();
    }
    c.fillStyle = rad(c, kx - 0.8, ky - 0.8, 0, kx, ky, 3, [[0, light], [1, dark]]);
    c.beginPath(); c.ellipse(kx, ky, 2.8, 2.3, 0, 0, TAU); c.fill();
  }
  function bucket(c, y, pal) {
    c.save(); c.translate(1.5, y); c.rotate(-0.16);
    const w0 = 8.2, w1 = 6, h = 10;
    c.beginPath(); c.moveTo(-w0, 0); c.lineTo(-w1, -h); c.lineTo(w1, -h); c.lineTo(w0, 0); c.closePath();
    c.fillStyle = lin(c, -w0, 0, w0, 0, [[0, "#38434F"], [0.28, "#93A2B3"], [0.42, "#D2DBE5"], [0.6, "#7B8A9B"], [1, "#2C3540"]]); c.fill();
    c.strokeStyle = "rgba(25,34,46,.35)"; c.lineWidth = 0.6; c.beginPath();
    c.moveTo(-w0 + 0.7, -3); c.quadraticCurveTo(0, -2, w0 - 0.7, -3); c.moveTo(-w1 - 0.6, -7.4); c.quadraticCurveTo(0, -6.5, w1 + 0.6, -7.4); c.stroke();
    c.beginPath(); c.ellipse(0, 0, w0 + 0.9, 1.8, 0, 0, TAU); c.fillStyle = "#46525F"; c.fill();
    c.fillStyle = "rgba(255,255,255,.65)"; c.beginPath(); c.moveTo(-3, -1.2); c.lineTo(-2.2, -h + 1); c.lineTo(-1.2, -h + 1); c.lineTo(-1.8, -1.2); c.fill();
    const sh = 1 + 0.8 * 3.4;
    c.beginPath(); c.moveTo(-w1 - 1, -h + 0.8); c.quadraticCurveTo(-w1 + 0.5, -h - sh * 1.15, 0, -h - sh); c.quadraticCurveTo(w1 - 0.5, -h - sh * 1.05, w1 + 1.1, -h + 1);
    c.quadraticCurveTo(0, -h + 2.2, -w1 - 1, -h + 0.8);
    c.fillStyle = lin(c, 0, -h - sh, 0, -h + 1.5, [[0, pal.top], [1, pal.shade]]); c.fill();
    c.restore();
  }
  function beanie(c, y, [main, dark, light], pal) {
    c.save(); c.translate(0.6, y); c.rotate(-0.08);
    c.beginPath(); c.moveTo(-8.4, 0); c.bezierCurveTo(-8.8, -6, -5, -10.5, 0, -10.5); c.bezierCurveTo(5, -10.5, 8.8, -6, 8.4, 0); c.closePath();
    c.fillStyle = rad(c, -3, -7, 0.5, 0, -3, 11, [[0, light], [0.55, main], [1, dark]]); c.fill();
    c.strokeStyle = D.hexA(dark, 0.55); c.lineWidth = 0.6; c.beginPath();
    for (let x = -6; x <= 6.01; x += 2.4) { c.moveTo(x, -1); c.quadraticCurveTo(x * 0.95, -6, x * 0.4, -9.6); }
    c.stroke();
    c.beginPath(); c.roundRect(-9.2, -3.2, 18.4, 4.4, 2);
    c.fillStyle = lin(c, 0, -3.2, 0, 1.2, [[0, light], [1, dark]]); c.fill();
    blob(c, 0, -12, 3, 7, 3);
    c.fillStyle = rad(c, -1, -13, 0.3, 0, -12, 3.3, [[0, pal.top], [0.7, pal.mid], [1, pal.shade]]); c.fill();
    c.restore();
  }

  // ---------- снеговик ----------
  /** Рамка битмапа снеговика относительно точки опоры (y вниз) — как snowmanBounds на Mac. */
  function snowmanBounds(d) {
    const r0 = d.tiers[0] || 1, cs = d.tierCenters, rt = d.tiers[d.tiers.length - 1] || 0;
    const topY = (cs[cs.length - 1] || 0) - rt - rt * 1.6 - 4;
    let half = r0 * 1.7 + 4;
    if (d.tiers.length >= 2) { const m = d.tiers[d.tiers.length - 2]; half = Math.max(half, m + 28 * m / 12.5 + 4); }
    return { x: -half, y: topY, w: 2 * half, h: -topY + r0 * 0.45 + 4 };
  }

  function drawSnowman(c, d, pal) {
    const R = d.tiers, Y = d.tierCenters, r0 = R[0];
    contact(c, 2 * r0 / 17, 0, r0 * 27 / 17, r0 * 6 / 17, pal, 0.42);
    if (R.length === 1) { snowBall(c, 0, Y[0], r0, d.seed + 1, pal, { grain: false }); return; }
    const top = R.length - 1, mi = R.length - 2, kH = R[top] / 9.2, kM = R[mi] / 12.5;
    for (let i = 0; i < R.length; i++) {
      if (i === mi) { c.save(); c.translate(0, Y[i]); c.scale(kM, kM); arm(c, -1, -12.5 + 2, -1, 5, pal); arm(c, 1, 12.5 - 2, -1, -1.5, pal); c.restore(); }
      snowBall(c, 0, Y[i], R[i], d.seed + 1 + i, pal);
      if (i === mi) { c.save(); c.translate(0, Y[i]); c.scale(kM, kM); coal(c, 1.2, -6, 1.9, 1); coal(c, 1.6, 0.6, 2.2, 2); coal(c, 1.3, 7, 1.7, 3); c.restore(); }
      if (i < top) occlusion(c, 0, Y[i], R[i], d.seed + 1 + i, 0, Y[i + 1] + R[i + 1] - 1, R[i + 1] * 0.9, pal);
    }
    c.save(); c.translate(0, Y[top]); c.scale(kH, kH);
    const colors = SCARF[d.scarf];
    scarf(c, 9.2 - 1.5, 9.2, colors);
    coal(c, -1.8, -2.6, 1.7, 4); coal(c, 4.4, -2.9, 1.35, 5);
    for (let i = 0; i < 5; i++) { const a = 0.45 + i * 0.55; coal(c, 1.4 + Math.cos(a) * 5.2, 0.4 + Math.sin(a) * 4.4, 0.75 + (i % 2) * 0.2, 6 + i); }
    carrot(c, 2.6, -0.2, 12, 0.1);
    if (d.hat === "bucket") bucket(c, -9.2 + 3.2, pal);
    else if (d.hat === "beanie") beanie(c, -9.2 + 4.6, colors, pal);
    c.restore();
  }

  // ---------- ёлка ----------
  const treeUnit = (d) => d.scale * C.treeHeight / 110;
  const treeBounds = (d) => { const k = treeUnit(d); return { x: -42 * k, y: -118 * k, w: 84 * k, h: 126 * k }; };

  function tierPath(c, by, hw, hh) {
    c.beginPath(); c.moveTo(0, by - hh); c.quadraticCurveTo(-hw * 0.42, by - hh * 0.38, -hw, by + 2);
    const k = Math.max(4, Math.round(hw / 5));
    for (let i = 0; i < k; i++) { const x0 = -hw + 2 * hw * i / k, x1 = -hw + 2 * hw * (i + 1) / k; c.quadraticCurveTo((x0 + x1) / 2, by - 2.6, x1, by + (i % 2 ? 2 : 3.2) * (1 - Math.abs(x1) / hw * 0.3)); }
    c.quadraticCurveTo(hw * 0.42, by - hh * 0.38, 0, by - hh); c.closePath();
    return k;
  }

  /** Огоньки ёлки в единицах макета × k (как treeLightPoints на Mac). */
  function treeLights(k) {
    const out = [];
    TREE_TIERS.forEach(([by, hw, hh], ti) => {
      const y = by - hh * 0.42, w = hw * 0.78, m = Math.max(2, Math.round(w / 7));
      for (let i = 0; i <= m; i++) {
        const u = i / m, py = (1 - u) * (1 - u) * (y - 3) + 2 * (1 - u) * u * (y + 5) + u * u * (y - 3), idx = ti * 5 + i;
        out.push({ x: lerp(-w, w, u) * k, y: py * k, col: TREE_LIGHTS[idx % TREE_LIGHTS.length], i: idx });
      }
    });
    return out;
  }

  /** Ёлка без свечения огоньков (оно мерцает в кадре): ствол, ярусы, снег на лапах, провод, лампочки, звезда. */
  function drawTree(c, d, pal) {
    const k = treeUnit(d);
    c.save(); c.scale(k, k);
    contact(c, 3, 0, 36, 7, pal, 0.45);
    c.fillStyle = lin(c, -4, 0, 4, 0, [[0, "#4A3022"], [0.4, "#7A5238"], [1, "#3B261A"]]); c.fillRect(-4, -14, 8, 14.5);
    for (const [by, hw, hh] of TREE_TIERS) {
      const n = tierPath(c, by, hw, hh);
      c.fillStyle = lin(c, -hw, 0, hw, 0, [[0, "#1F4F35"], [0.3, "#3F8758"], [0.6, "#2A6243"], [1, "#123323"]]); c.fill();
      c.save(); c.clip();
      c.fillStyle = lin(c, 0, by - hh, 0, by, [[0, "rgba(4,18,10,.45)"], [0.45, "rgba(4,18,10,0)"]]); c.fillRect(-hw, by - hh, hw * 2, hh + 4);
      c.strokeStyle = "rgba(8,30,18,.35)"; c.lineWidth = 0.7; c.beginPath();
      for (let i = 1; i < n; i++) { const ex = -hw + 2 * hw * i / n; c.moveTo(ex * 0.15, by - hh * 0.55); c.lineTo(ex * 0.92, by); }
      c.stroke();
      c.strokeStyle = "rgba(140,210,160,.18)"; c.beginPath();
      for (let i = 1; i < n; i += 2) { const ex = -hw + 2 * hw * i / n; c.moveTo(ex * 0.2, by - hh * 0.5); c.lineTo(ex * 0.85, by - 1.5); }
      c.stroke(); c.restore();
      for (let i = 0; i < n; i++) {
        if ((i * 7 + Math.floor(hw)) % 3 === 2) continue;
        const x0 = -hw + 2 * hw * i / n + 1.2, x1 = -hw + 2 * hw * (i + 1) / n - 1.2, mx = (x0 + x1) / 2;
        const yy = by + (i % 2 ? 0.6 : 1.4) * (1 - Math.abs(mx) / hw * 0.3), hh2 = 2.6 + ((i * 5 + Math.floor(hw)) % 3);
        c.beginPath(); c.moveTo(x0, yy); c.quadraticCurveTo(mx - 1, yy - hh2 * 1.5, x1, yy - 0.4); c.quadraticCurveTo(x1 + 0.6, yy + 1.6, mx, yy + 1.2);
        c.quadraticCurveTo(x0 - 0.6, yy + 1.8, x0, yy);
        c.fillStyle = lin(c, 0, yy - hh2, 0, yy + 1.5, [[0, pal.top], [1, pal.shade]]); c.fill();
      }
    }
    c.strokeStyle = "rgba(30,40,30,.55)"; c.lineWidth = 0.6; c.beginPath();
    for (const [by, hw, hh] of TREE_TIERS) { const y = by - hh * 0.42, w = hw * 0.78; c.moveTo(-w, y - 3); c.quadraticCurveTo(0, y + 5, w, y - 3); }
    c.stroke();
    for (const l of treeLights(1)) {
      c.fillStyle = l.col; c.beginPath(); c.arc(l.x, l.y + 0.6, 1.6, 0, TAU); c.fill();
      c.fillStyle = "rgba(255,255,255,.85)"; c.beginPath(); c.arc(l.x - 0.4, l.y + 0.2, 0.6, 0, TAU); c.fill();
    }
    c.beginPath();
    for (let i = 0; i < 10; i++) { const a = -Math.PI / 2 + i * Math.PI / 5, rr = i % 2 ? 2.6 : 6.2; c.lineTo(Math.cos(a) * rr, STAR_Y + Math.sin(a) * rr); }
    c.closePath();
    c.fillStyle = rad(c, -1, STAR_Y - 1.5, 0, 0, STAR_Y, 6.5, [[0, "#FFF6C8"], [0.5, "#FFC93D"], [1, "#D88A12"]]); c.fill();
    c.restore();
  }

  // ---------- кэш тел и кадр ----------
  const bodyCache = new Map(); // id → { key, canvas, b }
  function bodyOf(d, pal, scale) {
    const shape = d.kind === "snowman" ? "s:" + d.tiers.map((r) => Math.round(r * 4)).join(",") : "t:" + Math.round(d.scale * 100);
    const key = `${shape}:${d.seed}:${pal.night}:${scale}`;
    const hit = bodyCache.get(d.id);
    if (hit && hit.key === key) return hit;
    const b = d.kind === "tree" ? treeBounds(d) : snowmanBounds(d);
    const pw = Math.max(1, Math.ceil(b.w * scale)), ph = Math.max(1, Math.ceil(b.h * scale));
    const cv = typeof OffscreenCanvas === "function" ? new OffscreenCanvas(pw, ph) : Object.assign(document.createElement("canvas"), { width: pw, height: ph });
    const c = cv.getContext("2d");
    c.scale(scale, scale); c.translate(-b.x, -b.y);
    if (d.kind === "tree") drawTree(c, d, pal); else drawSnowman(c, d, pal);
    const out = { key, canvas: cv, b };
    bodyCache.set(d.id, out);
    return out;
  }

  /** След кома: полоса примятого снега по верху земли. */
  function drawTrail(c, scene, pal) {
    const tr = scene.decor.trail;
    if (tr.length < 2) return;
    const top = (x) => scene.surfaceTop("ground", x);
    c.fillStyle = pal.sh(0.13);
    let run = [];
    const flush = () => {
      if (run.length >= 2) {
        const pts = run.slice().sort((a, b) => a.x - b.x);
        c.beginPath(); c.moveTo(pts[0].x, top(pts[0].x) + 0.6);
        for (const p of pts.slice(1)) c.lineTo(p.x, top(p.x) + 0.6);
        for (let i = pts.length - 1; i >= 0; i--) c.lineTo(pts[i].x, top(pts[i].x) + 1 + pts[i].width * 0.75);
        c.closePath(); c.fill();
      }
      run = [];
    };
    for (const p of tr) { if (run.length && Math.abs(run[run.length - 1].x - p.x) > 8) flush(); run.push(p); }
    flush();
  }

  /** Все декорации сцены. T — время сцены (мерцание), scale — пикселей на DIP (битмапы тел). */
  function drawDecor(c, scene, pal, S, T, calm, dark, scale, now) {
    const items = scene.decor.items;
    const live = new Set(items.map((d) => d.id));
    for (const id of bodyCache.keys()) if (!live.has(id)) bodyCache.delete(id);
    if (scene.decor.trail.length) drawTrail(c, scene, pal);
    for (const d of items) {
      if (d.hidden) continue;
      const melt = d.melt != null ? ease(D.clamp((now - d.melt) / C.decorMeltSeconds, 0, 1)) : 0;
      if (melt >= 1) continue;
      const body = bodyOf(d, pal, scale), b = body.b;
      c.save();
      c.translate(d.x, d.y);
      if (melt > 0) { c.globalAlpha = 1 - melt; c.scale(1 + 0.15 * melt, 1 - 0.85 * melt); }
      c.drawImage(body.canvas, b.x, b.y, b.w, b.h);
      if (d.isBall) { // зерно крутится вместе с комом
        const r = d.tiers[0], cy = d.tierCenters[0];
        c.translate(0, cy); c.rotate(d.roll);
        snowBall(c, 0, 0, r, d.seed + 1, pal, { shading: false });
      } else if (d.kind === "tree") {
        const k = treeUnit(d);
        c.globalCompositeOperation = dark ? "lighter" : "source-over";
        for (const l of treeLights(k)) {
          const br = calm ? 0.85 : 0.55 + 0.45 * (0.5 + 0.5 * Math.sin(T * 2.1 + l.i * 1.9)), rr = (dark ? 10 : 7) * k * (0.75 + 0.35 * br);
          c.globalAlpha = (dark ? 0.95 : 0.6) * br * (1 - melt);
          c.drawImage(D.glow(S, l.col), l.x - rr, l.y - rr, rr * 2, rr * 2);
        }
        c.globalAlpha = (dark ? 1 : 0.7) * (calm ? 1 : 0.8 + 0.2 * Math.sin(T * 2.6)) * (1 - melt);
        c.drawImage(D.glow(S, "#FFD66B"), -16 * k, STAR_Y * k - 16 * k, 32 * k, 32 * k);
      }
      c.restore();
    }
  }

  root.WinterDecorDraw = { drawDecor, drawSnowman, drawTree, snowmanBounds, treeBounds, treeLights, snowBall };
})(globalThis);
