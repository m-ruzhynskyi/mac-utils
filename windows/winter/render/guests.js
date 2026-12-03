"use strict";
// Гости «Зимы» на canvas: пингвинёнок, снегири (самец и самка), заяц-беляк, лиса — перенос GuestPainter.swift (Mac).
// Пингвин и снегири — из макета v6 (furSprite, drawPenguin, drawBird) с правками Mac; заяц и лиса — как на Mac.
// Мех считается попиксельно один раз на страницу (спрайты не зависят от темы); под плотность экрана делается
// уменьшенная копия спрайта. В кадре — только drawImage с поворотом/масштабом и мелкие векторные части
// (глаза, клювы, лапки, уши). Координаты гостя — единицы макета, начало — точка опоры на снегу (y вниз).
(function (root) {
  const D = root.WinterDraw;
  const { TAU, clamp, prng } = D;

  // ---------- процедурный мех ----------
  const FUR_S = 6; // пикселей спрайта на единицу макета (как FUR_S в макете и Fur.S на Mac)
  const canvasOf = (w, h) => {
    if (typeof OffscreenCanvas === "function") return new OffscreenCanvas(w, h);
    const c = document.createElement("canvas"); c.width = w; c.height = h; return c;
  };
  const mix = (a, b, t) => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t];
  const smooth01 = (a, b, x) => { const u = clamp((x - a) / (b - a), 0, 1); return u * u * (3 - 2 * u); };
  const ch = (v) => Math.round(clamp(v, 0, 255));
  const rgba = (r, g, b, a) => `rgba(${ch(r)},${ch(g)},${ch(b)},${a})`;

  function blobR(sh, a) {
    const c = Math.cos(a - sh.rot), s = Math.sin(a - sh.rot);
    return 1 / Math.sqrt((c / sh.rx) * (c / sh.rx) + (s / sh.ry) * (s / sh.ry)) * (1 + sh.egg * Math.sin(a));
  }

  const SHAPE = { cx: 0, cy: 0, rot: 0, egg: 0, seed: 11, dens: 7, len: 1.6, edgeLen: 1.4, flow: 0.45, edge: 16, noEdge: false, edgeMask: null };

  /** Спрайт части тела: w×h единиц, опорная точка (ox, oy); shapes — «шары» меха (поля как FurShape на Mac). */
  function furSprite(w, h, ox, oy, shapes) {
    const S = FUR_S, cw = Math.ceil(w * S), chh = Math.ceil(h * S), cv = canvasOf(cw, chh), x = cv.getContext("2d");
    const Lx = -0.42, Ly = -0.62, Lz = 0.66;
    for (const def of shapes) {
      const sh = Object.assign({}, SHAPE, def);
      const cx = sh.cx + ox, cy = sh.cy + oy, rnd = prng(sh.seed);
      // 1) Объём и окрас — попиксельно (свет сверху-слева, мягкий ободок сзади).
      const rmax = Math.max(sh.rx, sh.ry) * 1.2 * (1 + Math.abs(sh.egg));
      const x0 = Math.max(0, Math.floor((cx - rmax) * S)), x1 = Math.min(cw, Math.ceil((cx + rmax) * S));
      const y0 = Math.max(0, Math.floor((cy - rmax) * S)), y1 = Math.min(chh, Math.ceil((cy + rmax) * S));
      if (x1 > x0 && y1 > y0) {
        const bw = x1 - x0, bh = y1 - y0, tmp = canvasOf(bw, bh), tx = tmp.getContext("2d"), img = tx.createImageData(bw, bh), d = img.data;
        for (let py = y0; py < y1; py++) {
          for (let px = x0; px < x1; px++) {
            const ux = (px + 0.5) / S - cx, uy = (py + 0.5) / S - cy, dist = Math.sqrt(ux * ux + uy * uy), r = blobR(sh, Math.atan2(uy, ux));
            if (dist > r + 0.3) continue;
            const nx = ux / r, ny = uy / r, nz = Math.sqrt(Math.max(0, 1 - nx * nx - ny * ny));
            const lam = Math.max(0, nx * Lx + ny * Ly + nz * Lz), rim = Math.pow(1 - nz, 3) * Math.max(0, 0.3 + nx * 0.5 - ny * 0.4);
            const c = sh.col(ux, uy, nx, ny), k = 0.64 + 0.46 * lam, o = ((py - y0) * bw + (px - x0)) * 4;
            d[o] = clamp(c[0] * k + rim * 90 + lam * 12, 0, 255);
            d[o + 1] = clamp(c[1] * k + rim * 95 + lam * 5, 0, 255);
            d[o + 2] = clamp(c[2] * k + rim * 105 - lam * 2, 0, 255);
            d[o + 3] = 255 * clamp((r - dist) * S * 0.7 + 0.3, 0, 1);
          }
        }
        tx.putImageData(img, 0, 0);
        x.drawImage(tmp, x0, y0);
      }
      // 2) Волоски по телу: подшёрсток темнее, кончики светлее.
      x.save(); x.scale(S, S); x.translate(cx, cy); x.lineCap = "round";
      x.beginPath();
      for (let i = 0; i <= 64; i++) { const a = i / 64 * TAU, r = blobR(sh, a); x.lineTo(Math.cos(a) * r, Math.sin(a) * r); }
      x.closePath();
      x.save(); x.clip();
      const n = Math.round(sh.rx * sh.ry * sh.dens);
      for (let i = 0; i < n; i++) {
        const a = rnd() * TAU, t = Math.sqrt(rnd()), br = blobR(sh, a), r = br * t, ux = Math.cos(a) * r, uy = Math.sin(a) * r;
        let dx = Math.cos(a) * (0.4 + t * 0.6), dy = Math.sin(a) * (0.4 + t * 0.6) + sh.flow;
        dx += (rnd() - 0.5) * 0.7; dy += (rnd() - 0.5) * 0.7;
        const m = Math.max(1e-6, Math.sqrt(dx * dx + dy * dy)); dx /= m; dy /= m;
        const L = sh.len * (0.5 + rnd() * 0.7) * (0.45 + 0.55 * t);
        const nx = ux / br, ny = uy / br, nz = Math.sqrt(Math.max(0, 1 - nx * nx - ny * ny));
        const lam = Math.max(0, nx * Lx + ny * Ly + nz * Lz), k = 0.5 + 0.62 * lam, c = sh.col(ux, uy, nx, ny);
        x.strokeStyle = rgba(c[0] * k * 0.8, c[1] * k * 0.8, c[2] * k * 0.8, 0.2); x.lineWidth = 0.3;
        x.beginPath(); x.moveTo(ux, uy); x.lineTo(ux + dx * L, uy + dy * L); x.stroke();
        const kk = Math.min(1.25, k * 1.16);
        x.strokeStyle = rgba(c[0] * kk, c[1] * kk, c[2] * kk, 0.34); x.lineWidth = 0.2;
        x.beginPath(); x.moveTo(ux + dx * L * 0.35, uy + dy * L * 0.35); x.lineTo(ux + dx * L * 1.05, uy + dy * L * 1.05); x.stroke();
      }
      x.restore();
      // 3) Пушинки по контуру с ободком света.
      if (!sh.noEdge) {
        const per = TAU * (sh.rx + sh.ry) / 2, m = Math.round(per * sh.edge);
        for (let i = 0; i < m; i++) {
          const a = i / m * TAU + (rnd() - 0.5) * 0.05, r = blobR(sh, a) * (0.9 + rnd() * 0.1), ux = Math.cos(a) * r, uy = Math.sin(a) * r;
          if (sh.edgeMask && !sh.edgeMask(a)) continue;
          let dx = Math.cos(a) + (rnd() - 0.5) * 0.8, dy = Math.sin(a) + sh.flow * 0.8 + (rnd() - 0.5) * 0.6;
          const q = Math.max(1e-6, Math.sqrt(dx * dx + dy * dy)); dx /= q; dy /= q;
          const L = sh.edgeLen * (0.3 + rnd() * 0.6), c = sh.col(ux, uy, Math.cos(a), Math.sin(a));
          const lam = Math.max(0, Math.cos(a) * Lx + Math.sin(a) * Ly + 0.25), rim = Math.max(0, 0.35 + Math.cos(a) * 0.6 - Math.sin(a) * 0.3);
          const k = 0.74 + 0.4 * lam, cc = mix([c[0] * k, c[1] * k, c[2] * k], [255, 248, 240], Math.min(0.7, rim * 0.75));
          x.strokeStyle = rgba(cc[0], cc[1], cc[2], 0.28 + rim * 0.3); x.lineWidth = 0.16 + rnd() * 0.1;
          x.beginPath(); x.moveTo(ux - dx * L * 0.4, uy - dy * L * 0.4);
          x.quadraticCurveTo(ux + dx * L * 0.5 + (rnd() - 0.5) * 0.5, uy + dy * L * 0.5, ux + dx * L, uy + dy * L);
          x.stroke();
        }
      }
      x.restore();
    }
    return { cv, w, h, ox, oy, fit: new Map() };
  }

  // ---------- спрайты гостей: один раз на страницу (окрас не зависит от темы) ----------
  const cache = new Map();
  const sprite = (key, make) => { let s = cache.get(key); if (!s) { s = make(); cache.set(key, s); } return s; };

  // Пингвинёнок (птенец императорского): серо-белый пух, тёмная «шапочка», белые щёки.
  const penguinBody = () => sprite("pen.body", () => {
    const down = [246, 241, 240], grey = [222, 217, 221];
    return furSprite(34, 34, 17, 17, [{ rx: 12.6, ry: 13.6, egg: 0.1, seed: 3, dens: 9, len: 1.5, edgeLen: 1.3,
      col: (ux, uy) => mix(down, grey, smooth01(2, 13, uy) * 0.5 + smooth01(6, 13, Math.abs(ux)) * 0.35) }]);
  });
  const penguinHead = () => sprite("pen.head", () => {
    const dark = [58, 50, 52], white = [250, 249, 250];
    return furSprite(30, 28, 15, 14, [{ rx: 11.6, ry: 10.6, seed: 5, dens: 10, len: 1.1, edgeLen: 1.1, flow: 0.25,
      col: (ux, uy) => {
        const f = (fx) => smooth01(1.08, 0.8, Math.hypot((ux - fx) / 5.3, (uy - 1.9) / 6.6));
        return mix(dark, white, Math.max(Math.max(f(-5.6), f(5.6)), smooth01(5, 8.5, uy) * 0.9));
      } }]);
  });
  const penguinFlip = () => sprite("pen.flip", () => furSprite(10, 20, 5, 3, [{ cx: 0, cy: 6.5, rx: 2.9, ry: 7.4, egg: 0.12, seed: 9, dens: 9, len: 1, edgeLen: 0.9, flow: 0.6,
    col: (ux, uy) => mix([242, 238, 238], [214, 210, 216], smooth01(-2, 6, uy)) }]));

  // Снегирь: самец с красной грудью, самка серо-бурая.
  const birdColors = (male) => ({ red: male ? [232, 78, 56] : [182, 165, 150], grey: male ? [128, 137, 150] : [140, 132, 124] });
  const bullfinchBody = (male) => sprite("bf.body." + male, () => {
    const { red, grey } = birdColors(male), white = [240, 238, 234], black = [30, 32, 38], bar = [200, 206, 214];
    return furSprite(24, 22, 12, 11, [
      { rx: 8.7, ry: 8.1, seed: 21, dens: 12, len: 0.9, edgeLen: 0.6, flow: 0.35, col: (ux, uy) => {
        const br = smooth01(-2.2, 1.2, ux * 0.62 + uy * 0.8), wh = smooth01(3.6, 6.6, uy) * smooth01(1.5, -2.5, ux);
        return mix(mix(grey, red, br), white, wh);
      } },
      { cx: -2.3, cy: -1.1, rx: 6.3, ry: 3.5, rot: -0.12, seed: 23, dens: 10, len: 0.7, edgeLen: 0.45, flow: 0.5, edgeMask: (a) => Math.sin(a) > -0.2,
        col: (ux, uy) => { const q = ux + 0.45 * uy, b = smooth01(-0.5, 0.1, q + 0.4) * smooth01(0.5, -0.1, q - 0.6); return mix(black, bar, b * 0.85); } },
    ]);
  });
  const bullfinchHead = (male) => sprite("bf.head." + male, () => {
    const { red, grey } = birdColors(male), black = [30, 32, 38];
    return furSprite(16, 16, 8, 8, [{ rx: 5.5, ry: 5.3, seed: 25, dens: 14, len: 0.7, edgeLen: 0.55, flow: 0.2, col: (ux, uy) => {
      const cap = smooth01(-0.2, -1.2, uy - ux * 0.12), bib = smooth01(2.6, 3.8, ux) * smooth01(-1.5, 0.5, uy), nape = smooth01(-1.2, -3, ux);
      return mix(mix(mix(red, grey, nape * 0.85), black, cap), black, bib);
    } }]);
  });

  // Заяц-беляк: зимой белый, кончики ушей чёрные.
  const hareBody = () => sprite("hare.body", () => {
    const white = [247, 247, 249], shade = [214, 216, 224];
    return furSprite(36, 30, 18, 18, [
      { cx: -6, cy: 4, rx: 7.6, ry: 6.6, seed: 31, dens: 9, len: 1.3, edgeLen: 1.2, col: (ux, uy) => mix(white, shade, smooth01(0, 7, uy) * 0.5) },
      { cx: -1, cy: 0, rx: 11, ry: 9.6, egg: 0.08, seed: 33, dens: 9, len: 1.5, edgeLen: 1.4,
        col: (ux, uy) => mix(white, shade, smooth01(2, 10, uy) * 0.45 + smooth01(6, 11, Math.abs(ux)) * 0.2) },
    ]);
  });
  const hareHead = () => sprite("hare.head", () => {
    const white = [248, 248, 250], shade = [220, 220, 228], warm = [238, 230, 222];
    return furSprite(18, 16, 9, 8, [{ rx: 6.6, ry: 5.8, rot: 0.15, seed: 35, dens: 12, len: 0.9, edgeLen: 0.9, flow: 0.25,
      col: (ux, uy) => mix(mix(white, warm, smooth01(2, 5.5, ux) * 0.5), shade, smooth01(2, 6, uy) * 0.4) }]);
  });
  const hareEar = () => sprite("hare.ear", () => {
    const white = [246, 246, 248], black = [40, 36, 38], pink = [236, 206, 206];
    return furSprite(8, 18, 4, 16, [{ cx: 0, cy: -7.5, rx: 2, ry: 7.6, seed: 37, dens: 10, len: 0.6, edgeLen: 0.6, flow: -0.2,
      col: (ux, uy) => mix(mix(white, pink, smooth01(1.2, 0, Math.abs(ux)) * smooth01(4, -2, uy) * 0.5), black, smooth01(-4.5, -6.5, uy)) }]);
  });
  const hareTail = () => sprite("hare.tail", () => furSprite(9, 9, 4.5, 4.5, [{ rx: 2.9, ry: 2.7, seed: 39, dens: 14, len: 0.7, edgeLen: 0.9, col: () => [250, 250, 252] }]));

  // Лиса: рыжая, белая грудь и щёки, кончик хвоста белый.
  const foxBody = () => sprite("fox.body", () => {
    const orange = [214, 108, 44], deep = [176, 78, 30], cream = [244, 230, 212];
    return furSprite(36, 22, 18, 11, [{ rx: 14, ry: 7.4, egg: -0.05, seed: 41, dens: 8, len: 1.4, edgeLen: 1.1, flow: 0.3,
      col: (ux, uy) => mix(mix(orange, deep, smooth01(-2, -7, uy) * 0.5), cream, smooth01(3, 6.5, uy) * smooth01(-4, 8, ux)) }]);
  });
  const foxHead = () => sprite("fox.head", () => {
    const orange = [222, 116, 48], white = [248, 244, 238];
    return furSprite(22, 16, 9, 8, [
      { rx: 6.6, ry: 5.8, seed: 43, dens: 11, len: 1, edgeLen: 1, flow: 0.25, col: (ux, uy) => mix(orange, white, smooth01(0.5, 3.5, uy) * smooth01(-3, 2, ux)) },
      { cx: 5.6, cy: 1.4, rx: 4.6, ry: 2.6, rot: 0.08, seed: 45, dens: 12, len: 0.6, edgeLen: 0.5, flow: 0.15, edgeMask: (a) => Math.cos(a) > -0.3,
        col: (ux, uy) => mix(orange, white, smooth01(-0.8, 1.2, uy)) },
    ]);
  });
  const foxTail = () => sprite("fox.tail", () => {
    const orange = [210, 104, 42], white = [250, 248, 244];
    return furSprite(28, 16, 23, 6, [{ cx: -9, cy: 1, rx: 11, ry: 4.8, rot: 0.08, seed: 47, dens: 9, len: 1.6, edgeLen: 1.6, flow: 0.2,
      col: (ux) => mix(orange, white, smooth01(-6.5, -9.5, ux)) }]);
  });

  const SPRITES = {
    penguin: () => [penguinBody(), penguinHead(), penguinFlip()],
    bullfinchMale: () => [bullfinchBody(true), bullfinchHead(true)],
    bullfinchFemale: () => [bullfinchBody(false), bullfinchHead(false)],
    hare: () => [hareBody(), hareHead(), hareEar(), hareTail()],
    fox: () => [foxBody(), foxHead(), foxTail()],
  };

  // ---------- спрайт под плотность экрана ----------
  // Мех посчитан с запасом (6 px на единицу); на экране гость обычно 2–3 px на единицу. Чтобы при уменьшении в кадре
  // не было ряби, держим копию, уменьшенную заранее (качественно, ступенями по 2×), под текущую плотность.
  let density = FUR_S;
  function fitted(sp) {
    const q = Math.min(FUR_S, Math.ceil(density * 1.15 * 2) / 2); // шаг 0.5 px/ед, небольшой запас на дыхание и распушение
    if (q >= FUR_S * 0.8) return sp.cv;
    let cv = sp.fit.get(q);
    if (cv) return cv;
    let src = sp.cv, f = FUR_S;
    while (f / 2 >= q) { // ступени по 2× — без пропуска пикселей
      const nx = canvasOf(Math.max(1, Math.round(sp.w * f / 2)), Math.max(1, Math.round(sp.h * f / 2))), x = nx.getContext("2d");
      x.imageSmoothingQuality = "high"; x.drawImage(src, 0, 0, nx.width, nx.height); src = nx; f /= 2;
    }
    if (f !== q) {
      const nx = canvasOf(Math.max(1, Math.ceil(sp.w * q)), Math.max(1, Math.ceil(sp.h * q))), x = nx.getContext("2d");
      x.imageSmoothingQuality = "high"; x.drawImage(src, 0, 0, nx.width, nx.height); src = nx;
    }
    sp.fit.set(q, src);
    return src;
  }
  /** drawSpr: спрайт так, что опорная точка части (ax, ay) — в начале координат. */
  const spr = (c, sp, ax = 0, ay = 0) => c.drawImage(fitted(sp), -sp.ox - ax, -sp.oy - ay, sp.w, sp.h);

  // ---------- мелкие части ----------
  const oval = (c, x, y, w, h) => { c.beginPath(); c.ellipse(x + w / 2, y + h / 2, w / 2, h / 2, 0, 0, TAU); };
  const lin = (c, x0, y0, x1, y1, stops) => { const g = c.createLinearGradient(x0, y0, x1, y1); for (const [o, col] of stops) g.addColorStop(o, col); return g; };

  function contact(c, x, y, rx, ry, pal, a) {
    c.save(); c.translate(x, y); c.scale(1, ry / rx);
    const g = c.createRadialGradient(0, 0, 0, 0, 0, rx);
    g.addColorStop(0, pal.sh(a)); g.addColorStop(0.6, pal.sh(a * 0.4)); g.addColorStop(1, pal.sh(0));
    c.fillStyle = g; c.beginPath(); c.arc(0, 0, rx, 0, TAU); c.fill(); c.restore();
  }

  /** Глаз: блестящий, с двумя бликами; веко опускается сверху (blink 0…1). */
  function eye(c, r, blink, lid, i0 = "#2B3A52", i1 = "#05070A") {
    const g = c.createRadialGradient(-0.22 * r, -0.3 * r, 0.1 * r, 0, 0, 1.15 * r);
    g.addColorStop(0, i0); g.addColorStop(0.6, "#0C1018"); g.addColorStop(1, i1);
    c.fillStyle = g; c.beginPath(); c.ellipse(0, 0, r, 1.08 * r, 0, 0, TAU); c.fill();
    c.fillStyle = "rgba(255,255,255,.95)"; c.beginPath(); c.ellipse(-0.33 * r, -0.42 * r, 0.31 * r, 0.27 * r, 0, 0, TAU); c.fill();
    c.fillStyle = "rgba(255,255,255,.55)"; c.beginPath(); c.arc(0.36 * r, 0.38 * r, 0.14 * r, 0, TAU); c.fill();
    if (blink > 0) { c.fillStyle = lid; c.beginPath(); c.ellipse(0, -1.1 * r + blink * 1.1 * r, 1.1 * r, blink * 1.15 * r, 0, 0, TAU); c.fill(); }
  }

  function blinkAt(T, x, period, len) {
    const t = (T * 1.07 + x * 0.01) % period;
    return t >= 0 && t < len ? Math.sin(t / len * Math.PI) : 0;
  }

  // ---------- пингвинёнок ----------
  // Смотрит на зрителя и не отражается (как на Mac): направление показывает взгляд (gaze).
  function penguin(c, st, T, pal, g, quiet) {
    const walk = st.mode === "walk", sn = Math.sin(st.ph);
    const breath = quiet ? 0 : Math.sin(T * 2.3), blink = blinkAt(T, st.x, 3.9, 0.16);
    contact(c, 0, 0, 13, 3, pal, 0.36);
    // Лапки.
    for (const [fx, ph] of [[-4.4, 1], [4.4, -1]]) {
      const lift = walk ? Math.max(0, sn * ph) * 1.8 : 0;
      c.fillStyle = lin(c, 0, -2 - lift, 0, -lift, [[0, "#5B4E4B"], [1, "#2E2624"]]);
      c.beginPath(); c.ellipse(fx + 0.6, -0.9 - lift, 3.4, 1.5, 0, 0, TAU); c.fill();
    }
    c.rotate(walk ? sn * 0.1 : Math.sin(T * 0.9) * 0.015);
    c.translate(0, walk ? -Math.abs(sn) * 0.8 : 0);
    // Крылышки (за телом), туловище, голова.
    const P = penguinFlip(), fl = st.flap * 0.7 + (walk ? sn * 0.18 : 0) + (quiet ? 0 : Math.sin(T * 1.7) * 0.03);
    for (const side of [-1, 1]) { c.save(); c.translate(side * 10.2, -19); c.rotate(-side * (0.36 + fl + g * 0.05)); spr(c, P); c.restore(); }
    c.save(); c.translate(0, -13.6); c.scale(1 + breath * 0.012, 1 + breath * 0.02);
    c.transform(1, 0, quiet ? 0 : g * 0.03 + Math.sin(T * 3.1) * 0.006, 1, 0, 0);
    spr(c, penguinBody()); c.restore();
    c.save(); c.translate(0, -24.5 - breath * 0.25); c.rotate(st.tilt); c.translate(0, -5.8);
    spr(c, penguinHead());
    const gx = st.gaze * 1.1;
    for (const ex of [-4.9, 4.9]) { c.save(); c.translate(ex + gx, 1.3); c.scale(0.8, 0.8); eye(c, 2.3, blink, "#F3F1F4"); c.restore(); }
    c.translate(gx * 0.8, 3.1);
    c.beginPath(); c.moveTo(-1.5, -0.4); c.quadraticCurveTo(0, -1.2, 1.5, -0.4); c.quadraticCurveTo(0.6, 2.2, 0, 2.6); c.quadraticCurveTo(-0.6, 2.2, -1.5, -0.4); c.closePath();
    c.fillStyle = lin(c, 0, -1, 0, 2.4, [[0, "#5A4440"], [1, "#231A18"]]); c.fill();
    c.restore();
  }

  // ---------- снегирь ----------
  function wing(c, st, near) {
    c.save(); c.translate(near ? 0.5 : 1.5, -11.5); c.scale(1, Math.max(0.05, Math.abs(st.wing)) * (st.wing < 0 ? -1 : 1));
    c.beginPath(); c.moveTo(2.5, 0); c.bezierCurveTo(1, -9, -6, -15, -14, -13); c.lineTo(-11, -8.5); c.lineTo(-12.5, -6.5); c.lineTo(-8, -3); c.closePath();
    c.fillStyle = near ? "#1A1D23" : "#0E1014"; c.fill();
    if (near) {
      c.beginPath(); c.moveTo(0.6, -4); c.bezierCurveTo(-1.5, -8, -4, -10, -6.5, -10.4); c.lineTo(-5.6, -8); c.bezierCurveTo(-3.6, -7.4, -1.6, -5.6, -0.2, -2.6); c.closePath();
      c.fillStyle = "#D5DBE1"; c.fill();
    }
    c.restore();
  }

  function bird(c, st, male, T, pal) {
    const fly = st.mode === "fly", open = fly && !st.folded;
    const f = 1 + st.fluff * 0.09, breath = Math.sin(T * 3.1 + st.x) * 0.015;
    const blink = blinkAt(T * 1.06, st.x * 3, 4.3, 0.14);
    if (!fly) contact(c, 0, 0, 7.5, 1.6, pal, 0.3);
    if (st.squash) c.scale(1 + st.squash * 0.14, 1 - st.squash * 0.2);
    c.rotate(fly ? -0.08 : st.peck * 0.3);
    if (open) wing(c, st, false);
    // Хвост и белое надхвостье.
    const tY = fly ? -9 : -4;
    c.beginPath(); c.moveTo(-5.5, -10.5); c.lineTo(-14, tY - 2); c.quadraticCurveTo(-12.6, tY, -14.2, tY + 1.4); c.lineTo(-5, -6.2); c.closePath();
    c.fillStyle = "#16191E"; c.fill();
    c.fillStyle = "#F2F1ED"; c.beginPath(); c.ellipse(-6.8, -9.8, 3, 2, -0.3, 0, TAU); c.fill();
    if (!fly) {
      c.strokeStyle = "#2C3036"; c.lineWidth = 0.9; c.lineCap = "round"; c.beginPath();
      c.moveTo(-0.6, -3); c.lineTo(-1, 0); c.moveTo(-2.6, 0); c.lineTo(0.6, 0.1); c.moveTo(2, -3); c.lineTo(2, 0); c.moveTo(0.6, 0); c.lineTo(3.6, 0.1);
      c.stroke();
    }
    c.save(); c.translate(0, -8.7); c.scale(f * (1 + breath), f * (1 + breath * 1.4)); spr(c, bullfinchBody(male)); c.restore();
    if (open) wing(c, st, true);
    // Голова: наклон, поворот, клевок; короткий толстый клюв; глаз с бликом.
    c.translate(4.6, -14.3); c.rotate(st.peck * 0.7 + st.tilt); c.scale(st.head === 0 ? 0.01 : st.head, 1);
    spr(c, bullfinchHead(male));
    c.beginPath(); c.moveTo(4.6, -1.6); c.quadraticCurveTo(8, -1, 7.7, 0.8); c.quadraticCurveTo(6.4, 2, 4.7, 1.8); c.closePath();
    c.fillStyle = "#16191E"; c.fill();
    c.translate(2.6, -0.8);
    eye(c, 1.35, blink, "#1B1E24", "#33405A", "#050608");
  }

  // ---------- заяц-беляк ----------
  function hare(c, st, T, pal, quiet) {
    const hop = st.mode === "hop" && st.lift > 0.2, air = clamp(st.lift / 8, 0, 1);
    const breath = quiet ? 0 : Math.sin(T * 3.4), blink = blinkAt(T * 0.93, st.x, 4.6, 0.15);
    contact(c, -1, 0, 14 * (1 - 0.35 * air), 2.8 * (1 - 0.35 * air), pal, 0.34);
    c.translate(0, -st.lift);
    c.rotate(hop ? -0.18 * Math.sin(air * Math.PI) + (st.lift > 0 ? 0.08 : 0) : 0);
    // Хвост, задние лапы, тело.
    spr(c, hareTail(), 14, 10.5);
    c.fillStyle = "#E6E7EE"; oval(c, -12 - (hop ? 3 * air : 0), -2.6, 11 + (hop ? 4 * air : 0), 3.2); c.fill();
    c.save(); c.translate(0, -11);
    c.scale((hop ? 1 + 0.15 * air : 1) * (1 + breath * 0.01), (hop ? 1 - 0.1 * air : 1) * (1 + breath * 0.015));
    spr(c, hareBody()); c.restore();
    // Передние лапки.
    c.fillStyle = "#F4F4F7";
    const paw = hop ? 3 * air : 0;
    oval(c, 4.2 + paw, -2.6, 4.4, 2.8); c.fill();
    oval(c, 7.2 + paw, -2.4, 4.2, 2.6); c.fill();
    // Голова и уши.
    c.translate(8.5, -20.5); c.rotate(st.tilt * 0.7 + (hop ? 0.12 * air : 0));
    const tw = st.twitch, ear = hareEar();
    for (const [dx, rot, s] of [[-2.2, -0.55 - tw * 0.12, 0.92], [0.6, -0.25 + tw * 0.08, 1]]) {
      c.save(); c.translate(dx, -4); c.rotate(rot - (hop ? 0.35 * air : 0)); c.scale(s, s); spr(c, ear); c.restore();
    }
    spr(c, hareHead());
    c.save(); c.translate(2.4 + st.gaze * 0.4, -0.9); eye(c, 1.55, blink, "#F2F2F5", "#5A4632", "#120C08"); c.restore();
    // Нос и усы.
    const wig = quiet ? 0 : Math.sin(T * 9) * 0.2;
    c.fillStyle = "#D9A3A8"; oval(c, 6.1, 0.3 + wig, 1.6, 1.2); c.fill();
    c.strokeStyle = "rgba(140,140,140,.6)"; c.lineWidth = 0.25; c.beginPath();
    for (const [y1, y2] of [[1, 0.2], [1.2, 1.4], [1.4, 2.6]]) { c.moveTo(6.6, y1); c.lineTo(10.5, y2); }
    c.stroke();
  }

  // ---------- лиса ----------
  const FOX_LEGS = [[-12, 0], [-9, Math.PI], [8, Math.PI], [11, 0]];
  const FOX_EARS = [[-3.6, -0.25], [0.4, 0.05]];
  function fox(c, st, T, pal, g, quiet) {
    const trot = st.mode === "walk", pounce = st.mode === "pounce";
    const ph = st.ph, breath = quiet ? 0 : Math.sin(T * 2.6), blink = blinkAt(T * 1.1, st.x, 4.1, 0.15);
    contact(c, -2, 0, 24 * (pounce ? 0.6 : 1), 3.4, pal, pounce ? 0.18 : 0.34);
    c.translate(0, -st.lift);
    c.rotate(st.tilt);
    // Ноги: рысь — диагональные пары.
    c.strokeStyle = "#3E2A20"; c.lineCap = "round"; c.lineWidth = 2.1; c.beginPath();
    for (const [hx, phase] of FOX_LEGS) {
      const sw = trot ? Math.sin(ph * 0.5 + phase) * 3.2 : 0, up = trot ? Math.max(0, Math.cos(ph * 0.5 + phase)) * 1.6 : 0, tuck = pounce ? 5 : 0;
      c.moveTo(hx, -10); c.lineTo(hx + sw * 0.5, -5 - up * 0.5);
      c.lineTo(hx + sw + (pounce ? (hx > 0 ? 4 : -4) : 0), -0.6 - up - tuck);
    }
    c.stroke();
    // Хвост — пышный, покачивается.
    const swish = quiet ? 0 : Math.sin(T * 1.6) * 0.08 + g * 0.1 + (trot ? Math.sin(ph * 0.5) * 0.05 : 0);
    c.save(); c.translate(-12, -15); c.rotate(0.32 + swish + (pounce ? -0.4 : 0)); spr(c, foxTail()); c.restore();
    c.save(); c.translate(0, -15); c.scale(1 + breath * 0.008, 1 + breath * 0.016); spr(c, foxBody()); c.restore();
    // Голова, уши, морда.
    c.translate(13, -19.5); c.rotate(st.tilt * 0.4 + (pounce ? 0.5 : 0) + (st.mode === "stand" ? st.gaze * 0.06 : 0));
    for (const [ex, rot] of FOX_EARS) {
      c.save(); c.translate(ex, -4.2); c.rotate(rot + st.twitch * 0.1);
      c.beginPath(); c.moveTo(-2.4, 0.6); c.quadraticCurveTo(-1.6, -4, 0.2, -6.4); c.quadraticCurveTo(1.8, -3.6, 2.6, 0.8); c.closePath();
      c.fillStyle = lin(c, 0, -6.4, 0, 0.8, [[0, "#2A1C16"], [0.45, "#9A4A20"], [1, "#D06A2C"]]); c.fill();
      c.restore();
    }
    spr(c, foxHead());
    c.fillStyle = "#18120F"; oval(c, 9.6, 0.4, 2.2, 1.8); c.fill();
    c.translate(2.6 + st.gaze * 0.3, -1.6);
    eye(c, 1.15, blink, "#C4602A", "#C98A2E", "#140C06");
  }

  // ---------- кадр ----------
  const POSE = { mode: "stand", x: 0, y: 0, dir: 1, ph: 0, tilt: 0, gaze: 0, flap: 0, peck: 0, head: 1, fluff: 0, squash: 0, wing: 0, folded: true, lift: 0, twitch: 0 };
  const C = () => root.WinterCore && root.WinterCore.WinterConstants;
  const SCALE = { penguin: 0.8, bullfinchMale: 1, bullfinchFemale: 0.96, hare: 0.95, fox: 1 };

  /** Один гость. c уже переведён в DIP (y вниз); scale — пикселей экрана на DIP; T — время сцены, с. */
  function drawGuest(c, g, pal, T, gust, calm, scale) {
    if (!g || g.hidden || !g.pose) return;
    const st = g.pose.mode === undefined ? Object.assign({}, POSE, g.pose) : g.pose;
    const k = g.unit || (SCALE[g.species] || 1) * ((C() && C().decorScale) || 1.35);
    density = Math.max(0.5, k * (scale || 1));
    // Отражаются все, кроме пингвина (он смотрит на зрителя), как на Mac.
    const flip = g.species !== "penguin" && st.dir < 0;
    c.save();
    c.translate(st.x, st.y);
    c.scale(flip ? -k : k, k);
    switch (g.species) {
      case "penguin": penguin(c, st, T, pal, gust, calm); break;
      case "bullfinchMale": bird(c, st, true, T, pal); break;
      case "bullfinchFemale": bird(c, st, false, T, pal); break;
      case "hare": hare(c, st, T, pal, calm); break;
      case "fox": fox(c, st, T, pal, gust, calm); break;
    }
    c.restore();
  }

  /** Все видимые гости сцены (уходящие тоже — они уходят/улетают за край). */
  function drawGuests(c, guests, pal, T, gust, calm, scale) {
    if (!guests || !guests.length) return;
    for (const g of guests) drawGuest(c, g, pal, T, gust, calm, scale);
  }

  /** Заранее посчитать мех (иначе он считается при первом появлении гостя, ~десятки мс). */
  function prewarm(species) {
    for (const s of species || Object.keys(SPRITES)) if (SPRITES[s]) SPRITES[s]();
  }

  root.WinterGuestDraw = { drawGuests, drawGuest, prewarm };
})(globalThis);
