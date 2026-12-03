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
    if (sh.radius) return sh.radius(a);
    const c = Math.cos(a - sh.rot), s = Math.sin(a - sh.rot);
    return 1 / Math.sqrt((c / sh.rx) * (c / sh.rx) + (s / sh.ry) * (s / sh.ry)) * (1 + sh.egg * Math.sin(a));
  }

  const SHAPE = { cx: 0, cy: 0, rot: 0, egg: 0, seed: 11, dens: 7, len: 1.6, edgeLen: 1.4, flow: 0.45, edge: 16, noEdge: false, edgeMask: null,
    fadeTop: 0, // верх части плавно гаснет на этой высоте (ноги уходят в тело без шва); 0 — не гаснет
    rimK: 1,   // сила светлого ободка на пушинках края (на тёмных «чулках» меньше)
    radius: null }; // свой контур: радиус по углу (тело и голова одной кулькой); null — эллипс rx × ry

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
            let alpha = clamp((r - dist) * S * 0.7 + 0.3, 0, 1);
            if (sh.fadeTop > 0) alpha *= smooth01(-sh.ry, -sh.ry + sh.fadeTop, uy);
            if (alpha <= 0) continue;
            const c = sh.col(ux, uy, nx, ny), k = 0.64 + 0.46 * lam, o = ((py - y0) * bw + (px - x0)) * 4;
            d[o] = clamp(c[0] * k + rim * 90 + lam * 12, 0, 255);
            d[o + 1] = clamp(c[1] * k + rim * 95 + lam * 5, 0, 255);
            d[o + 2] = clamp(c[2] * k + rim * 105 - lam * 2, 0, 255);
            d[o + 3] = 255 * alpha;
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
        const fade = sh.fadeTop > 0 ? smooth01(-sh.ry, -sh.ry + sh.fadeTop, uy) : 1;
        if (fade <= 0.02) continue;
        x.globalAlpha = fade;
        x.strokeStyle = rgba(c[0] * k * 0.8, c[1] * k * 0.8, c[2] * k * 0.8, 0.2); x.lineWidth = 0.3;
        x.beginPath(); x.moveTo(ux, uy); x.lineTo(ux + dx * L, uy + dy * L); x.stroke();
        const kk = Math.min(1.25, k * 1.16);
        x.strokeStyle = rgba(c[0] * kk, c[1] * kk, c[2] * kk, 0.34); x.lineWidth = 0.2;
        x.beginPath(); x.moveTo(ux + dx * L * 0.35, uy + dy * L * 0.35); x.lineTo(ux + dx * L * 1.05, uy + dy * L * 1.05); x.stroke();
        x.globalAlpha = 1;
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
          const k = 0.74 + 0.4 * lam, cc = mix([c[0] * k, c[1] * k, c[2] * k], [255, 248, 240], Math.min(0.7, rim * 0.75) * sh.rimK);
          x.strokeStyle = rgba(cc[0], cc[1], cc[2], 0.28 + rim * 0.3 * sh.rimK); x.lineWidth = 0.16 + rnd() * 0.1;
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

  // Снегирь — одна пухлая кулька: тело и голова одним мехом (контур — плавное объединение двух шаров), окрас по месту:
  // чёрная шапочка и «уздечка» у клюва, красные щёки и грудь (у самки — серо-бурые), серая спина, белое подхвостье.
  const BF_HEAD = { x: 4.6, y: -5.6, r: 5.5 }; // голова относительно середины тела
  const bullfinchBody = (male) => sprite("bf.body." + male, () => {
    const red = male ? [226, 80, 58] : [176, 160, 146], grey = male ? [132, 140, 152] : [142, 134, 126];
    const white = [240, 238, 234], black = [28, 30, 36], H = BF_HEAD;
    const radius = (a) => {
      const cs = Math.cos(a), sn = Math.sin(a);
      const rb = 1 / Math.sqrt((cs / 8.5) * (cs / 8.5) + (sn / 7.9) * (sn / 7.9));
      const d = cs * H.x + sn * H.y, disc = d * d - (H.x * H.x + H.y * H.y) + H.r * H.r;
      const rh = disc > 0 ? d + Math.sqrt(disc) : 0, k = 1.4;
      return Math.log(Math.exp(k * rb) + Math.exp(k * rh)) / k - 0.2;
    };
    return furSprite(28, 30, 13, 17, [{ rx: 9, ry: 9, seed: 21, dens: 12, len: 0.85, edgeLen: 0.6, flow: 0.3, radius, col: (ux, uy) => {
      const u = ux - H.x, v = uy - H.y, hd = Math.sqrt(u * u + v * v), head = smooth01(6.6, 4.0, hd);
      const br = smooth01(-2.4, 1.4, ux * 0.62 + uy * 0.8), wh = smooth01(3.8, 6.8, uy) * smooth01(1.5, -2.5, ux);
      let c = mix(mix(grey, red, br), white, wh);
      c = mix(c, mix(grey, red, smooth01(-3.0, -0.6, u)), head);
      const cap = smooth01(-0.1, -1.3, v - u * 0.15) * smooth01(7.4, 5.2, hd);
      const bib = smooth01(2.4, 3.8, u) * smooth01(-1.6, 0.6, v) * head;
      return mix(mix(c, black, cap), black, bib);
    } }]);
  });
  /** Сложенное крыло: плотный тёмный мех-перо вдоль бока, тонкая светлая полоса кроющих, мягкие края. */
  const bullfinchWing = () => sprite("bf.wing", () => {
    const dark = [40, 43, 50], deep = [20, 22, 26], bar = [212, 218, 225];
    return furSprite(20, 12, 11, 6, [{ rx: 7.5, ry: 2.75, rot: -0.24, egg: 0.06, seed: 27, dens: 16, len: 0.8, edgeLen: 0.7, flow: 0.15, rimK: 0.25, col: (ux, uy) => {
      const q = ux + 0.35 * uy, b = smooth01(0.4, 0.95, q) * smooth01(2.0, 1.45, q) * smooth01(2.6, 0.8, uy);
      return mix(mix(dark, deep, smooth01(-1, -6, ux)), bar, b * 0.9);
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

  // ---------- ноги из меха ----------
  /** Сегмент ноги из меха вдоль +y: сустав — в (0, 0), длина L, книзу сужается. stock — с какой доли длины начинается
   *  «чулок» цвета bottom; shade < 1 — дальняя нога (темнее). Пух по краю только с боков и снизу: верх уходит в тело. */
  const legSprite = (key, L, w, top, bottom, stock, seed, shade, fade = true) => sprite(`leg.${key}.${shade}.${fade}`, () => {
    const t = [top[0] * shade, top[1] * shade, top[2] * shade], b = [bottom[0] * shade, bottom[1] * shade, bottom[2] * shade], cy = L / 2 - 0.2;
    return furSprite(w + 5, L + 6, (w + 5) / 2, 2.5, [{ cx: 0, cy, rx: w / 2, ry: L / 2 + 0.9, egg: -0.4, seed, dens: 12, len: 0.7, edgeLen: 0.75, flow: 0.9,
      fadeTop: fade ? L * 0.45 : 0, rimK: 0.25, edgeMask: (a) => Math.sin(a) > -0.25, col: (ux, uy) => mix(t, b, smooth01(L * stock - 1, L * stock + 1.5, uy + cy)) }]);
  });
  /** Лапа: пушистая подушечка вперёд от щиколотки. */
  const pawSprite = (key, rx, ry, color, seed, shade) => sprite(`paw.${key}.${shade}`, () => {
    const c = [color[0] * shade, color[1] * shade, color[2] * shade];
    return furSprite(rx * 2 + 4, ry * 2 + 4, rx * 0.6 + 2, ry + 2, [{ cx: rx * 0.4, cy: 0, rx, ry, seed, dens: 14, len: 0.5, edgeLen: 0.6, flow: 0.2, rimK: 0.3, col: () => c }]);
  });
  const hareHindLeg = (k) => legSprite("hare.hf", 8.4, 3.2, [244, 244, 247], [226, 227, 234], 0.7, 81, k);
  const hareFrontUp = (k) => legSprite("hare.fu", 4.6, 3.0, [246, 246, 249], [236, 236, 241], 0.8, 83, k);
  const hareFrontLo = (k) => legSprite("hare.fl", 4.6, 1.9, [240, 240, 244], [250, 250, 252], 0.6, 84, k, false);
  const harePaw = (k) => pawSprite("hare", 1.7, 1.05, [248, 248, 250], 85, k);
  const foxUpper = (front, k, fade = true) => front ? legSprite("fox.fu", 7.6, 4.2, [210, 104, 42], [140, 66, 32], 0.8, 71, k, fade)
    : legSprite("fox.hu", 8.0, 5.6, [210, 102, 40], [160, 76, 32], 0.85, 73, k, fade);
  const foxLower = (front, k) => front ? legSprite("fox.fl", 7.0, 2.2, [150, 72, 32], [58, 38, 30], 0.2, 72, k, false)
    : legSprite("fox.hl", 6.6, 2.4, [176, 84, 34], [58, 38, 30], 0.35, 74, k, false);
  const foxPaw = (k) => pawSprite("fox", 1.55, 0.85, [52, 36, 29], 75, k);

  // ---------- раскрытое крыло снегиря ----------
  // Из перьев: маховые веером от кисти, второстепенные вдоль руки, светлая полоса больших кроющих, тёмные малые кроющие
  // у переднего края. На Mac рисуется векторами в каждом кадре со сжатием по y (взмах); здесь — один раз в спрайт
  // (ближнее и дальнее), в кадре — тот же спрайт со сжатием по y: толщина линий на Mac сжимается так же.
  const hexA = (n, a = 1) => `rgba(${n >> 16},${(n >> 8) & 255},${n & 255},${a})`;
  const lerp = (a, b, u) => a + (b - a) * u;
  const openWing = (near) => sprite("bf.open." + near, () => {
    const S = FUR_S, w = 20, h = 25, ox = 15.5, oy = 20.5, cv = canvasOf(w * S, h * S), x = cv.getContext("2d");
    x.scale(S, S); x.translate(ox, oy);
    const base = near ? "#363C46" : "#1F232A", tip = near ? "#111317" : "#08090B", edge = near ? hexA(0x66707C, 0.55) : hexA(0x3A4048, 0.5);
    const feather = (bx, by, ang, L, wd, top = base, bottom = tip, rachis = true) => {
      const dx = Math.cos(ang), dy = Math.sin(ang), nx = -dy, ny = dx, tx = bx + dx * L, ty = by + dy * L;
      x.beginPath(); x.moveTo(bx + nx * wd / 2, by + ny * wd / 2);
      x.quadraticCurveTo(bx + dx * L * 0.75 + nx * wd * 0.62, by + dy * L * 0.75 + ny * wd * 0.62, tx, ty);
      x.quadraticCurveTo(bx + dx * L * 0.75 - nx * wd * 0.62, by + dy * L * 0.75 - ny * wd * 0.62, bx - nx * wd / 2, by - ny * wd / 2);
      x.closePath();
      x.fillStyle = lin(x, bx, by, tx, ty, [[0, top], [1, bottom]]); x.fill();
      x.strokeStyle = edge; x.lineWidth = 0.22; x.stroke();
      if (rachis) {
        x.beginPath(); x.moveTo(bx, by); x.lineTo(bx + dx * L * 0.92, by + dy * L * 0.92);
        x.strokeStyle = near ? hexA(0x7A838E, 0.45) : hexA(0x40464E, 0.4); x.lineWidth = 0.15; x.stroke();
      }
    };
    const sh = [1.2, -0.6], wr = [-4.4, -8.6], arm = (t) => [lerp(sh[0], wr[0], t), lerp(sh[1], wr[1], t)];
    // Второстепенные маховые: назад вдоль руки (от тела наружу — длиннее).
    for (let i = 0; i < 6; i++) { const t = 0.08 + i * 0.17, [bx, by] = arm(t); feather(bx, by, Math.PI - 0.18 + 0.22 * t, 7.2 + 1.6 * t, 2.7); }
    // Первостепенные: веером от кисти к концу крыла, внешнее — длиннее и острее.
    for (let i = 4; i >= 0; i--) { const k = i / 4; feather(wr[0] + 0.4 * k, wr[1] + 0.9 * k, -2.2 - 0.55 * k, 11.0 - 2.2 * k, 2.3); }
    // Большие кроющие — та самая светлая полоса снегиря.
    for (let i = 0; i < 7; i++) {
      const t = 0.06 + i * 0.15, [bx, by] = arm(t);
      feather(bx, by, Math.PI - 0.35 + 0.3 * t, 3.6, 2.4, near ? "#9BA3AD" : "#5D646C", near ? "#E3E8EE" : "#8C939B", false);
    }
    // Малые кроющие и передний край крыла.
    for (let i = 0; i < 6; i++) {
      const t = 0.05 + i * 0.17, [px, py] = arm(t);
      feather(px + 0.5, py - 0.4, Math.PI - 0.5 + 0.3 * t, 2.4, 2.2, near ? "#2E333B" : "#181B20", near ? "#1E2228" : "#0E1013", false);
    }
    x.beginPath(); x.moveTo(sh[0], sh[1]); x.quadraticCurveTo(-0.6, -6.4, wr[0], wr[1]);
    x.strokeStyle = near ? "#2A2F36" : "#16191D"; x.lineWidth = 1.6; x.lineCap = "round"; x.stroke();
    return { cv, w, h, ox, oy, fit: new Map() };
  });

  const SPRITES = {
    penguin: () => [penguinBody(), penguinHead(), penguinFlip()],
    bullfinchMale: () => [bullfinchBody(true), bullfinchWing(), openWing(true), openWing(false)],
    bullfinchFemale: () => [bullfinchBody(false), bullfinchWing(), openWing(true), openWing(false)],
    hare: () => [hareBody(), hareHead(), hareEar(), hareTail(), ...[1, 0.8].flatMap((k) => [hareHindLeg(k), hareFrontUp(k), hareFrontLo(k), harePaw(k)])],
    fox: () => [foxBody(), foxHead(), foxTail(), ...[1, 0.66].flatMap((k) => [foxUpper(true, k), foxUpper(false, k), foxUpper(true, k, false), foxUpper(false, k, false), foxLower(true, k), foxLower(false, k), foxPaw(k)])],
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

  // ---------- ноги: шаг и два сустава (Kinematics.swift, из макета v6) ----------
  const ease = (u) => (u < 0.5 ? 2 * u * u : 1 - Math.pow(-2 * u + 2, 2) / 2);
  /** Шаг ноги (gaitFoot): смещение стопы от нейтрали; опора — назад по земле, перенос — дугой вперёд. */
  function gaitFoot(g, ph, duty, A, lift) {
    const v = (((g + ph) % 1) + 1) % 1;
    if (v < duty) return { dx: A - 2 * A * (v / duty), dy: 0, down: true, v };
    const w = (v - duty) / (1 - duty);
    return { dx: -A + 2 * A * ease(w), dy: -lift * Math.sin(Math.PI * w), down: false, v };
  }
  /** Два звена (бедро → сустав → стопа), k — в какую сторону гнётся сустав (ik2). Возвращает сустав. */
  function ik2(hx, hy, fx, fy, L1, L2, k) {
    const dx = fx - hx, dy = fy - hy, d = Math.sqrt(dx * dx + dy * dy);
    const dd = clamp(d, Math.abs(L1 - L2) + 0.01, L1 + L2 - 0.01);
    const a = Math.acos(clamp((L1 * L1 + dd * dd - L2 * L2) / (2 * L1 * dd), -1, 1)), t = Math.atan2(dy, dx) + k * a;
    return [hx + Math.cos(t) * L1, hy + Math.sin(t) * L1];
  }
  /** Сегмент ноги от a к b (ось +y спрайта — вдоль сегмента). */
  function seg(c, sp, ax, ay, bx, by) {
    c.save(); c.translate(ax, ay); c.rotate(Math.atan2(by - ay, bx - ax) - Math.PI / 2); spr(c, sp); c.restore();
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
  /** Раскрытое крыло: спрайт со сжатием по y (взмах w −1…1). */
  function drawOpenWing(c, w, near) {
    c.save(); c.translate(near ? 0.5 : 1.5, -11.5); c.scale(1, Math.max(0.08, Math.abs(w)) * (w < 0 ? -1 : 1));
    spr(c, openWing(near)); c.restore();
  }

  function bird(c, st, male, T, pal) {
    const fly = st.mode === "fly", open = fly && !st.folded;
    const f = 1 + st.fluff * 0.09, breath = Math.sin(T * 3.1 + st.x) * 0.015;
    const blink = blinkAt(T * 1.06, st.x * 3, 4.3, 0.14);
    if (!fly) contact(c, 0, 0, 7.5, 1.6, pal, 0.3);
    if (st.squash) c.scale(1 + st.squash * 0.14, 1 - st.squash * 0.2);
    // Голова — часть той же кульки: клюёт и наклоняет её всем телом от лапок.
    c.rotate(fly ? -0.08 : st.peck * 0.42 + st.tilt * 0.5);
    if (open) drawOpenWing(c, st.wing, false);
    // Хвост: чёрный, с белым подхвостьем (оно — в мехе тела).
    const tY = fly ? -9 : -4;
    c.beginPath(); c.moveTo(-5.5, -10.5); c.lineTo(-14, tY - 2); c.quadraticCurveTo(-12.6, tY, -14.2, tY + 1.4); c.lineTo(-5, -6.2); c.closePath();
    c.fillStyle = lin(c, -6, -9, -14, tY, [[0, "#23272E"], [1, "#101215"]]); c.fill();
    if (!fly) {
      c.strokeStyle = "#2C3036"; c.lineWidth = 0.9; c.lineCap = "round"; c.beginPath();
      c.moveTo(-0.6, -3); c.lineTo(-1, 0); c.moveTo(-2.6, 0); c.lineTo(0.6, 0.1); c.moveTo(2, -3); c.lineTo(2, 0); c.moveTo(0.6, 0); c.lineTo(3.6, 0.1);
      c.stroke();
    }
    c.save(); c.translate(0, -8.7); c.scale(f * (1 + breath), f * (1 + breath * 1.4));
    spr(c, bullfinchBody(male));
    if (!open) {
      spr(c, bullfinchWing(), 2.4, 0.9);
      // Концы маховых — тонкие, едва светлее, к хвосту.
      c.strokeStyle = "rgba(106,114,126,.32)"; c.lineWidth = 0.22; c.lineCap = "round"; c.beginPath();
      for (let t = 0; t < 4; t++) { c.moveTo(-3.2 - t * 1.1, -1.6 + t * 0.5); c.quadraticCurveTo(-6.0 - t * 0.9, -0.6 + t * 0.5, -8.4 - t * 0.6, 1.0 + t * 0.35); }
      c.stroke();
    }
    // Глаз и клюв — на голове той же кульки; поворот головы (head 1 → −1) сдвигает их по кругу.
    const turn = st.head;
    c.translate(BF_HEAD.x, BF_HEAD.y);
    c.beginPath(); c.moveTo(4.4 * turn, -1.5); c.quadraticCurveTo(7.7 * turn, -1, 7.4 * turn, 0.8); c.quadraticCurveTo(6.2 * turn, 2, 4.5 * turn, 1.8); c.closePath();
    c.fillStyle = lin(c, 0, -1.5, 0, 1.8, [[0, "#3A3F47"], [1, "#121417"]]); c.fill();
    if (turn > -0.3) { c.translate(2.5 * turn, -0.9); eye(c, 1.3, blink, "#1B1E24", "#33405A", "#050608"); }
    c.restore();
    if (open) drawOpenWing(c, st.wing, true);
  }

  // ---------- заяц-беляк ----------
  function hare(c, st, T, pal, quiet) {
    const hop = st.mode === "hop" && st.lift > 0.2, air = clamp(st.lift / 8, 0, 1);
    const breath = quiet ? 0 : Math.sin(T * 3.4), blink = blinkAt(T * 0.93, st.x, 4.6, 0.15);
    contact(c, -1, 0, 14 * (1 - 0.35 * air), 2.8 * (1 - 0.35 * air), pal, 0.34);
    c.translate(0, -st.lift);
    c.rotate(hop ? -0.18 * Math.sin(air * Math.PI) + (st.lift > 0 ? 0.08 : 0) : 0);
    // Лапы из того же белого меха: длинная задняя стопа под бедром, тонкие передние с двумя суставами.
    // В прыжке задние вытягиваются назад, передние тянутся вперёд. Дальние — темнее, под телом.
    const hind = (near) => {
      c.save(); c.translate((near ? -9.2 : -10.6) - 3.5 * air, -2.2 - 1.5 * air);
      // Стопа лежит вперёд (ось +y сегмента → вперёд по x); в прыжке отталкивается и уходит назад-вниз.
      c.rotate(-Math.PI / 2 + 0.12 + (hop ? 2.2 * air : 0));
      spr(c, hareHindLeg(near ? 1 : 0.8)); c.restore();
    };
    const front = (near) => {
      const k = near ? 1 : 0.8, sx = near ? 6.6 : 5.0, sy = -8.4, fx = sx + 0.8 + 4.5 * air, fy = -1.0 - 2.5 * air;
      const [jx, jy] = ik2(sx, sy, fx, fy, 4.2, 4.3, -1);
      seg(c, hareFrontLo(k), jx, jy, fx, fy);
      seg(c, hareFrontUp(k), sx, sy, jx, jy);
      c.save(); c.translate(fx, fy + 0.2); c.rotate(air * 0.6); spr(c, harePaw(k)); c.restore();
    };
    hind(false); front(false);
    spr(c, hareTail(), 14, 10.5);
    c.save(); c.translate(0, -11);
    c.scale((hop ? 1 + 0.15 * air : 1) * (1 + breath * 0.01), (hop ? 1 - 0.1 * air : 1) * (1 + breath * 0.015));
    spr(c, hareBody()); c.restore();
    hind(true); front(true);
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
  const FOX_EARS = [[-3.6, -0.25], [0.4, 0.05]];
  function fox(c, st, T, pal, g, quiet) {
    const trot = st.mode === "walk", pounce = st.mode === "pounce";
    const ph = st.ph, breath = quiet ? 0 : Math.sin(T * 2.6), blink = blinkAt(T * 1.1, st.x, 4.1, 0.15);
    contact(c, -2, 0, 24 * (pounce ? 0.6 : 1), 3.4, pal, pounce ? 0.18 : 0.34);
    c.translate(0, -st.lift);
    c.rotate(st.tilt);
    // Ноги из того же меха: пушистое бедро/плечо уходит в тело, голень тоньше, тёмный «чулок», пушистая лапа.
    // Рысь — диагональные пары, два сустава (gaitFoot + ik2). Дальние ноги темнее и рисуются под телом.
    const gait = ph * 0.5 / TAU, bob = trot ? -0.5 * (0.5 + 0.5 * Math.cos(gait * 2 * TAU)) : 0;
    const leg = (hx, hy, front, lph, near) => {
      const k = near ? 1 : 0.66, hipY = hy + bob;
      let fx, fy, down;
      // В прыжке ноги вытянуты: задние назад, передние вперёд (и бедро без растушёвки — оно торчит из-под тела).
      if (pounce) { fx = hx + (front ? 11.4 : -12.6); fy = hy + (front ? 8.4 : 9.2); down = false; }
      else {
        const f = gaitFoot(gait, lph, 0.5, trot ? 3.4 : 0, front ? 2.4 : 2);
        fx = hx + (front ? 0.6 : -0.4) + f.dx; fy = f.dy - 1.1; down = f.down;
      }
      const L2 = front ? 7.0 : 6.6, [jx, jy] = front ? ik2(hx, hipY, fx, fy, 7.2, L2, -1) : ik2(hx, hipY, fx, fy, 7.7, L2, 1);
      // Нога не дотягивается до цели (прыжок) — стопа там, куда достала голень.
      const fd = Math.hypot(fx - jx, fy - jy);
      if (fd > L2) { fx = jx + (fx - jx) / fd * L2; fy = jy + (fy - jy) / fd * L2; }
      seg(c, foxLower(front, k), jx, jy, fx, fy);
      seg(c, foxUpper(front, k, !pounce), hx, hipY, jx, jy);
      c.save(); c.translate(fx, fy + 0.3); c.rotate(down ? 0 : 0.8); spr(c, foxPaw(k)); c.restore();
    };
    // Хвост — пышный, покачивается. В прыжке он под ногами (задние ноги вытянуты к хвосту).
    const drawTail = () => {
      const swish = quiet ? 0 : Math.sin(T * 1.6) * 0.08 + g * 0.1 + (trot ? Math.sin(ph * 0.5) * 0.05 : 0);
      c.save(); c.translate(-12, -17); c.rotate(0.32 + swish + (pounce ? -0.4 : 0)); spr(c, foxTail()); c.restore();
    };
    if (pounce) drawTail();
    // Пары по диагонали: ближняя задняя с дальней передней.
    leg(-10.4, -15.4, false, 0.5, false);
    leg(8.6, -15.0, true, 0, false);
    // В прыжке и ближние ноги растут из-под тела: мех тела закрывает стык.
    if (pounce) { leg(-8.6, -15.6, false, 0, true); leg(10.0, -15.4, true, 0.5, true); }
    else drawTail();
    c.save(); c.translate(0, -17 + bob); c.scale(1 + breath * 0.008, 1 + breath * 0.016); spr(c, foxBody()); c.restore();
    if (!pounce) { leg(-8.6, -15.2, false, 0, true); leg(10.4, -14.8, true, 0.5, true); }
    // Голова, уши, морда.
    c.translate(13, -21.5 + bob); c.rotate(st.tilt * 0.4 + (pounce ? 0.5 : 0) + (st.mode === "stand" ? st.gaze * 0.06 : 0));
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
