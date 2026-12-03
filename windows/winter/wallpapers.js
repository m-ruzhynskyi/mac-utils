"use strict";
// Обои «Зимы» для Windows-версии: восемь своих зимних пейзажей, нарисованных кодом (без картинок и шрифтов).
// Язык тот же, что у макета v6 (.audit/winter-design/winter-mockup.html): мягко, спокойно, чуть живописно;
// тёмные — глубокое синее ночное небо, светлые — бледно-голубое небо и белый снег.
// Композиция — в долях ширины/высоты (линия горизонта, места предметов), размеры предметов — в единице U,
// поэтому кадр держится на 16:9, 16:10, 21:9, 32:9 и портретном 9:16. Всё детерминировано (свой prng на обои),
// в конце — лёгкое зерно, чтобы градиенты не расслаивались на полосы.
// Центр-верх кадра оставлен спокойным (там окна), внизу нет ничего важного (там панель задач).
(function (root) {
  const TAU = Math.PI * 2;
  const clamp = (v, a, b) => (v < a ? a : v > b ? b : v);
  const W0 = root.WinterDraw;
  const prng = W0 && W0.prng ? W0.prng : (s) => { s = Math.floor(Math.abs(s)) % 2147483646 + 1; return () => (s = s * 16807 % 2147483647) / 2147483647; };
  const lerp = (a, b, t) => a + (b - a) * t;
  const sstep = (a, b, x) => { const t = clamp((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t); };

  // ---------- цвет ----------
  const hx = (s) => { const n = parseInt(s.slice(1), 16); return [n >> 16, (n >> 8) & 255, n & 255]; };
  const C = (c) => (typeof c === "string" ? hx(c) : c);
  const mix = (a, b, t) => { a = C(a); b = C(b); return [lerp(a[0], b[0], t), lerp(a[1], b[1], t), lerp(a[2], b[2], t)]; };
  const css = (c, a = 1) => { c = C(c); return `rgba(${Math.round(c[0])},${Math.round(c[1])},${Math.round(c[2])},${a})`; };

  /** Вертикальный градиент: stops = [[доля, цвет, прозрачность?], ...]. */
  function vgrad(c, y0, y1, stops) {
    const g = c.createLinearGradient(0, y0, 0, y1);
    for (const [t, col, a] of stops) g.addColorStop(clamp(t, 0, 1), css(col, a === undefined ? 1 : a));
    return g;
  }

  /** Мягкое пятно света с гауссовым спадом; sx/sy вытягивают его в эллипс. */
  function glow(c, x, y, r, col, a, sx = 1, sy = 1, op) {
    if (r <= 0 || a <= 0) return;
    c.save(); c.translate(x, y); c.scale(sx, sy);
    const g = c.createRadialGradient(0, 0, 0, 0, 0, r);
    for (let i = 0; i <= 10; i++) { const t = i / 10; g.addColorStop(t, css(col, a * Math.exp(-t * t * 4) * (1 - t * t))); }
    if (op) c.globalCompositeOperation = op;
    c.fillStyle = g; c.fillRect(-r, -r, r * 2, r * 2);
    c.restore();
  }

  // ---------- шум ----------
  /** Гладкий одномерный шум значений в [-1, 1]. */
  function noise1(seed) {
    const r = prng(seed), T = new Float32Array(512);
    for (let i = 0; i < 512; i++) T[i] = r() * 2 - 1;
    return (x) => { const i = Math.floor(x), f = x - i, s = f * f * (3 - 2 * f), a = T[i & 511], b = T[(i + 1) & 511]; return a + (b - a) * s; };
  }
  /** Сумма октав шума; результат примерно в [-1, 1]. */
  function fbm(seed, oct = 4, gain = 0.5) {
    const ns = []; for (let k = 0; k < oct; k++) ns.push(noise1(seed * 31 + k * 977 + 5));
    let norm = 0, a = 1; for (let k = 0; k < oct; k++) { norm += a; a *= gain; }
    return (x) => { let v = 0, amp = 1, f = 1; for (let k = 0; k < oct; k++) { v += ns[k](x * f) * amp; amp *= gain; f *= 2.07; } return v / norm * 1.6; };
  }

  // ---------- холсты ----------
  const canvasOf = (w, h) => {
    if (typeof OffscreenCanvas === "function") return new OffscreenCanvas(w, h);
    const c = document.createElement("canvas"); c.width = w; c.height = h; return c;
  };

  /** Мягкий слой: рисуем в уменьшенный холст (1 px ≈ 3U), размываем и растягиваем на кадр. blurU — размытие в U. */
  function soft(S, draw, blurU = 0, alpha = 1, op) {
    if (!blurU) { // без размытия уменьшенный холст не нужен — рисуем прямо в кадр
      S.c.save(); S.c.globalAlpha = alpha; if (op) S.c.globalCompositeOperation = op; draw(S.c); S.c.restore();
      return;
    }
    const k = Math.max(1, S.U * 3), lw = Math.max(2, Math.ceil(S.w / k)), lh = Math.max(2, Math.ceil(S.h / k));
    const cv = canvasOf(lw, lh), x = cv.getContext("2d");
    x.scale(lw / S.w, lh / S.h);
    draw(x);
    let src = cv;
    const bp = blurU * S.U / k;
    if (bp > 0.3) {
      const cv2 = canvasOf(lw, lh), x2 = cv2.getContext("2d");
      if ("filter" in x2) { x2.filter = `blur(${bp.toFixed(2)}px)`; x2.drawImage(cv, 0, 0); src = cv2; }
    }
    const c = S.c;
    c.save(); c.globalAlpha = alpha; if (op) c.globalCompositeOperation = op;
    c.imageSmoothingEnabled = true; c.imageSmoothingQuality = "high";
    c.drawImage(src, 0, 0, S.w, S.h);
    c.restore();
  }

  // ---------- общие мотивы ----------
  /** Силуэт по линии y = f(x) с заливкой вниз до bottom. */
  function ridgePath(c, S, f, bottom) {
    const st = Math.max(1.5, S.w / 1100);
    c.beginPath(); c.moveTo(-4, bottom === undefined ? S.h + 4 : bottom);
    for (let x = -4; x <= S.w + st; x += st) c.lineTo(x, f(x));
    c.lineTo(S.w + 4 + st, bottom === undefined ? S.h + 4 : bottom); c.closePath();
  }
  function ridgeLine(c, S, f, dy = 0) {
    const st = Math.max(1.5, S.w / 1100);
    c.beginPath(); c.moveTo(-4, f(-4) + dy);
    for (let x = -4 + st; x <= S.w + st; x += st) c.lineTo(x, f(x) + dy);
  }
  /** Верх линии на отрезке (минимальный y). */
  function ridgeTop(S, f) { let m = Infinity; const st = Math.max(4, S.w / 300); for (let x = 0; x <= S.w; x += st) m = Math.min(m, f(x)); return m; }

  /** Холм/слой: заливка градиентом от гребня вниз, мягкая подсветка кромки. */
  function hill(S, f, top, bot, rim) {
    const c = S.c, y0 = ridgeTop(S, f);
    ridgePath(c, S, f);
    c.fillStyle = vgrad(c, y0, Math.max(y0 + 1, rim && rim.y1 ? rim.y1 : S.h), [[0, top], [1, bot]]);
    c.fill();
    if (!rim) return;
    c.save(); ridgePath(c, S, f); c.clip();
    const g = c.createLinearGradient(0, 0, S.w, 0);
    for (const [t, a] of rim.across || [[0, 1], [1, 1]]) g.addColorStop(t, css(rim.col, rim.a * a));
    c.strokeStyle = g; c.lineJoin = "round";
    ridgeLine(c, S, f, rim.w * S.U * 0.9); c.lineWidth = rim.w * S.U * 2.2; c.globalAlpha = 0.35; c.stroke();
    ridgeLine(c, S, f, 0.6 * S.U); c.lineWidth = 1.2 * S.U; c.globalAlpha = 0.6; c.stroke();
    c.restore();
  }

  /** Звёзды: плотность на тысячу U², гаснут к низу области. */
  function stars(S, R, y0, y1, dens, col = [236, 242, 255], avoid) {
    const c = S.c, n = Math.round(S.w * (y1 - y0) / (S.U * S.U) * dens / 1000);
    for (let i = 0; i < n; i++) {
      const x = R() * S.w, y = y0 + Math.pow(R(), 1.2) * (y1 - y0), m = R(), tw = R();
      let a = (0.25 + 0.75 * tw) * (1 - sstep(0.45, 1, (y - y0) / (y1 - y0)));
      if (avoid) a *= avoid(x, y);
      if (a < 0.03) continue;
      const r = S.U * (0.45 + Math.pow(m, 7) * 1.25);
      c.fillStyle = css(col, a); c.beginPath(); c.arc(x, y, r, 0, TAU); c.fill();
      if (m > 0.965) glow(c, x, y, r * 7, col, a * 0.3);
    }
  }

  /** Луна: ореол, диск с мягкой подсветкой и неяркими «морями». */
  function moon(S, R, x, y, r) {
    const c = S.c;
    glow(c, x, y, r * 16, [120, 150, 210], 0.16);
    glow(c, x, y, r * 6, [180, 200, 240], 0.22);
    glow(c, x, y, r * 2.2, [225, 232, 250], 0.35);
    const g = c.createRadialGradient(x - r * 0.35, y - r * 0.4, r * 0.1, x, y, r);
    g.addColorStop(0, "#FFFDF4"); g.addColorStop(0.6, "#EEEBDF"); g.addColorStop(0.92, "#D9D9D2"); g.addColorStop(1, "#C8CCD2");
    c.fillStyle = g; c.beginPath(); c.arc(x, y, r, 0, TAU); c.fill();
    c.save(); c.beginPath(); c.arc(x, y, r, 0, TAU); c.clip();
    for (let i = 0; i < 7; i++) {
      const a = R() * TAU, d = Math.sqrt(R()) * r * 0.65;
      glow(c, x + Math.cos(a) * d, y + Math.sin(a) * d, r * (0.18 + R() * 0.3), [150, 150, 160], 0.22 + R() * 0.12, 1, 0.8 + R() * 0.3);
    }
    c.restore();
  }

  /**
   * Ель: ярусы поникших лап, на каждой лапе — шапка снега.
   * o: body/bodyLit — тень и освещённая сторона хвои, snow/snowSh — снег на свету и в тени, snowAmt 0..1, light −1/1, slim.
   */
  function spruce(S, R, x, by, H, o) {
    if (H < 20 * S.U) return spruceFar(S, R, x, by, H, o);
    const c = S.c, U = S.U;
    const Wd = H * (o.slim || 0.27), top = by - H, lean = (R() - 0.5) * H * 0.03, lt = o.light || 1;
    const amt = o.snowAmt === undefined ? 1 : o.snowAmt;
    const xc = (t) => x + lean * (1 - t);
    const bodyC = [css(mix(o.body, "#000", 0.12)), css(o.body), css(mix(o.body, o.bodyLit, 0.5)), css(o.bodyLit)];
    // сердцевина и ствол
    c.fillStyle = css(mix(o.body, "#000", 0.2));
    c.fillRect(x - Wd * 0.05, by - H * 0.08, Wd * 0.1, H * 0.09);
    c.fillStyle = bodyC[1];
    c.beginPath(); c.moveTo(x + lean, top - H * 0.015); c.lineTo(x + Wd * 0.12, by - H * 0.07); c.lineTo(x - Wd * 0.12, by - H * 0.07); c.closePath(); c.fill();
    // ветви: сверху вниз по стволу, чередуя стороны; рисуем тоже сверху вниз — нижняя лапа прячет бахрому верхней, снег на лапах остаётся виден
    const m = Math.round(clamp(H / (3.4 * U), 14, 64)), B = [];
    for (let j = 0; j < m; j++) {
      const t = clamp((j + 0.3 + R() * 0.7) / m, 0.02, 0.99), s = (j % 2 ? 1 : -1) * (R() < 0.12 ? -1 : 1);
      const L = Wd * Math.pow(t, 0.88) * (1 - 0.1 * t * t) * (0.72 + 0.5 * R()) + H * 0.02;
      const y = top + H * (0.025 + 0.9 * t), droop = 0.16 + 0.32 * t + 0.12 * R();
      const th = H * (0.018 + 0.03 * t) * (0.75 + 0.5 * R());
      B.push({ t, s, L, y, droop, th, x0: xc(t) });
    }
    const pt = (b, u, up) => { // точка на верхней (up) или нижней кромке лапы, u — доля длины
      const x0 = b.x0, y0 = b.y, tx = x0 + b.s * b.L, ty = y0 + b.L * b.droop;
      const cx = x0 + b.s * b.L * 0.55, cy = up ? y0 - b.th * 0.25 + b.L * b.droop * 0.12 : y0 + b.th + b.L * b.droop * 0.6;
      const sy = up ? y0 - b.th * 0.35 : y0 + b.th, v = 1 - u;
      return [v * v * x0 + 2 * v * u * cx + u * u * tx, v * v * sy + 2 * v * u * cy + u * u * ty];
    };
    for (let j = 0; j < B.length; j++) {
      const b = B[j], lit = b.s === lt;
      c.beginPath();
      let p = pt(b, 0, true); c.moveTo(p[0], p[1]);
      for (let k = 1; k <= 8; k++) { p = pt(b, k / 8, true); c.lineTo(p[0], p[1]); }
      // нижняя кромка — бахрома свисающей хвои
      const K = 10;
      for (let k = K; k >= 0; k--) {
        const u = k / K, q = pt(b, u, false), dn = (k % 2 ? 0.55 : 0.1) * b.th * (0.4 + 0.6 * u) * (0.6 + 0.7 * R());
        c.lineTo(q[0] + b.s * b.th * 0.1, q[1] + dn);
      }
      c.closePath();
      c.fillStyle = bodyC[lit ? (R() < 0.5 ? 3 : 2) : (R() < 0.5 ? 1 : 0)]; c.fill();
      // снег на лапе: линза по верхней кромке, не до самого ствола
      if (amt <= 0 || R() > 0.7 + 0.3 * Math.min(1, amt)) continue;
      const u0 = 0.04 + 0.22 * R(), u1 = 0.86 + 0.12 * R(), sn = H * 0.017 * Math.pow(amt, 1.3) * (0.55 + 0.8 * R()) * (0.5 + 0.6 * b.t);
      const Pt = [], Pb = [];
      for (let k = 0; k <= 10; k++) {
        const u = lerp(u0, u1, k / 10), e = Math.pow(Math.sin(Math.PI * k / 10), 0.65), q = pt(b, u, true);
        Pt.push([q[0], q[1] - sn * e]); Pb.push([q[0], q[1] + sn * (0.3 + 0.25 * amt) * e]);
      }
      c.beginPath(); c.moveTo(Pt[0][0], Pt[0][1]);
      for (let k = 1; k < Pt.length - 1; k++) c.quadraticCurveTo(Pt[k][0], Pt[k][1], (Pt[k][0] + Pt[k + 1][0]) / 2, (Pt[k][1] + Pt[k + 1][1]) / 2);
      c.lineTo(Pt[10][0], Pt[10][1]);
      for (let k = 9; k >= 0; k--) c.lineTo(Pb[k][0], Pb[k][1]);
      c.closePath();
      c.fillStyle = css(lit ? o.snow : o.snowSh); c.fill();
    }
  }

  /** Дальняя ель: простой зубчатый силуэт, снег — светлая кромка ярусов. */
  function spruceFar(S, R, x, by, H, o) {
    const c = S.c, n = Math.round(clamp(3 + H / (4 * S.U), 4, 9)), Wd = H * (o.slim || 0.27) * 0.95, top = by - H;
    c.beginPath(); c.moveTo(x, top);
    const tips = [];
    for (let i = 0; i < n; i++) {
      const t = (i + 1) / n, y = top + H * 0.92 * t, ww = Wd * Math.pow(t, 0.9) * (0.8 + 0.35 * R()) + H * 0.02;
      tips.push([ww, y, Wd * Math.pow(t, 0.9) * 0.4]);
    }
    for (let i = 0; i < n; i++) { const [ww, y, ni] = tips[i]; c.lineTo(x - ww, y); if (i < n - 1) c.lineTo(x - ni, y - H * 0.03); }
    c.lineTo(x - Wd * 0.08, by); c.lineTo(x + Wd * 0.08, by);
    for (let i = n - 1; i >= 0; i--) { const [ww, y, ni] = tips[i]; if (i < n - 1) c.lineTo(x + ni, y - H * 0.03); c.lineTo(x + ww * (0.9 + 0.2 * R()), y); }
    c.closePath(); c.fillStyle = css(o.body); c.fill();
    const amt = o.snowAmt === undefined ? 1 : o.snowAmt;
    if (amt <= 0 || H < 8 * S.U) return;
    c.strokeStyle = css(mix(o.body, o.snow, 0.75)); c.lineWidth = Math.max(0.6, H * 0.025 * amt); c.beginPath();
    for (let i = 0; i < n - 1; i++) { const [ww, y, ni] = tips[i]; c.moveTo(x - ni * 0.9, y - H * 0.03 - H * 0.005); c.lineTo(x - ww * 0.92, y - H * 0.004); c.moveTo(x + ni * 0.9, y - H * 0.035); c.lineTo(x + ww * 0.85, y - H * 0.004); }
    c.stroke();
  }

  /** Ряд елей вдоль линии f(x): шаг и высоты в U, рисуются от дальних к ближним. */
  function forest(S, R, f, o) {
    const T = [];
    for (let x = (o.x0 === undefined ? -20 * S.U : o.x0); x < (o.x1 === undefined ? S.w + 20 * S.U : o.x1); x += S.U * o.gap * (0.45 + R() * 1.1)) {
      if (o.keep && R() > o.keep(x)) continue;
      const H = S.U * lerp(o.hMin, o.hMax, Math.pow(R(), o.hPow || 1.6)) * (o.hMul ? o.hMul(x) : 1);
      T.push({ x, H, dy: R() * (o.jitter || 0) * S.U, seed: R() * 1e9 });
    }
    T.sort((a, b) => a.dy - b.dy);
    for (const t of T) spruce(S, prng(t.seed), t.x, f(t.x) + t.dy + t.H * 0.02, t.H, o);
  }

  /**
   * Снежный слой с низким светилом: заливка, тени от гребней (поле высот, просмотр лучом от светила),
   * свет на склонах, обращённых к светилу, и светлая кромка. Свет считается в уменьшенном буфере и кладётся в клипе силуэта.
   * o: top, bot — заливка; sh, shA — цвет и сила тени; warm, wA — свет; sun: +1 справа / −1 слева; tan — наклон луча; depth — в U.
   */
  function snowLayer(S, f, yk, o) {
    const { c, w, h, U } = S;
    const k = Math.max(1, U * 2), lw = Math.ceil(w / k) + 2, Y = new Float32Array(lw);
    let ymin = Infinity;
    for (let i = 0; i < lw; i++) { Y[i] = f(i * k); if (Y[i] < ymin) ymin = Y[i]; }
    const fy = (x) => { const p = x / k, i = clamp(Math.floor(p), 0, lw - 2), t = clamp(p - i, 0, 1); return Y[i] + (Y[i + 1] - Y[i]) * t; };
    ridgePath(c, S, fy);
    c.fillStyle = vgrad(c, ymin, Math.max(ymin + 1, o.y1 || yk + h * 0.15), [[0, o.top], [1, o.bot]]); c.fill();
    // тени: идём от светила, держим линию луча
    const shd = new Float32Array(lw), lit = new Float32Array(lw), drop = (o.tan || 0.15) * k, soft = 5 * U;
    let line = -Infinity;
    for (let n = 0; n < lw; n++) {
      const i = o.sun > 0 ? lw - 1 - n : n, H = -Y[i];
      line = Math.max(line - drop, H);
      shd[i] = clamp((line - H) / soft, 0, 1);
      const a = Y[clamp(i - 1, 0, lw - 1)], b = Y[clamp(i + 1, 0, lw - 1)];
      lit[i] = clamp(o.sun * (b - a) / (2 * k) * (o.gain || 4), -1, 1); // >0 — склон смотрит на светило
    }
    const depth = (o.depth || 26) * U, rows = Math.ceil((yk - ymin + depth * 4) / k) + 2, j0 = Math.floor(ymin / k);
    const cv = canvasOf(lw, rows), x2 = cv.getContext("2d"), im = x2.createImageData(lw, rows), d = im.data;
    const sh = C(o.sh), wm = C(o.warm || [255, 255, 255]), shA = o.shA === undefined ? 0.6 : o.shA, wA = o.wA === undefined ? 0.4 : o.wA;
    // свет и тень по столбцам; вглубь склона они расплываются вширь (конусом), чтобы не было вертикальных полос
    const PS = new Float64Array(lw + 1), PW = new Float64Array(lw + 1);
    for (let i = 0; i < lw; i++) {
      PS[i + 1] = PS[i] + Math.max(shd[i], clamp(-lit[i] * 1.4, 0, 1) * 0.8);
      PW[i + 1] = PW[i] + Math.max(0, lit[i]) * (1 - shd[i]);
    }
    const spread = (o.spread || 0.7);
    for (let i = 0; i < lw; i++) {
      for (let j = 0; j < rows; j++) {
        const dy = (j0 + j) * k - Y[i]; if (dy < -8 * k) continue;
        const e = Math.max(0, dy), r = Math.min(80, 1 + Math.round(e / k * spread)), a0 = Math.max(0, i - r), a1 = Math.min(lw, i + r + 1), n = a1 - a0;
        const sv = (PS[a1] - PS[a0]) / n, wv = (PW[a1] - PW[a0]) / n;
        const sa = shA * sv * Math.exp(-e / (depth * 1.6)), wa = wA * wv * Math.exp(-e / (depth * 0.7));
        const A = sa + wa; if (A < 0.004) continue;
        const p = (j * lw + i) * 4;
        d[p] = (sh[0] * sa + wm[0] * wa) / A; d[p + 1] = (sh[1] * sa + wm[1] * wa) / A; d[p + 2] = (sh[2] * sa + wm[2] * wa) / A; d[p + 3] = Math.min(255, A * 255);
      }
    }
    x2.putImageData(im, 0, 0);
    let src = cv;
    if ("filter" in x2) { const cv2 = canvasOf(lw, rows), x3 = cv2.getContext("2d"); x3.filter = `blur(${(o.blur || 2).toFixed(1)}px)`; x3.drawImage(cv, 0, 0); src = cv2; }
    c.save(); ridgePath(c, S, fy); c.clip();
    c.imageSmoothingEnabled = true; c.imageSmoothingQuality = "high";
    c.drawImage(src, 0, 0, lw, rows, 0, j0 * k, lw * k, rows * k);
    // кромка: ярче на свету, плавно гаснет в тени (уровни прозрачности — отдельными путями)
    if (o.rim) {
      c.lineWidth = 1.2 * U; c.lineCap = "round";
      const lv = new Uint8Array(lw);
      for (let i = 0; i < lw; i++) {
        let v = 0; for (let q = -3; q <= 3; q++) { const ii = clamp(i + q, 0, lw - 1); v += (1 - shd[ii]) * clamp(0.55 + lit[ii], 0, 1); }
        lv[i] = Math.round(v / 7 * 5);
      }
      for (let L = 1; L <= 5; L++) {
        c.beginPath(); let on = false;
        for (let i = 0; i < lw; i++) {
          if (lv[i] === L || (on && lv[i - 1] === L)) { if (!on) { c.moveTo(i * k, Y[i] + 0.6 * U); on = true; } else c.lineTo(i * k, Y[i] + 0.6 * U); }
          if (lv[i] !== L) on = false;
        }
        c.strokeStyle = css(o.rim, (o.rimA || 0.85) * L / 5); c.stroke();
      }
    }
    c.restore();
    return fy;
  }

  /** Блёстки на снегу: крошечные точки с редким крестиком. */
  function sparkles(S, R, n, area, col, aMax) {
    const c = S.c;
    for (let i = 0; i < n; i++) {
      const p = area(R(), R()); if (!p) continue;
      const a = aMax * p[2] * (0.3 + 0.7 * R()), r = S.U * (0.4 + R() * 0.7);
      c.fillStyle = css(col, a); c.beginPath(); c.arc(p[0], p[1], r, 0, TAU); c.fill();
      if (R() < 0.08) {
        c.strokeStyle = css(col, a * 0.6); c.lineWidth = 0.5 * S.U; const L = r * 4;
        c.beginPath(); c.moveTo(p[0] - L, p[1]); c.lineTo(p[0] + L, p[1]); c.moveTo(p[0], p[1] - L); c.lineTo(p[0], p[1] + L); c.stroke();
      }
    }
  }

  // ---------- зерно ----------
  /** Лёгкое треугольное зерно ±amp уровней: убирает полосы на градиентах; полосами по высоте, чтобы не держать весь кадр. */
  function grain(c, w, h, amp, seed) {
    const SH = 96;
    for (let y0 = 0; y0 < h; y0 += SH) {
      const hh = Math.min(SH, h - y0), im = c.getImageData(0, y0, w, hh), d = im.data;
      let s = ((seed * 2654435761) ^ (y0 * 40503 + 0x9E3779B9)) | 0; if (!s) s = 1;
      const k = amp / 255;
      for (let i = 0; i < d.length; i += 4) {
        s ^= s << 13; s ^= s >>> 17; s ^= s << 5;
        const n = ((s & 255) + ((s >>> 8) & 255) - 255) * k, m = (((s >>> 16) & 255) - 127.5) * k * 0.35;
        d[i] += n + m; d[i + 1] += n; d[i + 2] += n - m;
      }
      c.putImageData(im, 0, y0);
    }
  }

  // ============================================================
  // 1. Вечерние холмы — слои снежных холмов, сумеречный градиент, первые звёзды.
  function eveningHills(S) {
    const { c, w, h, U, R } = S, hz = h * 0.62;
    c.fillStyle = vgrad(c, 0, hz, [[0, "#0B1430"], [0.3, "#16224A"], [0.55, "#2C3466"], [0.74, "#5A5486"], [0.88, "#A27C9A"], [1, "#E6AE96"]]);
    c.fillRect(0, 0, w, h);
    glow(c, w * 0.3, hz, Math.max(w, h) * 0.5, [255, 186, 150], 0.32, 1.5, 0.42);
    glow(c, w * 0.3, hz, Math.max(w, h) * 0.22, [255, 214, 178], 0.3, 1.6, 0.4);
    stars(S, R, 0, hz * 0.55, 0.3);
    glow(c, w * 0.16, h * 0.27, 10 * U, [255, 240, 220], 0.5); // вечерняя звезда
    c.fillStyle = "rgba(255,246,232,.95)"; c.beginPath(); c.arc(w * 0.16, h * 0.27, 1.6 * U, 0, TAU); c.fill();

    // дальние слои — плоские в дымке, ближние — объёмные: заря слева греет склоны, правые склоны в сиреневой тени
    const L = [
      { y: hz - 0.015 * h, a: 0.045, sc: 380, top: "#8E7FA4", bot: "#776E98", rimA: 0.4 },
      { y: hz + 0.045 * h, a: 0.055, sc: 330, top: "#6F6B93", bot: "#5A5884", rimA: 0.4 },
      { y: hz + 0.13 * h, a: 0.07, sc: 420, top: "#5A5E88", bot: "#454A74" },
      { y: hz + 0.23 * h, a: 0.075, sc: 560, top: "#4A507A", bot: "#363C64" },
      { y: hz + 0.33 * h, a: 0.05, sc: 820, top: "#41486F", bot: "#2C3254" },
    ];
    L.forEach((l, k) => {
      const f0 = fbm(101 + k * 13, 3), edge = (x) => Math.pow(Math.abs(x / w - 0.5) * 2, 2);
      const f = (x) => l.y - h * l.a * (0.55 + 0.6 * f0(x / (l.sc * U))) - h * 0.03 * edge(x) * (k < 4 ? 1 : 0.5);
      if (k === 1 || k === 2) {
        forest(S, R, f, { gap: 9 - k * 2, hMin: 6 + k * 3, hMax: 14 + k * 6, keep: (x) => (0.5 + 0.5 * Math.sin(x / (U * 140) + k * 2)) > 0.62 ? 0.9 : 0.03,
          body: mix(l.top, "#1B2040", 0.5), bodyLit: mix(l.top, "#1B2040", 0.38), snowAmt: 0, jitter: 3 });
      }
      let fy = f;
      if (k < 2) hill(S, f, l.top, l.bot, { col: [255, 205, 180], a: l.rimA, w: 3, across: [[0, 1], [0.35, 0.9], [0.7, 0.45], [1, 0.25]] });
      else fy = snowLayer(S, f, l.y, { top: l.top, bot: l.bot, sh: "#1E2148", shA: 0.5, warm: [255, 190, 170], wA: 0.32 - k * 0.04, sun: -1, tan: 0.12, depth: 30 + k * 8, gain: 4, rim: [255, 214, 196], rimA: 0.55 });
      if (k === 3) { // группа елей на ближнем холме слева
        for (const [fx, fh] of [[0.1, 0.17], [0.135, 0.12], [0.165, 0.2], [0.2, 0.1]]) {
          const bx = fx * w;
          spruce(S, prng(fx * 1e5 + 17), bx, fy(bx) + h * 0.015, fh * 1000 * U, { body: "#1C2042", bodyLit: "#2A2D55", snow: "#C9A9BF", snowSh: "#5E5A86", snowAmt: 0.75, light: -1 });
        }
      }
      // дымка у подножия слоя
      c.fillStyle = vgrad(c, l.y - h * 0.02, l.y + h * 0.06, [[0, [150, 140, 190], 0], [0.5, [150, 140, 190], 0.07], [1, [150, 140, 190], 0]]);
      c.fillRect(0, l.y - h * 0.02, w, h * 0.08);
    });
  }

  // ============================================================
  // 2. Ельник под луной — силуэты елей со снегом на лапах, луна, лунный свет на снегу.
  function moonForest(S) {
    const { c, w, h, U, R } = S, hz = h * 0.66, mx = w * 0.76, my = h * 0.2;
    c.fillStyle = vgrad(c, 0, hz, [[0, "#070D1A"], [0.45, "#0F1A33"], [0.85, "#1A2A47"], [1, "#22355A"]]);
    c.fillRect(0, 0, w, h);
    glow(c, mx, my, Math.max(w, h) * 0.45, [70, 100, 160], 0.22);
    stars(S, R, 0, hz * 0.8, 0.9, undefined, (x, y) => sstep(60 * U, 220 * U, Math.hypot(x - mx, y - my)));
    moon(S, R, mx, my, 34 * U);

    // дальний ельник на гряде
    const fFar = fbm(201, 3), far = (x) => hz - h * 0.02 - h * 0.025 * (0.5 + 0.5 * fFar(x / (420 * U)));
    forest(S, R, far, { gap: 5, hMin: 10, hMax: 34, body: "#1C2B48", bodyLit: "#24365A", snow: "#4A5F84", snowSh: "#334666", snowAmt: 0.5, light: 1, jitter: 2 });
    hill(S, far, "#2A3D60", "#24365A");
    // средний ряд
    const fMid = fbm(202, 3), mid = (x) => hz + h * 0.05 - h * 0.02 * fMid(x / (300 * U));
    forest(S, R, mid, { gap: 14, hMin: 30, hMax: 95, hMul: (x) => 0.5 + 0.9 * Math.abs(x / w - 0.5) * 2, keep: (x) => 0.35 + 0.65 * Math.abs(x / w - 0.5) * 2,
      body: "#121F38", bodyLit: "#1B2C4C", snow: "#8EA3C6", snowSh: "#4A5E82", snowAmt: 0.8, light: 1, jitter: 4 });
    // снежная поляна: луна справа — тени от бугров влево, освещённые склоны чуть светлее
    glow(c, mx - w * 0.05, hz + h * 0.1, Math.max(w, h) * 0.3, [150, 175, 225], 0.16, 1.4, 0.3);
    const gl = [[0.075, 0.016, 420, "#3B5178", "#2A3D62"], [0.15, 0.026, 340, "#42597F", "#2C4066"], [0.25, 0.034, 460, "#4A6188", "#2E4269"]];
    gl.forEach(([dy, a, sc, top, bot], k) => {
      const fk = fbm(203 + k, 2), yk = hz + h * dy, f = (x) => yk - h * a * (0.5 + 0.5 * fk(x / (sc * U)));
      snowLayer(S, f, yk, { top, bot, sh: "#0A1430", shA: 0.6, warm: [190, 210, 250], wA: 0.3, sun: 1, tan: 0.35, depth: 26 + k * 10, gain: 5, rim: [205, 220, 250], rimA: 0.5 });
    });
    // лунная дорожка на снегу
    glow(c, mx - w * 0.04, h * 0.84, Math.max(w, h) * 0.3, [175, 200, 245], 0.18, 1.3, 0.3);
    // ближние ели по краям и их длинные тени от луны
    const near = [[0.03, 0.62], [0.11, 0.48], [0.19, 0.34], [0.93, 0.5], [0.995, 0.66]];
    const base = (fx) => h * (0.9 + 0.03 * Math.sin(fx * 9));
    soft(S, (x) => { // длинные тени от луны — влево-вниз по снегу
      x.fillStyle = "rgba(6,12,30,.6)";
      for (const [fx, fh] of near) {
        const bx = fx * w, by = base(fx), H = fh * 1000 * U, Wd = H * 0.26;
        x.beginPath(); x.moveTo(bx + Wd * 0.6, by); x.quadraticCurveTo(bx - H * 0.4, by + H * 0.04, bx - H * 0.9, by + H * 0.2);
        x.quadraticCurveTo(bx - H * 0.45, by + H * 0.16, bx - Wd * 0.6, by + H * 0.03); x.closePath(); x.fill();
      }
    }, 6, 0.75);
    for (const [fx, fh] of near) spruce(S, prng(fx * 1e6 + 7), fx * w, base(fx), fh * 1000 * U, { body: "#0A1428", bodyLit: "#15264A", snow: "#B9C8E2", snowSh: "#5E7398", snowAmt: 0.85, light: 1, slim: 0.28 });
  }

  // ============================================================
  // 3. Северное сияние — зелёно-бирюзовые занавесы над снежной равниной.
  function aurora(S) {
    const { c, w, h, U, R } = S, hz = h * 0.7;
    c.fillStyle = vgrad(c, 0, hz, [[0, "#050A16"], [0.5, "#0A1628"], [0.85, "#10243A"], [1, "#163049"]]);
    c.fillRect(0, 0, w, h);
    stars(S, R, 0, hz * 0.95, 1.1);
    // сияние: считаем в уменьшенном буфере по столбцам
    const lw = Math.max(64, Math.min(1400, Math.round(w / Math.max(1, U * 2.2)))), lh = Math.max(36, Math.round(lw * h / w));
    const cv = canvasOf(lw, lh), x2 = cv.getContext("2d"), im = x2.createImageData(lw, lh), d = im.data;
    const acc = new Float32Array(lw * lh * 3);
    const ribbons = [
      { y: 0.47, amp: 0.07, sc: 0.9, hgt: 0.26, I: 1.0, x0: -0.05, x1: 0.62, seed: 301 },
      { y: 0.38, amp: 0.05, sc: 1.2, hgt: 0.2, I: 0.7, x0: 0.45, x1: 1.05, seed: 302 },
      { y: 0.55, amp: 0.04, sc: 0.7, hgt: 0.14, I: 0.45, x0: 0.15, x1: 0.95, seed: 303 },
    ];
    const green = [70, 255, 160], teal = [60, 210, 220], violet = [150, 90, 230];
    for (const rb of ribbons) {
      const fy = fbm(rb.seed, 3), fr = fbm(rb.seed + 50, 3), fi = fbm(rb.seed + 90, 2);
      for (let i = 0; i < lw; i++) {
        const X = i / lw * w, xu = X / (U * 1000), t = (X / w - rb.x0) / (rb.x1 - rb.x0);
        if (t < -0.1 || t > 1.1) continue;
        const env = sstep(0, 0.25, t) * (1 - sstep(0.75, 1, t)) * (0.7 + 0.3 * fi(xu * 3)) * rb.I;
        if (env <= 0.01) continue;
        const r1 = Math.pow(0.5 + 0.5 * fr(xu * 40), 2), r2 = Math.pow(0.5 + 0.5 * fr(xu * 90 + 7), 4);
        const edgeK = 0.75 + 0.25 * r1, rays = 0.02 + 1.2 * r1 + 0.5 * r2; // кромка почти сплошная, выше — отдельные лучи
        const yb = h * (rb.y + rb.amp * fy(xu * rb.sc * 2.2)) / h * lh, H = rb.hgt * lh * (0.7 + 0.5 * (0.5 + 0.5 * fi(xu * 5 + 3)));
        const j0 = Math.max(0, Math.floor(yb - H * 2.2)), j1 = Math.min(lh - 1, Math.ceil(yb + H * 1.6));
        for (let j = j0; j <= j1; j++) {
          const dd = (yb - j) / H; // 0 у нижней кромки, растёт вверх
          const e = Math.max(0, dd); // яркая нижняя кромка, лучи гаснут вверх, под кромкой — слабое рассеяние
          const edge = sstep(-0.14, 0.03, dd) * Math.exp(-e * 6) * 1.5 * edgeK;
          const tail = sstep(-0.05, 0.12, dd) * Math.exp(-e * 2.1) * rays * 0.65;
          const scat = 0.2 * Math.exp(Math.min(0, dd) * 1.8) * (dd < 0.04 ? 1 : Math.exp(-(dd - 0.04) * 3));
          const v = (edge + tail + scat) * env;
          if (v < 0.002) continue;
          const tc = clamp(dd, 0, 2);
          const col = tc < 0.5 ? mix(green, teal, tc / 0.5) : mix(teal, violet, clamp((tc - 0.5) / 1.1, 0, 1));
          const k = (j * lw + i) * 3;
          acc[k] += col[0] * v; acc[k + 1] += col[1] * v; acc[k + 2] += col[2] * v;
        }
      }
    }
    for (let p = 0, q = 0; p < acc.length; p += 3, q += 4) {
      d[q] = Math.min(255, acc[p] * 1.2); d[q + 1] = Math.min(255, acc[p + 1] * 1.2); d[q + 2] = Math.min(255, acc[p + 2] * 1.2); d[q + 3] = 255;
    }
    x2.putImageData(im, 0, 0);
    let src = cv;
    if ("filter" in x2) { const cv3 = canvasOf(lw, lh), x3 = cv3.getContext("2d"); x3.filter = "blur(0.8px)"; x3.drawImage(cv, 0, 0); src = cv3; }
    c.save(); c.globalCompositeOperation = "lighter"; c.imageSmoothingEnabled = true; c.imageSmoothingQuality = "high";
    c.globalAlpha = 0.85; c.drawImage(src, 0, 0, w, h); c.restore();

    // дальняя кромка леса и равнина
    const fF = fbm(311, 3), far = (x) => hz - h * 0.008 - h * 0.012 * (0.5 + 0.5 * fF(x / (300 * U)));
    forest(S, R, far, { gap: 6, hMin: 8, hMax: 24, keep: (x) => (0.5 + 0.5 * fF(x / (900 * U) + 4)) > 0.45 ? 0.95 : 0.1, body: "#0B1726", bodyLit: "#0F1D30", snowAmt: 0, jitter: 1 });
    hill(S, far, "#1C3048", "#152438");
    glow(c, w * 0.32, hz + h * 0.04, w * 0.5, [90, 220, 170], 0.12, 1, 0.18, "lighter");
    // равнина: свет сияния ложится зеленоватым на склоны, обращённые к нему (слева)
    const gl = [[0.06, 0.014, 380], [0.14, 0.024, 460], [0.24, 0.03, 600]];
    gl.forEach(([dy, a, sc], k) => {
      const fk = fbm(320 + k, 2), yk = hz + h * dy, f = (x) => yk - h * a * (0.5 + 0.5 * fk(x / (sc * U)));
      const fy = snowLayer(S, f, yk, { top: mix("#2E4A60", "#3A5A72", k * 0.4), bot: mix("#18283C", "#1D3046", k * 0.4), sh: "#06101E", shA: 0.5, warm: [120, 235, 190], wA: 0.22, sun: -1, tan: 0.25, depth: 24 + k * 10, gain: 5, rim: [170, 240, 215], rimA: 0.14 });
      if (k === 1) { // небольшая группа елей справа — для масштаба
        for (const [fx, fh] of [[0.83, 0.16], [0.865, 0.24], [0.9, 0.13], [0.935, 0.19]]) {
          const bx = fx * w;
          spruce(S, prng(fx * 1e5 + 31), bx, fy(bx) + h * 0.012, fh * 1000 * U, { body: "#07111F", bodyLit: "#0C1A2C", snow: "#6A9A98", snowSh: "#30495A", snowAmt: 0.75, light: -1 });
        }
      }
    });
  }

  // ============================================================
  // 4. Утро после снегопада — свежий глубокий снег, бледное солнце, голубые тени, несколько заснеженных елей.
  function morningAfter(S) {
    const { c, w, h, U, R } = S, hz = h * 0.6, sx = w * 0.2, sy = h * 0.24;
    c.fillStyle = vgrad(c, 0, hz, [[0, "#8EAED2"], [0.45, "#B4CAE2"], [0.85, "#DDE7F1"], [1, "#EEF2F6"]]);
    c.fillRect(0, 0, w, h);
    glow(c, sx, sy, Math.max(w, h) * 0.55, [255, 244, 220], 0.45);
    glow(c, sx, sy, 70 * U, [255, 250, 236], 0.7);
    c.fillStyle = "rgba(255,253,244,.95)"; c.beginPath(); c.arc(sx, sy, 22 * U, 0, TAU); c.fill();
    // лёгкая дымка облаков у горизонта
    soft(S, (x) => { for (let i = 0; i < 9; i++) glow(x, w * (0.05 + R() * 0.9), hz * (0.62 + R() * 0.3), w * (0.08 + R() * 0.12), [255, 255, 255], 0.35, 1, 0.1); }, 4, 0.8);
    // дальние холмы и лес
    const fF = fbm(401, 3), far = (x) => hz - h * 0.03 * (0.5 + 0.5 * fF(x / (420 * U)));
    forest(S, R, far, { gap: 5, hMin: 8, hMax: 26, keep: (x) => (0.5 + 0.5 * fF(x / (700 * U) + 2)) > 0.4 ? 0.9 : 0.05, body: "#9AB0C7", bodyLit: "#A9BDD2", snow: "#E4ECF4", snowSh: "#C4D2E2", snowAmt: 0.6, jitter: 2 });
    hill(S, far, "#D6E1ED", "#CBD9E8");
    // волны свежего снега: солнце слева, голубые тени справа от гребней
    const layers = [[0.045, 0.02, 300], [0.12, 0.03, 380], [0.22, 0.035, 520], [0.34, 0.03, 700]];
    const trees = [[0.64, 0, 0.3], [0.7, 0, 0.21], [0.75, 0, 0.26], [0.83, 1, 0.38], [0.89, 0, 0.2], [0.09, 2, 0.42], [0.155, 2, 0.27]];
    const treeO = { body: "#2E4A55", bodyLit: "#557780", snow: "#FFFFFF", snowSh: "#CBD9EA", snowAmt: 1.7, light: -1, slim: 0.3 };
    layers.forEach(([dy, a, sc], k) => {
      const fk = fbm(410 + k, 2), yk = hz + h * dy;
      const f = (x) => yk - h * a * (0.5 + 0.5 * fk(x / (sc * U)));
      const fy = snowLayer(S, f, yk, { top: "#FAFCFE", bot: "#DCE6F1", sh: "#9FB6D6", shA: 0.6, warm: [255, 251, 242], wA: 0.6, sun: -1, tan: 0.3, depth: 22 + k * 6, gain: 5, rim: [255, 255, 255], rimA: 0.9 });
      const mine = trees.filter((t) => t[1] === k);
      if (!mine.length) return;
      soft(S, (x) => { // тени елей тянутся вправо-вниз, от солнца
        x.fillStyle = "rgba(118,146,190,.6)";
        for (const [fx, , fh] of mine) {
          const bx = fx * w, by = fy(bx) + h * 0.012, H = fh * 1000 * U, Wd = H * 0.28;
          x.beginPath(); x.moveTo(bx - Wd * 0.7, by); x.quadraticCurveTo(bx + H * 0.5, by - H * 0.02, bx + H * 1.0, by + H * 0.08);
          x.quadraticCurveTo(bx + H * 0.5, by + H * 0.11, bx - Wd * 0.5, by + H * 0.05); x.closePath(); x.fill();
        }
      }, 5, 0.8);
      for (const [fx, , fh] of mine) {
        const bx = fx * w, by = fy(bx) + h * 0.012;
        spruce(S, prng(fx * 1e6 + 3), bx, by, fh * 1000 * U, treeO);
        // снег у комля — мягкий, без края
        glow(c, bx, by + h * 0.004, fh * 1000 * U * 0.32, [255, 255, 255], 0.9, 1, 0.12);
      }
    });
    sparkles(S, R, Math.round(w * h / (U * U) / 2500), (u, v) => { const y = hz + (h - hz) * v; return [u * w, y, 1 - 0.6 * v]; }, [255, 255, 255], 0.9);
  }

  // ============================================================
  // 5. Метель — приглушённо, мало контраста, полосы летящего снега, едва видные силуэты.
  function blizzard(S) {
    const { c, w, h, U, R } = S, hz = h * 0.64;
    c.fillStyle = vgrad(c, 0, h, [[0, "#9AA9BC"], [0.45, "#B7C3D1"], [0.64, "#C9D2DD"], [1, "#DCE3EA"]]);
    c.fillRect(0, 0, w, h);
    glow(c, w * 0.7, h * 0.22, Math.max(w, h) * 0.4, [235, 238, 242], 0.35, 1.3, 0.6);
    // три плана силуэтов, каждый тонет в мути
    const planes = [[hz - h * 0.02, 0.25, 6, 14, 34], [hz + h * 0.04, 0.4, 10, 28, 70], [hz + h * 0.12, 0.55, 16, 50, 130]];
    planes.forEach(([y, a, gap, hMin, hMax], k) => {
      const fk = fbm(500 + k, 3), f = (x) => y - h * 0.02 * (0.5 + 0.5 * fk(x / (380 * U)));
      const tone = mix("#C9D2DD", "#6F8096", a);
      forest(S, R, f, { gap, hMin, hMax, keep: (x) => (0.5 + 0.5 * fk(x / (500 * U) + 9)) > 0.5 - k * 0.08 ? 0.85 : 0.04,
        body: tone, bodyLit: mix(tone, "#C9D2DD", 0.2), snow: mix(tone, "#E8EDF2", 0.6), snowSh: mix(tone, "#E8EDF2", 0.3), snowAmt: k ? 0.7 : 0, light: -1, jitter: 3 });
      hill(S, f, mix("#D2DAE3", "#C2CCD8", k * 0.3), mix("#CBD4DE", "#D6DDE5", k * 0.3));
      soft(S, (x) => { x.fillStyle = vgrad(x, y - h * 0.18, y + h * 0.06, [[0, [215, 222, 230], 0], [0.6, [215, 222, 230], 0.55], [1, [215, 222, 230], 0.2]]); x.fillRect(0, y - h * 0.18, w, h * 0.24); }, 0, 0.8);
    });
    // ближняя пара елей слева — чуть темнее, но тоже в мути
    for (const [fx, fh] of [[0.08, 0.34], [0.15, 0.24]]) {
      const tone = mix("#C9D2DD", "#6A7C92", 0.62);
      spruce(S, prng(fx * 1e5 + 51), fx * w, h * 0.86, fh * 1000 * U, { body: tone, bodyLit: mix(tone, "#C9D2DD", 0.25), snow: "#EEF2F6", snowSh: mix(tone, "#E8EDF2", 0.5), snowAmt: 1.2, light: -1 });
    }
    soft(S, (x) => { x.fillStyle = vgrad(x, h * 0.45, h * 0.95, [[0, [222, 228, 236], 0], [0.5, [222, 228, 236], 0.35], [1, [222, 228, 236], 0]]); x.fillRect(0, h * 0.45, w, h * 0.5); }, 0, 1);
    for (let k = 0; k < 2; k++) {
      const fk = fbm(520 + k, 2), yk = h * (0.88 + k * 0.07);
      const f = (x) => yk - h * 0.03 * (0.5 + 0.5 * fk(x / (500 * U)));
      hill(S, f, "#E6EBF0", "#D3DBE4", { col: [255, 255, 255], a: 0.5, w: 3 });
    }
    // полосы летящего снега: по полю ветра, гуще в порывах; дальние — размытые, ближние — тоньше и реже
    const wind = fbm(531, 2), gust = fbm(532, 2);
    const streaks = (x, n, lMin, lMax, lw, aMin, aMax, R2) => {
      for (let b = 0; b < 4; b++) {
        x.beginPath();
        for (let i = 0; i < n / 4; i++) {
          const px = R2() * (w + 300 * U) - 300 * U, py = R2() * h;
          const g = 0.5 + 0.5 * gust(py / (260 * U) + px / (1400 * U));
          if (R2() > (0.2 + 0.8 * g * g) * (0.3 + 0.7 * sstep(h * 0.1, h * 0.75, py))) continue;
          const an = 0.22 + 0.16 * wind(px / (900 * U) + py / (700 * U)), L = U * lerp(lMin, lMax, Math.pow(R2(), 1.6));
          const ex = px + Math.cos(an) * L, ey = py + Math.sin(an) * L;
          x.moveTo(px, py); x.quadraticCurveTo((px + ex) / 2, (py + ey) / 2 - L * 0.06, ex, ey);
        }
        x.strokeStyle = `rgba(250,252,255,${lerp(aMin, aMax, b / 3)})`; x.lineWidth = lw * U * (0.8 + b * 0.2); x.lineCap = "round"; x.stroke();
      }
    };
    const N = Math.round(w * h / (U * U) / 700);
    soft(S, (x) => streaks(x, N, 60, 260, 3, 0.15, 0.35, R), 1.5, 0.9);
    streaks(c, N * 0.35, 20, 110, 0.9, 0.12, 0.3, R);
    // хлопья: мелкие резкие и редкие крупные размытые
    for (let i = 0; i < N * 0.25; i++) { const px = R() * w, py = R() * h, r = U * (0.6 + R() * 1.2); c.fillStyle = `rgba(255,255,255,${0.35 + R() * 0.45})`; c.beginPath(); c.ellipse(px, py, r * 1.6, r, 0.25, 0, TAU); c.fill(); }
    soft(S, (x) => { for (let i = 0; i < N / 40; i++) glow(x, R() * w, R() * h, U * (5 + R() * 9), [255, 255, 255], 0.5, 1.5, 1); }, 1, 0.8);
    // волны мути
    soft(S, (x) => { for (let i = 0; i < 10; i++) glow(x, R() * w, h * (0.2 + R() * 0.7), w * (0.15 + R() * 0.2), [235, 240, 245], 0.3, 1, 0.25); }, 0, 0.9);
  }

  // ============================================================
  // 6. Огни деревни — домики с тёплыми окнами под снежными крышами, дым из труб, ночь.
  function house(S, R, x, by, s, o) {
    const c = S.c, W = s, Hw = s * (0.5 + R() * 0.12), rh = s * (0.36 + R() * 0.08), oh = s * 0.08, side = o.side;
    const wall = o.wall, wallDk = mix(wall, "#05080F", 0.4);
    const out = { windows: [], chimney: null };
    if (!side) {
      // фасад с фронтоном
      c.fillStyle = vgrad(c, by - Hw, by, [[0, wall], [1, wallDk]]); c.fillRect(x - W / 2, by - Hw, W, Hw + s * 0.05);
      const ch = [x + W * 0.22, by - Hw - rh * 0.55]; out.chimney = [ch[0], ch[1] - rh * 0.5];
      c.fillStyle = css(mix(wall, "#000", 0.25)); c.fillRect(ch[0] - s * 0.05, ch[1] - rh * 0.5, s * 0.1, rh * 0.6);
      c.fillStyle = css(o.snow); c.beginPath(); c.ellipse(ch[0], ch[1] - rh * 0.5, s * 0.065, s * 0.025, 0, 0, TAU); c.fill();
      // кровля: тёмный кант и толстая снежная шапка
      c.beginPath(); c.moveTo(x - W / 2 - oh, by - Hw + s * 0.02); c.lineTo(x, by - Hw - rh); c.lineTo(x + W / 2 + oh, by - Hw + s * 0.02); c.closePath();
      c.fillStyle = css(mix(wall, "#000", 0.45)); c.fill();
      const t = s * 0.09;
      c.beginPath(); c.moveTo(x - W / 2 - oh * 1.2, by - Hw + s * 0.01);
      c.quadraticCurveTo(x - W / 4, by - Hw - rh * 0.5 - t * 1.4, x, by - Hw - rh - t);
      c.quadraticCurveTo(x + W / 4, by - Hw - rh * 0.5 - t * 1.4, x + W / 2 + oh * 1.2, by - Hw + s * 0.01);
      c.quadraticCurveTo(x + W / 2 + oh * 0.6, by - Hw + t * 0.6, x + W / 2 + oh * 0.2, by - Hw + s * 0.005);
      c.lineTo(x, by - Hw - rh + t * 0.5);
      c.lineTo(x - W / 2 - oh * 0.2, by - Hw + s * 0.005);
      c.quadraticCurveTo(x - W / 2 - oh * 0.6, by - Hw + t * 0.6, x - W / 2 - oh * 1.2, by - Hw + s * 0.01);
      c.closePath();
      const g = c.createLinearGradient(x - W / 2, 0, x + W / 2, 0); g.addColorStop(0, css(o.snow)); g.addColorStop(1, css(o.snowSh));
      c.fillStyle = g; c.fill();
      const nw = W > s * 0.9 ? 2 : 1;
      for (let i = 0; i < nw; i++) out.windows.push([x + (nw === 1 ? 0 : (i ? 1 : -1) * W * 0.22), by - Hw * 0.55, s * 0.15, s * 0.17]);
      if (R() < 0.6) out.windows.push([x, by - Hw - rh * 0.35, s * 0.07, s * 0.08]);
    } else {
      // боком: длинная стена, скат крыши под снегом
      const L = W * 1.35;
      c.fillStyle = vgrad(c, by - Hw, by, [[0, wall], [1, wallDk]]); c.fillRect(x - L / 2, by - Hw, L, Hw + s * 0.05);
      const ch = [x - L * 0.2, by - Hw - rh * 0.8]; out.chimney = [ch[0], ch[1] - rh * 0.45];
      c.fillStyle = css(mix(wall, "#000", 0.25)); c.fillRect(ch[0] - s * 0.05, ch[1] - rh * 0.45, s * 0.1, rh * 0.6);
      c.fillStyle = css(o.snow); c.beginPath(); c.ellipse(ch[0], ch[1] - rh * 0.45, s * 0.065, s * 0.025, 0, 0, TAU); c.fill();
      const y0 = by - Hw, y1 = by - Hw - rh * 0.95, e = oh * 1.3;
      c.beginPath(); c.moveTo(x - L / 2 - e, y0 + s * 0.02); c.lineTo(x - L / 2 + e * 0.2, y1); c.lineTo(x + L / 2 - e * 0.2, y1); c.lineTo(x + L / 2 + e, y0 + s * 0.02);
      // нижний край снега — неровный, с напуском
      const n = 9;
      for (let i = n; i >= 0; i--) { const tt = i / n; c.lineTo(lerp(x - L / 2 - e, x + L / 2 + e, tt), y0 + s * (0.035 + 0.02 * Math.sin(i * 2.1 + R()))); }
      c.closePath();
      c.fillStyle = vgrad(c, y1, y0, [[0, o.snow], [0.7, mix(o.snow, o.snowSh, 0.45)], [1, o.snowSh]]); c.fill();
      c.fillStyle = css(o.snow); c.beginPath(); c.ellipse(x, y1 + s * 0.005, L / 2 + e * 0.1, s * 0.03, 0, Math.PI, TAU); c.fill();
      const nw = 3;
      for (let i = 0; i < nw; i++) out.windows.push([x - L * 0.3 + i * L * 0.3, by - Hw * 0.52, s * 0.14, s * 0.16]);
    }
    // окна
    for (const [wx, wy, ww, wh] of out.windows) {
      const lit = R() < 0.82; if (!lit) { c.fillStyle = "rgba(10,14,26,.9)"; c.fillRect(wx - ww / 2, wy - wh / 2, ww, wh); continue; }
      const g = c.createLinearGradient(0, wy - wh / 2, 0, wy + wh / 2); g.addColorStop(0, "#FFE2A0"); g.addColorStop(1, "#F2A64E");
      c.fillStyle = g; c.fillRect(wx - ww / 2, wy - wh / 2, ww, wh);
      c.fillStyle = "rgba(60,36,20,.85)"; c.fillRect(wx - ww * 0.04, wy - wh / 2, ww * 0.08, wh); c.fillRect(wx - ww / 2, wy - wh * 0.06, ww, wh * 0.1);
      c.fillStyle = css(o.snow); c.fillRect(wx - ww * 0.62, wy + wh / 2, ww * 1.24, s * 0.03);
      o.glows.push([wx, wy, ww, by]);
    }
    // сугроб у стены
    c.fillStyle = css(o.ground); c.beginPath(); c.ellipse(x, by + s * 0.02, (side ? W * 0.8 : W * 0.62), s * 0.07, 0, Math.PI, TAU); c.fill();
    return out;
  }

  function villageLights(S) {
    const { c, w, h, U, R } = S, hz = h * 0.6;
    c.fillStyle = vgrad(c, 0, hz, [[0, "#070E1F"], [0.5, "#0F1B36"], [0.9, "#1C2B4C"], [1, "#25365A"]]);
    c.fillRect(0, 0, w, h);
    stars(S, R, 0, hz * 0.75, 1.0);
    glow(c, w * 0.36, hz + h * 0.05, w * 0.45, [255, 170, 100], 0.12, 1.3, 0.35);
    // дальние холмы с лесом
    const fF = fbm(601, 3), far = (x) => hz - h * 0.035 * (0.5 + 0.5 * fF(x / (450 * U))) + h * 0.03 * Math.pow(Math.abs(x / w - 0.4), 2);
    forest(S, R, far, { gap: 5, hMin: 9, hMax: 26, body: "#16233F", bodyLit: "#1B2A4A", snow: "#3C5075", snowSh: "#2A3A5A", snowAmt: 0.5, light: 1, jitter: 2 });
    hill(S, far, "#2B3C60", "#22324F");
    // склон деревни
    const fS = fbm(602, 2), slope = (x) => hz + h * 0.1 - h * 0.05 * (0.5 + 0.5 * fS(x / (500 * U))) + h * 0.04 * (x / w);
    hill(S, slope, "#3A4D72", "#2A3A5C", { col: [220, 230, 255], a: 0.22, w: 2 });
    // домики: места в долях, задние выше и меньше
    const cx = w * 0.36, spanX = Math.min(w * 0.62, h * 1.2);
    const H = [
      [-0.42, 0.0, 0.8, 0], [-0.25, 0.02, 0.95, 1], [-0.06, -0.01, 0.85, 0], [0.12, 0.03, 1.0, 0], [0.3, 0.01, 0.88, 1], [0.46, 0.04, 0.8, 0],
      [-0.33, 0.1, 1.25, 0], [-0.08, 0.12, 1.4, 1], [0.24, 0.13, 1.3, 0],
    ];
    const glows = [], smokes = [];
    for (const [fx, fy, fs, side] of H) {
      const x = cx + fx * spanX, by = slope(x) + h * (0.015 + fy), s = U * 60 * fs;
      if (R() < 0.7) spruce(S, prng(x * 13 + 1), x + (R() < 0.5 ? -1 : 1) * s * (side ? 1.1 : 0.85), by - s * 0.05, s * (1.1 + R() * 0.6), { body: "#0C1730", bodyLit: "#15264A", snow: "#C9D6EC", snowSh: "#5D7398", snowAmt: 1, light: 1 });
      const out = house(S, R, x, by, s, { side, wall: mix("#3A2E3C", "#2C3550", R()), snow: "#DCE6F4", snowSh: "#8296BA", ground: "#3E5276", glows });
      if (out.chimney && R() < 0.85) smokes.push([out.chimney[0], out.chimney[1], s]);
    }
    // дым
    soft(S, (x) => {
      for (const [sx, sy, s] of smokes) {
        let px = sx, py = sy;
        for (let i = 0; i < 26; i++) {
          const t = i / 26; px += s * 0.05 + s * 0.06 * t; py -= s * 0.09 * (1 - t * 0.4);
          glow(x, px + Math.sin(i * 0.7) * s * 0.05, py, s * (0.12 + t * 0.5), [165, 180, 212], 0.16 * Math.pow(1 - t, 1.3), 1, 1);
        }
      }
    }, 2, 1);
    // свет окон: ореол и отсвет на снегу
    for (const [wx, wy, ww, by] of glows) {
      glow(c, wx, wy, ww * 4, [255, 176, 86], 0.42, 1, 1, "lighter");
      glow(c, wx, by + ww * 0.6, ww * 4.5, [255, 168, 90], 0.28, 1, 0.28, "lighter");
    }
    // ближний снег: тёплый отсвет деревни с левой стороны склонов
    for (let k = 0; k < 2; k++) {
      const fk = fbm(620 + k, 2), yk = h * (0.915 + k * 0.055), f = (x) => yk - h * 0.022 * (0.5 + 0.5 * fk(x / (420 * U)));
      snowLayer(S, f, yk, { top: mix("#4A5F86", "#43577C", k), bot: mix("#2E4064", "#2A3A5C", k), sh: "#0A1430", shA: 0.45, warm: [255, 196, 140], wA: 0.12, sun: -1, tan: 0.3, depth: 30, gain: 5, rim: [220, 230, 255], rimA: 0.35 });
    }
    spruce(S, prng(77), w * 0.92, h * 0.9, 420 * U, { body: "#0A1428", bodyLit: "#15264A", snow: "#AEBEDA", snowSh: "#4F6488", snowAmt: 0.8, light: -1 });
    spruce(S, prng(78), w * 0.985, h * 0.93, 550 * U, { body: "#0A1428", bodyLit: "#15264A", snow: "#AEBEDA", snowSh: "#4F6488", snowAmt: 0.8, light: -1 });
  }

  // ============================================================
  // 7. Зимнее озеро — лёд с тонкими трещинами и отражениями, берег с деревьями, сумерки.
  function frozenLake(S) {
    const { c, w, h, U, R } = S, hz = h * 0.55;
    const skyStops = [[0, "#111E40"], [0.4, "#26325F"], [0.7, "#55507F"], [0.88, "#9C7D9E"], [1, "#D7A4A2"]];
    c.fillStyle = vgrad(c, 0, hz, skyStops); c.fillRect(0, 0, w, hz + 2);
    glow(c, w * 0.62, hz, Math.max(w, h) * 0.45, [255, 190, 170], 0.25, 1.6, 0.4);
    stars(S, R, 0, hz * 0.5, 0.45);
    // дальний берег
    const fF = fbm(701, 3), shore = (x) => hz - h * 0.03 * (0.5 + 0.5 * fF(x / (380 * U))) - h * 0.03 * Math.pow(Math.abs(x / w - 0.55) * 1.6, 2);
    const treeO = { gap: 6, hMin: 10, hMax: 40, keep: (x) => (0.5 + 0.5 * fF(x / (600 * U) + 5)) > 0.35 ? 0.92 : 0.1, body: "#1A1F3E", bodyLit: "#232A4C", snow: "#5B5F88", snowSh: "#3A3F66", snowAmt: 0.5, light: 1, jitter: 2 };
    const RS = R() * 1e9;
    forest(S, prng(RS), shore, treeO);
    hill(S, shore, "#2A2F52", "#20264A");
    const lakeTop = hz + h * 0.005;
    // лёд: отражённое небо
    c.fillStyle = vgrad(c, lakeTop, h, [[0, "#B59AAE"], [0.12, "#7D7299"], [0.45, "#3E4A76"], [1, "#253259"]]);
    c.fillRect(0, lakeTop, w, h - lakeTop);
    // отражение берега: перевёрнутый силуэт, размытый
    soft(S, (x) => {
      x.save(); x.translate(0, lakeTop * 2); x.scale(1, -1);
      const S2 = { c: x, w, h, U, R: prng(RS) };
      forest(S2, prng(RS), shore, treeO);
      ridgePath(x, S2, shore, lakeTop + h * 0.2); x.fillStyle = "#2A2F52"; x.fill();
      x.restore();
      x.globalCompositeOperation = "destination-in";
      x.fillStyle = vgrad(x, lakeTop, lakeTop + h * 0.12, [[0, "#000", 1], [1, "#000", 0]]); x.fillRect(0, lakeTop, w, h * 0.12);
      x.fillStyle = "rgba(0,0,0,0)"; x.globalCompositeOperation = "destination-out"; x.fillRect(0, 0, w, lakeTop);
    }, 1.2, 0.55);
    // разводы и полосы на льду
    soft(S, (x) => {
      for (let i = 0; i < 18; i++) {
        const y = lakeTop + (h - lakeTop) * Math.pow(R(), 1.4), sc = (y - lakeTop) / (h - lakeTop);
        glow(x, R() * w, y, w * (0.06 + R() * 0.18) * (0.5 + sc), [220, 225, 245], 0.12 + R() * 0.1, 1, 0.06 + sc * 0.05);
      }
    }, 2, 1);
    // снежные пятна на льду
    soft(S, (x) => {
      for (let i = 0; i < 14; i++) {
        const y = lakeTop + h * 0.04 + (h * 0.88 - lakeTop) * R(), sc = 0.4 + (y - lakeTop) / (h - lakeTop), px = R() * w;
        if (px > w * 0.3 && px < w * 0.7 && y < h * 0.7) continue;
        glow(x, px, y, U * (60 + R() * 140) * sc, [225, 230, 245], 0.35, 1, 0.12);
      }
    }, 1, 0.9);
    // трещины: случайные блуждания, сплюснутые перспективой
    const cracks = (lw, col, dy) => {
      const r = prng(707);
      c.beginPath();
      const walk = (x0, y0, len, a, depth) => {
        let x = x0, y = y0; c.moveTo(x, y);
        const seg = 8 + r() * 6, sc = 0.35 + 1.2 * (y - lakeTop) / (h - lakeTop);
        for (let k = 0; k < seg; k++) {
          a += (r() - 0.5) * 0.9; const st = len / seg * sc * U;
          x += Math.cos(a) * st; y += Math.sin(a) * st * 0.28 * sc;
          c.lineTo(x, y + dy);
          if (depth < 2 && r() < 0.18) { walk(x, y, len * 0.45, a + (r() < 0.5 ? -1 : 1) * (0.6 + r() * 0.6), depth + 1); c.moveTo(x, y + dy); }
        }
      };
      for (let i = 0; i < 9; i++) {
        const y = lakeTop + h * 0.08 + (h * 0.8 - lakeTop) * Math.pow(r(), 0.8), x = r() * w;
        walk(x, y, 260 + r() * 300, r() * TAU, 0);
      }
      c.strokeStyle = col; c.lineWidth = lw * U; c.lineJoin = "round"; c.stroke();
    };
    cracks(1.4, "rgba(20,26,56,.25)", 1 * U);
    cracks(0.8, "rgba(225,230,250,.35)", 0);
    // свет заката на льду
    glow(c, w * 0.62, lakeTop + h * 0.04, w * 0.35, [255, 200, 185], 0.22, 1.4, 0.15);
    // ближний берег: снег и ели по краям
    const fN = fbm(720, 2), near = (x) => h * 0.9 - h * 0.03 * (0.5 + 0.5 * fN(x / (500 * U))) - h * 0.09 * Math.pow(Math.max(0, Math.abs(x / w - 0.5) * 2 - 0.45) / 0.55, 2);
    hill(S, near, "#6B6F98", "#3A4470", { col: [255, 215, 210], a: 0.4, w: 3 });
    const nearT = [[0.02, 0.5], [0.08, 0.36], [0.92, 0.34], [0.985, 0.52]];
    for (const [fx, fh] of nearT) spruce(S, prng(fx * 1e5 + 1), fx * w, near(fx * w) + h * 0.02, fh * 1000 * U, { body: "#141A36", bodyLit: "#20284A", snow: "#ADA9CC", snowSh: "#5C5E88", snowAmt: 0.85, light: 1 });
  }

  // ============================================================
  // 8. Сугробы на рассвете — вылепленные ветром сугробы, розово-оранжевая заря.
  function dawnDrifts(S) {
    const { c, w, h, U, R } = S, hz = h * 0.6, sx = w * 0.7;
    c.fillStyle = vgrad(c, 0, hz, [[0, "#6A80B4"], [0.35, "#989CCA"], [0.62, "#CFA8C3"], [0.84, "#F2BAA8"], [1, "#FFD6AC"]]);
    c.fillRect(0, 0, w, h);
    glow(c, sx, hz, Math.max(w, h) * 0.55, [255, 210, 170], 0.5, 1.4, 0.5);
    glow(c, sx, hz - 6 * U, 90 * U, [255, 238, 205], 0.85, 1.5, 1);
    c.fillStyle = "rgba(255,246,226,.97)"; c.beginPath(); c.arc(sx, hz - 4 * U, 24 * U, 0, TAU); c.fill();
    // розовые перистые облака у горизонта (не в центре сверху)
    soft(S, (x) => { for (let i = 0; i < 9; i++) glow(x, w * (0.05 + R() * 0.9), hz * (0.66 + R() * 0.26), w * (0.07 + R() * 0.13), [255, 196, 196], 0.45, 1, 0.06); }, 3, 0.85);
    // дальняя гряда с редким лесом
    const fF = fbm(801, 3), far = (x) => hz - h * 0.022 * (0.5 + 0.5 * fF(x / (500 * U)));
    forest(S, R, far, { gap: 6, hMin: 6, hMax: 20, keep: (x) => (0.5 + 0.5 * fF(x / (800 * U) + 3)) > 0.55 ? 0.85 : 0.02, body: "#A994B8", bodyLit: "#B8A2C2", snowAmt: 0, jitter: 1 });
    hill(S, far, "#D3BCD0", "#DCC6D4", { col: [255, 230, 205], a: 0.7, w: 2, across: [[0, 0.4], [0.7, 1], [1, 0.7]] });
    // сугробы: гребни острые (гребенчатый шум), ложбины круглые; низкая заря справа кладёт длинные голубые тени
    const layers = [
      { dy: 0.035, A: 0.028, P: 300, top: "#F2DCE0", bot: "#DCCCDD" },
      { dy: 0.105, A: 0.045, P: 420, top: "#F6E3E5", bot: "#DFD2E0" },
      { dy: 0.2, A: 0.06, P: 560, top: "#FAEBEA", bot: "#E2D8E3" },
      { dy: 0.32, A: 0.075, P: 760, top: "#FCF2EF", bot: "#E6DDE6" },
    ];
    layers.forEach((l, k) => {
      const yk = hz + h * l.dy, n1 = fbm(830 + k * 7, 2), n2 = noise1(850 + k), A = l.A * h;
      const f = (x) => {
        const u = x / (l.P * U), r = 1 - Math.abs(clamp(n1(u + 0.25 * n2(u * 0.5)), -1, 1));
        return yk - A * (Math.pow(r, 2.2) * (0.55 + 0.45 * n2(u * 0.37 + 4)) + 0.15 * (0.5 + 0.5 * n2(u * 0.3 + 9)));
      };
      const fy = snowLayer(S, f, yk, { top: l.top, bot: l.bot, sh: "#94A2D6", shA: 0.75, warm: [255, 210, 182], wA: 0.45, sun: 1, tan: 0.1, depth: 18 + k * 8, gain: 3, spread: 1, rim: [255, 248, 240], rimA: 0.9 });
      // рябь ветра — тонкие дуги на склонах
      c.save(); ridgePath(c, S, fy); c.clip();
      const r = prng(870 + k);
      c.strokeStyle = "rgba(160,150,200,.16)"; c.lineWidth = 0.9 * U; c.beginPath();
      const n = Math.round(w / (U * 60) * (1 + k * 0.6));
      for (let i = 0; i < n; i++) {
        const xx = r() * w, yy = fy(xx) + U * (6 + r() * (30 + k * 30)), L = U * (24 + r() * 60) * (0.7 + k * 0.3);
        c.moveTo(xx - L, yy + L * 0.03); c.quadraticCurveTo(xx, yy - L * 0.05, xx + L, yy + L * 0.04);
      }
      c.stroke(); c.restore();
      if (k === 1) { // ели, заметённые по пояс
        for (const [fx, fh] of [[0.8, 0.075], [0.825, 0.11], [0.85, 0.065]]) {
          const bx = fx * w; spruce(S, prng(fx * 1e5 + 9), bx, fy(bx) + h * 0.03, fh * 1000 * U, { body: "#5E5F86", bodyLit: "#8C7E9E", snow: "#FFF1EA", snowSh: "#B5B4DA", snowAmt: 1.3, light: 1 });
        }
        glow(c, w * 0.825, fy(w * 0.825) + h * 0.026, h * 0.09, [252, 238, 236], 0.95, 1.4, 0.16);
      }
      if (k === 2) { // старые столбики изгороди, утонувшие в снегу
        for (let i = 0; i < 6; i++) {
          const t = i / 5, px = w * lerp(0.06, 0.3, t) , ph = h * lerp(0.07, 0.035, t), py = fy(px) + h * lerp(0.07, 0.03, t), pw = ph * 0.12, lean = (prng(900 + i)() - 0.5) * 0.12;
          c.save(); c.translate(px, py); c.rotate(lean);
          c.fillStyle = vgrad(c, -ph, 0, [[0, "#6E5C74"], [1, "#4E4660"]]); c.fillRect(-pw / 2, -ph, pw, ph);
          c.fillStyle = "rgba(255,212,186,.5)"; c.fillRect(pw * 0.15, -ph, pw * 0.35, ph);
          c.fillStyle = "#FFF4EE"; c.beginPath(); c.ellipse(0, -ph, pw * 0.85, pw * 0.45, 0, Math.PI, TAU); c.fill();
          c.restore();
          glow(c, px, py, ph * 0.9, [250, 238, 238], 0.95, 1, 0.22);
        }
      }
    });
    sparkles(S, R, Math.round(w * h / (U * U) / 3500), (u, v) => [u * w, hz + (h - hz) * v, 1 - 0.5 * v], [255, 244, 230], 0.8);
  }

  // ---------- реестр ----------
  const SCENES = [
    ["evening-hills", "Вечерние холмы", true, eveningHills, 11],
    ["moon-forest", "Ельник под луной", true, moonForest, 23],
    ["aurora", "Северное сияние", true, aurora, 37],
    ["morning-after", "Утро после снегопада", false, morningAfter, 41],
    ["blizzard", "Метель", false, blizzard, 53],
    ["village-lights", "Огни деревни", true, villageLights, 67],
    ["frozen-lake", "Зимнее озеро", true, frozenLake, 79],
    ["dawn-drifts", "Сугробы на рассвете", false, dawnDrifts, 83],
  ];

  /** Рисует обои id во весь контекст w×h (canvas или OffscreenCanvas). */
  function render(ctx, id, w, h) {
    const sc = SCENES.find((s) => s[0] === id) || SCENES[0];
    w = Math.max(1, Math.round(w)); h = Math.max(1, Math.round(h));
    ctx.save();
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.globalAlpha = 1; ctx.globalCompositeOperation = "source-over"; ctx.filter = "none";
    ctx.lineCap = "round"; ctx.lineJoin = "round";
    // U — единица размеров предметов: от высоты, но не больше ширины (портрет), чтобы предметы не распирали кадр
    const U = Math.min(h, w * 1.2) / 1000;
    sc[3]({ c: ctx, w, h, U, R: prng(sc[4] * 7919 + 1) });
    grain(ctx, w, h, sc[2] ? 2.2 : 2.6, sc[4]);
    ctx.restore();
  }

  const api = { list: SCENES.map(([id, title, dark]) => ({ id, title, dark })), render };
  root.WinterWallpapers = api;
  if (typeof module === "object" && module && module.exports) module.exports = api;
})(globalThis);
