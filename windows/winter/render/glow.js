"use strict";
// Сияющие звери «Зимы» на canvas: олень, лиса, сова из света, искры, следы-искры и отсвет на снегу —
// перенос GlowPainter.swift + GlowBeasts.swift (Mac), которые сами перенесены из макета v6 (buildGlowPart, drawGlowPart,
// drawFox, drawDeer, drawOwl, drawGuard). Часть тела готовится один раз на вид×тему: маска силуэта → «туманность» N
// (мягкий свет внутри), волоски света A и B (в кадре мерцают попеременно), ореол H (уменьшенная копия = размытие без
// фильтров), на светлой теме — белая аура Hw. Под плотность экрана держится заранее уменьшенная копия N/A/B (как у гостей).
// В кадре части только поворачиваются и масштабируются (drawImage), ноги — те же части по суставам шага.
// Поведение (поза, искры, следы) — core/glow.js; здесь только вид. Координаты кадра — DIP экрана, y вниз.
(function (root) {
  const D = root.WinterDraw;
  const { TAU, clamp, prng, hexA } = D;

  // ---------- мелочи ----------
  const R = 6; // пикселей части на единицу макета (GlowPainter.R)
  const canvasOf = (w, h) => {
    if (typeof OffscreenCanvas === "function") return new OffscreenCanvas(w, h);
    const c = document.createElement("canvas"); c.width = w; c.height = h; return c;
  };
  const ease = (u) => (u < 0.5 ? 2 * u * u : 1 - Math.pow(-2 * u + 2, 2) / 2);
  const smooth01 = (a, b, x) => { const u = clamp((x - a) / (b - a), 0, 1); return u * u * (3 - 2 * u); }; // Fur.smooth01
  const sq = (v) => v * v;
  const lerp = (a, b, u) => a + (b - a) * u;
  const C = () => root.WinterCore && root.WinterCore.WinterConstants;
  const printSeconds = () => (C() && C().glowPrintSeconds) || 2.4;

  /** Шаг ноги (glowGaitFoot): смещение стопы от нейтрали; опора — назад по земле, перенос — дугой вперёд. */
  function gaitFoot(g, ph, duty, A, lift) {
    const v = (((g + ph) % 1) + 1) % 1;
    if (v < duty) return { dx: A - 2 * A * (v / duty), dy: 0, down: true, v };
    const w = (v - duty) / (1 - duty);
    return { dx: -A + 2 * A * ease(w), dy: -lift * Math.sin(Math.PI * w), down: false, v };
  }
  /** Два звена (glowIK): бедро → сустав → стопа, k — в какую сторону гнётся сустав. */
  function ik(hx, hy, fx, fy, L1, L2, k) {
    const dx = fx - hx, dy = fy - hy, d = Math.sqrt(dx * dx + dy * dy);
    const dd = clamp(d, Math.abs(L1 - L2) + 0.01, L1 + L2 - 0.01);
    const a = Math.acos(clamp((L1 * L1 + dd * dd - L2 * L2) / (2 * L1 * dd), -1, 1)), t = Math.atan2(dy, dx) + k * a;
    return [hx + Math.cos(t) * L1, hy + Math.sin(t) * L1];
  }

  /** Цвета света (GlowPal): на тёмной теме свет складывается (lighter), на светлой — синие штрихи на белой ауре. */
  const PALS = {
    dark: { dark: true, op: "lighter", str: "214,238,255", fill: "rgba(110,176,255,0.15)", blob: "#9CCBFF", ba: 0.07, halo: "#7FBDFF",
      core: "#F4FBFF", mid: "#9FD0FF", ha: 0.55 },
    light: { dark: false, op: "source-over", str: "38,98,204", fill: "rgba(140,190,252,0.55)", blob: "#FFFFFF", ba: 0.3, halo: "#FFFFFF",
      core: "#2459B8", mid: "#7FB0F0", ha: 0.95 },
  };
  const pal = (dark) => (dark ? PALS.dark : PALS.light);

  /** Мягкая светящаяся точка (GlowDot): радиальный спрайт draw.js, вписанный в прямоугольник. */
  function dot(c, S, col, x, y, w, h, alpha) {
    if (!(alpha > 0.002) || !(w > 0) || !(h > 0)) return;
    c.globalAlpha = alpha;
    c.drawImage(D.glow(S, col), x, y, w, h);
  }

  /** Яркая линия из света (стержни перьев, рога): три слоя — широкий мягкий, средний, яркое ядро. */
  function stroke(x, pts, w, al, P) {
    if (pts.length < 2) return;
    x.save();
    x.globalCompositeOperation = P.op; x.lineCap = "round"; x.lineJoin = "round";
    const path = new Path2D(); path.moveTo(pts[0][0], pts[0][1]);
    for (let i = 1; i < pts.length; i++) path.lineTo(pts[i][0], pts[i][1]);
    for (const [k, a, col] of [[3.2, 0.07, P.mid], [1.7, 0.16, P.mid], [0.55, 0.75, P.core]]) {
      x.lineWidth = w * k; x.strokeStyle = hexA(col, al * a * (P.dark ? 1 : 0.9)); x.stroke(path);
    }
    x.restore();
  }

  // ---------- формы (GlowBeasts.swift; единицы макета, морда вправо, земля y = 0) ----------
  // Рога: ветви ближнего и дальнего рога (дальний сдвинут и приглушён).
  const ANTLER = (() => {
    const near = [
      [[1, -3], [0, -7.5], [-2.4, -12.5], [-3.4, -17.5], [-2.2, -22.5], [0.6, -26]],
      [[0, -7.5], [3.8, -10], [5.4, -13.2]],
      [[-2.4, -12.5], [1.6, -15.6], [2.8, -19]],
      [[-3.4, -17.5], [-0.2, -20.6], [0.4, -23.6]],
      [[-2.2, -22.5], [-5.4, -25.6], [-6.6, -28.4]],
    ];
    const out = [];
    for (const far of [true, false]) for (const pts of near) out.push({ pts: pts.map(([x, y]) => (far ? [x * 0.9 + 2.4, y * 0.94 + 0.4] : [x, y])), far });
    return out;
  })();
  // Маховые перья совы: основание → кончик.
  const OWL_PRIM = [0, 1, 2, 3, 4, 5].map((i) => {
    const t = i / 5, b = [lerp(1.6, -8, t), lerp(-15, -13.4, t)], th = lerp(0.12, -0.62, t), L = 12.6 - i * 1.2;
    return [b, [b[0] + Math.sin(th) * L, b[1] - Math.cos(th) * L]];
  });

  /** Сегмент ноги вдоль +y от 0 до L: сверху широкий и уходит в тело (без шва), книзу тоньше; bulge — мышца сзади. */
  function legSeg(L, wt, wb, seed, { up = 2, bulge = 0, bright = 0 } = {}) {
    const h = wt / 2, b = wb / 2, p = new Path2D();
    p.moveTo(-h - bulge, -up);
    p.bezierCurveTo(-h - bulge, -up - wt * 0.7, h, -up - wt * 0.7, h, -up);
    p.bezierCurveTo(h * 0.95, L * 0.45, b + 0.15, L * 0.75, b, L);
    p.bezierCurveTo(b, L + wb * 0.8, -b, L + wb * 0.8, -b, L);
    p.bezierCurveTo(-b - 0.15, L * 0.75, -h * 0.9 - bulge * 0.8, L * 0.4, -h - bulge, -up);
    p.closePath();
    return { seed, box: [-h - bulge - 0.6, -up - wt * 0.8, wt + bulge + 1.2, L + up + wt * 0.8 + wb + 0.6], dens: 6.5, len: [0.4, 1], path: p, noFill: true,
      flow: (x) => [x * 0.18, 1], weight: (x, y) => (0.15 + 0.6 * smooth01(-up, L * 0.3, y)) + bright * smooth01(L * 0.35, L, y) };
  }

  const DEFS = {
    fox: () => ({
      torso: { seed: 31, box: [-19, -29, 41, 20], dens: 4, len: [0.7, 1.6],
        path: new Path2D("M12,-21.5 C4,-23.2 -6,-22.8 -13,-20.8 C-17.2,-19.6 -18.4,-15.4 -16.2,-12.6 C-14.8,-11 -12.6,-10.3 -10.4,-10.8 C-7,-12.2 0,-12.8 6,-12.2 C9,-11.8 11,-10.6 12.8,-10.2 C15.4,-10.6 17,-13.6 17.4,-16.4 C18.6,-19 19.6,-21.6 20.4,-24 L16.4,-27.6 C15.4,-25 14,-22.8 12,-21.5 Z"),
        flow: (x, y) => [x > 13 ? -0.2 : -1, y > -14 ? 1 : x > 13 ? 0.8 : 0.22],
        weight: (x, y) => 0.35 + 0.65 * Math.exp(-(sq(x - 14) / 50 + sq(y + 17) / 30)) + 0.2 * Math.exp(-(sq(x + 13) / 30 + sq(y + 15) / 20)) },
      head: { seed: 33, box: [-6, -12, 19, 18], dens: 5, len: [0.5, 1.1],
        path: new Path2D("M-4.5,2.5 C-5.6,-.5 -4.8,-3.6 -2.6,-5.2 L-2.4,-11 C-.8,-9 .2,-7.4 .6,-6.2 C1.4,-6.6 2.2,-6.6 2.8,-6.4 L3.6,-11.4 C4.6,-9.2 4.8,-7 4.4,-5.2 C6.4,-4 8.8,-2.4 11.4,-1.2 C12,-.6 11.8,.2 11,.5 C8.6,1.2 6,2 4,3 C2.6,4.6 .4,5.4 -1.6,5 C-3,4.6 -4,3.8 -4.5,2.5 Z"),
        flow: (x, y) => (y < -5.5 ? [0.1, -1] : x > 4 ? [-1, 0.08] : [-0.8, 0.7]),
        weight: (x, y) => 0.45 + 0.55 * Math.exp(-(sq(x - 2.5) / 18 + sq(y + 2) / 10)),
        custom: (k) => { k.line(k.ax, [[5.4, -2.6], [6.6, -2.1]], 0.5, 0.7); k.line(k.ax, [[11.2, -0.3], [11.3, -0.2]], 0.9, 0.9); } },
      fu: legSeg(7.2, 4.4, 1.9, 61, { up: 2.6 }), fl: legSeg(5.8, 2.2, 1.5, 62, { up: 1.4, bright: 0.45 }),
      hu: legSeg(7.4, 5.4, 2, 63, { up: 3, bulge: 1.2 }), hl: legSeg(6.2, 2.4, 1.5, 64, { up: 1.4, bright: 0.45 }),
      paw: { seed: 65, box: [-1.4, -1.5, 4.6, 2.8], dens: 8, len: [0.3, 0.65],
        path: new Path2D("M-.9,-.6 C-.6,-1.3 1.6,-1.4 2.6,-.7 C3.2,-.2 3,.6 2.2,.8 C1,1 -.6,.9 -1,.3 Z"), flow: () => [1, -0.2], weight: () => 0.95 },
      tail: { seed: 35, box: [-28, -8, 30, 13], dens: 4, len: [1, 2.3],
        path: new Path2D("M1,-2 C-5,-5.5 -13,-7 -20,-5.6 C-24.5,-4.6 -27.5,-1.6 -26.6,1 C-25.4,3.6 -21,4.4 -15,3.6 C-9,2.8 -4,2 1,2 Z"),
        flow: (x, y) => [-1, y * 0.1], weight: (x) => 0.35 + 0.65 * smooth01(-16, -25, x) },
    }),
    deer: () => ({
      torso: { seed: 41, box: [-23, -31, 41, 16], dens: 4, len: [0.6, 1.4],
        path: new Path2D("M12,-29 C3,-30 -8,-29.6 -14.5,-27.6 C-18.6,-26.4 -20,-22.6 -19,-19.6 C-18.2,-17.4 -16.4,-16 -14,-16 C-8.5,-17.4 2,-17.8 8,-17.2 C11,-16.8 13,-16.2 14.4,-16.6 C16.8,-18.4 17.6,-22.4 16.6,-25.6 C15.6,-27.6 14,-28.8 12,-29 Z M-18.8,-27.6 C-21,-28 -22,-26 -21,-24.6 C-20.2,-23.8 -19,-24.6 -18.6,-25.6 Z"),
        flow: (x, y) => [x > 12 ? -0.3 : -1, y > -19 ? 0.9 : x > 12 ? 0.9 : 0.15],
        weight: (x, y) => 0.3 + 0.7 * Math.exp(-(sq(x - 12) / 50 + sq(y + 23) / 30)) + 0.15 * Math.exp(-(sq(x + 14) / 30 + sq(y + 21) / 25)) },
      neck: { seed: 43, box: [-5, -18, 14, 22], dens: 4, len: [0.6, 1.4],
        path: new Path2D("M-4.5,-1.5 C-3,-7 -.5,-12 2.4,-16.4 L8,-14.6 C6.6,-9.6 5.6,-4 4.6,2 C1.4,2.6 -2.6,1.2 -4.5,-1.5 Z"),
        flow: () => [-0.35, 1], weight: (x, y) => 0.5 + 0.5 * smooth01(0, -14, y) },
      head: { seed: 45, box: [-9, -8, 22, 14], dens: 5, len: [0.5, 1.1],
        path: new Path2D("M-1.6,-1 C0,-3 3,-3.6 5,-3.1 C7.6,-2.4 10,-.9 11.6,.9 C12.2,1.7 11.6,2.6 10.6,2.7 C8,3.1 5,3.9 2.6,4.6 C.4,5 -1.6,3.6 -2.2,1.4 Z M.2,-2.4 C-2.6,-5.8 -6.2,-6.6 -7.8,-5.8 C-5.8,-3.8 -2.8,-1.8 .2,-1.2 Z"),
        flow: (x, y) => (y < -2 && x < 0 ? [-1, -0.4] : [-1, 0.2]), weight: (x, y) => 0.5 + 0.5 * Math.exp(-(sq(x - 4) / 16 + y * y / 8)),
        custom: (k) => { k.line(k.ax, [[5.2, -0.9], [6.3, -0.6]], 0.5, 0.8); k.line(k.ax, [[11.1, 1.6], [11.2, 1.7]], 0.8, 0.8); } },
      fu: legSeg(8.6, 4.2, 1.6, 71, { up: 2.6 }), fl: legSeg(7.6, 1.8, 1.1, 72, { up: 1.4, bright: 0.3 }),
      hu: legSeg(8.4, 6, 1.8, 73, { up: 3, bulge: 1.4 }), hl: legSeg(9.4, 2, 1.1, 74, { up: 1.4, bright: 0.3 }),
      paw: { seed: 75, box: [-1.2, -1.8, 3.4, 2.6], dens: 7, len: [0.25, 0.5],
        path: new Path2D("M-.7,-1.4 L.9,-1.4 L1.7,.3 L-.8,.3 Z"), flow: () => [0, 1], weight: () => 1 },
      antlers: { seed: 47, box: [-9, -31, 17, 30], dens: 0,
        mask: (x) => {
          x.lineWidth = 1.6; x.lineCap = "round";
          for (const { pts } of ANTLER) { x.beginPath(); x.moveTo(pts[0][0], pts[0][1]); for (let i = 1; i < pts.length; i++) x.lineTo(pts[i][0], pts[i][1]); x.stroke(); }
        },
        custom: (k) => {
          for (const { pts, far } of ANTLER) {
            const w = far ? 0.8 : 1, al = far ? 0.5 : 1;
            k.line(k.nx, pts, w, al);
            // Волоски света вдоль ветвей.
            for (let i = 0; i < pts.length - 1; i++) {
              const p0 = pts[i], p1 = pts[i + 1], L = Math.hypot(p1[0] - p0[0], p1[1] - p0[1]), ux = (p1[0] - p0[0]) / L, uy = (p1[1] - p0[1]) / L;
              const m = Math.ceil(L * 7);
              for (let j = 0; j < m; j++) {
                const t = k.rnd(), x = p0[0] + (p1[0] - p0[0]) * t + (k.rnd() - 0.5) * 0.7, y = p0[1] + (p1[1] - p0[1]) * t + (k.rnd() - 0.5) * 0.7;
                const l = 0.6 + k.rnd() * 1.2;
                const x2 = x + ux * l + (k.rnd() - 0.5) * 0.4, y2 = y + uy * l + (k.rnd() - 0.5) * 0.4;
                k.line(j & 1 ? k.ax : k.bx, [[x, y], [x2, y2]], 0.2, 0.5 * al);
              }
            }
          }
        } },
    }),
    owl: () => {
      const flyWing = new Path2D("M3,.5 C4.5,-5 4,-10.5 2,-15 L-8.5,-13.5 L-10,-11.4 L-9,-10.6 L-10.4,-8.6 L-9.2,-7.8 L-10.2,-5.6 L-8.8,-4.8 L-9.2,-2.6 L-7,-.5 C-4,.8 0,.8 3,.5 Z");
      for (const [b, t] of OWL_PRIM) {
        const dx = t[0] - b[0], dy = t[1] - b[1], L = Math.hypot(dx, dy), nx = -dy / L, ny = dx / L, w = 1.75;
        flyWing.moveTo(b[0] - nx * w, b[1] - ny * w);
        flyWing.quadraticCurveTo(b[0] + dx * 0.55 - nx * w * 1.3, b[1] + dy * 0.55 - ny * w * 1.3, t[0], t[1]);
        flyWing.quadraticCurveTo(b[0] + dx * 0.55 + nx * w * 1.3, b[1] + dy * 0.55 + ny * w * 1.3, b[0] + nx * w, b[1] + ny * w);
        flyWing.closePath();
      }
      return {
        body: { seed: 51, box: [-11, -22, 22, 24], dens: 4, len: [0.6, 1.3],
          path: new Path2D("M0,-21 C7,-21 10.5,-15 10.5,-9 C10.5,-3 7,1 0,1 C-7,1 -10.5,-3 -10.5,-9 C-10.5,-15 -7,-21 0,-21 Z"),
          flow: (x) => [x * 0.07, 1], weight: (x, y) => 0.35 + 0.65 * Math.exp(-(x * x / 40 + sq(y + 14) / 30)),
          custom: (k) => {
            for (const [cx, cy] of [[-3, -12], [2.5, -12.5], [-0.5, -9], [-4, -6.5], [3, -6.5], [-0.5, -4]]) {
              k.line(k.ax, [[cx - 1.1, cy - 0.5], [cx, cy + 0.4], [cx + 1.1, cy - 0.5]], 0.35, 0.45);
            }
          } },
        wing: { seed: 53, box: [4, -19, 9, 24], dens: 4.4, len: [0.6, 1.4],
          path: new Path2D("M6.2,-17.5 C10.4,-15.6 11.9,-10 11.4,-4 C11.1,-1 10.3,1.6 8.8,3.6 L8.2,1.6 L7.2,3.8 L6.6,1.4 L5.6,3.2 C5.1,-2.4 5,-11.6 6.2,-17.5 Z"),
          flow: () => [0.08, 1], weight: (x, y) => 0.45 + 0.55 * smooth01(-14, 2, y),
          custom: (k) => {
            k.line(k.ax, [[9.6, -6], [8.8, 3.6]], 0.45, 0.8);
            k.line(k.ax, [[8.4, -5], [7.2, 3.8]], 0.45, 0.8);
            k.line(k.ax, [[7, -4], [5.6, 3.2]], 0.45, 0.7);
            for (const yy of [-13, -9.5]) k.line(k.ax, [[6.4, yy], [7.6, yy + 1], [8.8, yy + 0.3], [10, yy + 1.2], [10.9, yy + 0.4]], 0.35, 0.45);
          } },
        head: { seed: 55, box: [-11, -33, 22, 16], dens: 5, len: [0.5, 1.1],
          path: new Path2D("M0,-32.5 C8.5,-32.5 10.5,-27 10,-23.5 C9.5,-19.5 5,-17.5 0,-17.5 C-5,-17.5 -9.5,-19.5 -10,-23.5 C-10.5,-27 -8.5,-32.5 0,-32.5 Z"),
          flow: (x, y) => {
            for (const ex of [-3.8, 3.8]) { const dx = x - ex, dy = y + 24.6; if (dx * dx + dy * dy < 21) return [dx, dy]; }
            return [x * 0.6, y + 25];
          },
          weight: (x, y) => {
            let w = 0.35;
            for (const ex of [-3.8, 3.8]) { const r = Math.hypot(x - ex, y + 24.6); w += 0.45 * Math.exp(-sq(r - 4.2) / 1.2); }
            return w;
          },
          custom: (k) => {
            for (const s of [-1, 1]) {
              const pts = [];
              for (let i = 0; i <= 14; i++) { const a = (s > 0 ? -0.15 : Math.PI + 0.15) + s * (-i / 14) * 3.4; pts.push([s * 3.8 + Math.cos(a) * 4.6, -24.6 + Math.sin(a) * 4.6]); }
              k.line(k.ax, pts, 0.5, 0.9);
            }
            k.line(k.ax, [[-1.6, -27.8], [0, -25.6], [1.6, -27.8]], 0.4, 0.5);
          } },
        flyWing: { seed: 59, box: [-17, -30, 23, 33], dens: 3, len: [0.7, 1.6], path: flyWing,
          flow: (x, y) => [x * 0.5, y], weight: (x, y) => 0.4 + 0.6 * smooth01(-4, -22, y),
          custom: (k) => {
            for (const [b, t] of OWL_PRIM) { k.line(k.ax, [b, t], 0.55, 1); k.line(k.bx, [b, t], 0.55, 1); }
            for (const yy of [-4, -8.5, -12]) k.line(k.ax, [[2.6, yy], [0, yy + 0.8], [-3, yy + 0.2], [-6, yy + 0.9], [-8.6, yy + 0.3]], 0.32, 0.45);
          } },
      };
    },
  };

  // ---------- построение части (один раз на вид×тему) ----------
  const DIRS = [[1, 0], [-1, 0], [0, 1], [0, -1], [0.7, 0.7], [-0.7, 0.7], [0.7, -0.7], [-0.7, -0.7]];

  function build(def, dark) {
    const pad = 7, P = pal(dark), S = D.sprites(dark), rnd = prng(def.seed || 7);
    const [bx, by, bw, bh] = def.box;
    const W = Math.ceil((bw + pad * 2) * R), H = Math.ceil((bh + pad * 2) * R), ox = bx - pad, oy = by - pad;
    const setT = (x) => x.setTransform(R, 0, 0, R, -ox * R, -oy * R);
    // Маска силуэта: «внутри» и поиск края без проверки по контуру.
    const mk = canvasOf(W, H), mx = mk.getContext("2d", { willReadFrequently: true });
    setT(mx); mx.fillStyle = "#fff"; mx.strokeStyle = "#fff";
    if (def.path) mx.fill(def.path);
    if (def.mask) def.mask(mx);
    const md = mx.getImageData(0, 0, W, H).data;
    const inside = (x, y) => { const px = ((x - ox) * R) | 0, py = ((y - oy) * R) | 0; return px >= 0 && py >= 0 && px < W && py < H && md[(py * W + px) * 4 + 3] > 100; };
    const canvas = () => { const cv = canvasOf(W, H), x = cv.getContext("2d"); setT(x); x.globalCompositeOperation = P.op; x.lineCap = "round"; return [cv, x]; };
    const [N, nx] = canvas(), [A, ax] = canvas(), [B, bxc] = canvas();
    // Туманность.
    if (def.path && !def.noFill) { nx.fillStyle = P.fill; nx.fill(def.path); }
    const pick = () => { for (let t = 0; t < 12; t++) { const x = bx + rnd() * bw, y = by + rnd() * bh; if (inside(x, y)) return [x, y]; } return null; };
    let cnt = 0;
    for (let py = 0; py < H; py += 2) for (let px = 0; px < W; px += 2) if (md[(py * W + px) * 4 + 3] > 100) cnt++;
    const area = cnt * 4 / (R * R), nb = Math.round(area * 0.16);
    const weight = def.weight || (() => 0.6), flow = def.flow || (() => [-1, 0]);
    for (let i = 0; i < nb; i++) {
      const p = pick(); if (!p) continue;
      const w = weight(p[0], p[1]), r = 2.2 + rnd() * 3.6;
      dot(nx, S, P.blob, p[0] - r, p[1] - r, r * 2, r * 2, P.ba * (0.3 + w));
    }
    nx.globalAlpha = 1;
    // Волоски.
    const inner = [], n = Math.round(area * (def.dens ?? 3.2)), [l0, l1] = def.len || [0.6, 1.5];
    for (let i = 0; i < n; i++) {
      const p = pick(); if (!p) continue;
      const [x, y] = p, w = weight(x, y);
      let [dx, dy] = flow(x, y);
      let m = Math.max(1e-9, Math.sqrt(dx * dx + dy * dy)); dx /= m; dy /= m;
      let ex = 0, ey = 0;
      for (const [u, v] of DIRS) if (!inside(x + u * 1.3, y + v * 1.3)) { ex += u; ey += v; }
      const isEdge = ex !== 0 || ey !== 0;
      let L = l0 + (l1 - l0) * rnd();
      if (isEdge) {
        const q = Math.max(1e-9, Math.sqrt(ex * ex + ey * ey));
        dx = dx * 0.8 + ex / q * 0.6; dy = dy * 0.8 + ey / q * 0.6;
        m = Math.max(1e-9, Math.sqrt(dx * dx + dy * dy)); dx /= m; dy /= m; L *= 1.1;
        rnd(); // как на Mac: тот же ход генератора, что у сбора точек края в макете
      } else if (inner.length < 14 && rnd() < 0.02) inner.push([x, y, rnd() * TAU]);
      dx += (rnd() - 0.5) * 0.35; dy += (rnd() - 0.5) * 0.35;
      const ctx = i & 1 ? ax : bxc;
      const al = (dark ? 0.1 + 0.2 * rnd() : 0.15 + 0.22 * rnd()) * (0.35 + 0.65 * w), bend = (rnd() - 0.5) * 0.5 * L;
      ctx.lineWidth = 0.14 + rnd() * 0.2;
      const x1 = x + dx * L, y1 = y + dy * L, mx2 = (x + x1) / 2 - dy * bend, my2 = (y + y1) / 2 + dx * bend;
      ctx.strokeStyle = `rgba(${P.str},${al})`;
      ctx.beginPath(); ctx.moveTo(x - dx * L * 0.15, y - dy * L * 0.15); ctx.quadraticCurveTo(mx2, my2, x1, y1); ctx.stroke();
      if (isEdge) {
        ctx.strokeStyle = `rgba(${P.str},${al * 0.45})`;
        ctx.beginPath(); ctx.moveTo(x1, y1); ctx.lineTo(x1 + dx * L * 0.6, y1 + dy * L * 0.6); ctx.stroke();
      }
    }
    if (def.custom) def.custom({ ax, bx: bxc, nx, rnd, line: (x, pts, w, al) => stroke(x, pts, w, al, P) });
    // Ореол — уменьшенная копия всего.
    const hw = Math.max(4, Math.ceil(W / 6)), hh = Math.max(4, Math.ceil(H / 6));
    const small = () => { const cv = canvasOf(hw, hh), x = cv.getContext("2d"); x.imageSmoothingQuality = "high"; return [cv, x]; };
    const [Hc, hx] = small();
    for (const img of [N, A, B]) hx.drawImage(img, 0, 0, hw, hh);
    let Hw = null;
    if (!dark) {
      const [wc, wx] = small();
      wx.drawImage(Hc, 0, 0);
      wx.globalCompositeOperation = "source-in"; wx.fillStyle = "#FFFFFF"; wx.fillRect(0, 0, hw, hh);
      Hw = wc;
      hx.globalCompositeOperation = "source-in"; hx.fillStyle = P.mid; hx.fillRect(0, 0, hw, hh);
    }
    return { N, A, B, H: Hc, Hw, ox, oy, w: W / R, h: H / R, inner, ph: rnd() * TAU, fit: new Map() };
  }

  const sets = new Map();
  /** Готовый набор частей вида на тему (строится при первом обращении; лучше заранее — prewarm). */
  function parts(kind, dark) {
    const key = kind + (dark ? "d" : "l");
    let s = sets.get(key);
    if (!s) {
      s = {};
      const defs = DEFS[kind]();
      for (const name of Object.keys(defs)) s[name] = build(defs[name], dark);
      sets.set(key, s);
    }
    return s;
  }

  // ---------- копия под плотность экрана ----------
  // Часть посчитана с запасом (6 px на единицу), на экране зверь ~2–4 px на единицу. Уменьшать в каждом кадре
  // билинейно — тонкие волоски рябят; поэтому держим копию N/A/B, уменьшенную заранее ступенями по 2× (как у гостей).
  let density = R;
  const fitQ = () => Math.min(R, Math.ceil(density * 1.25 * 2) / 2); // шаг 0.5 px/ед; запас на голову ×1.2 и крылья совы
  function fitted(G) {
    const q = fitQ();
    if (q >= R * 0.8) return G;
    let f = G.fit.get(q);
    if (f) return f;
    const down = (img) => {
      let src = img, k = R;
      const W = img.width, H = img.height;
      while (k / 2 >= q) {
        const nx = canvasOf(Math.max(1, Math.round(W * k / 2 / R)), Math.max(1, Math.round(H * k / 2 / R))), x = nx.getContext("2d");
        x.imageSmoothingQuality = "high"; x.drawImage(src, 0, 0, nx.width, nx.height); src = nx; k /= 2;
      }
      if (k !== q) {
        const nx = canvasOf(Math.max(1, Math.ceil(W * q / R)), Math.max(1, Math.ceil(H * q / R))), x = nx.getContext("2d");
        x.imageSmoothingQuality = "high"; x.drawImage(src, 0, 0, nx.width, nx.height); src = nx;
      }
      return src;
    };
    f = { N: down(G.N), A: down(G.A), B: down(G.B) };
    G.fit.set(q, f);
    return f;
  }

  // ---------- кадр части ----------
  const AURA = 1, BODY = 2; // проходы: сначала ореолы всего зверя, потом тела (как GlowPass.aura / .body)
  let S = null; // спрайты точек текущей темы (draw.js)

  function drawPart(c, G, a, T, P, pass) {
    if (!G || !(a > 0)) return;
    c.save();
    c.globalCompositeOperation = P.op;
    if (pass === AURA) {
      if (G.Hw) {
        c.globalAlpha = a;
        c.drawImage(G.Hw, G.ox - 5, G.oy - 5, G.w + 10, G.h + 10);
        c.drawImage(G.Hw, G.ox - 2, G.oy - 2, G.w + 4, G.h + 4);
      }
      c.globalAlpha = a * P.ha; c.drawImage(G.H, G.ox - 2, G.oy - 2, G.w + 4, G.h + 4);
    } else {
      const F = fitted(G);
      c.globalAlpha = a; c.drawImage(F.N, G.ox, G.oy, G.w, G.h);
      const tw = 0.5 + 0.5 * Math.sin(T * 1.6 + G.ph);
      c.globalAlpha = a * (0.5 + 0.5 * tw); c.drawImage(F.A, G.ox, G.oy, G.w, G.h);
      c.globalAlpha = a * (1 - 0.5 * tw); c.drawImage(F.B, G.ox, G.oy, G.w, G.h);
      // Искорки внутри.
      const col = P.dark ? "#FFFFFF" : "#5A93DE", ka = P.dark ? 0.9 : 0.6;
      for (const [x, y, ph] of G.inner) {
        const k = Math.max(0, Math.sin(T * 2.3 + ph));
        if (k < 0.2) continue;
        const r = 0.7 + k * 1.1;
        dot(c, S, col, x - r, y - r, r * 2, r * 2, a * k * ka);
      }
    }
    c.restore();
  }

  /** Нога из света: сегменты сужаются, в суставах свет складывается (у совы — лапки и клюв). */
  function lightLimb(c, pts, w0, w1, a, P, pass) {
    if (pass === AURA || pts.length < 2) return;
    c.save();
    c.globalCompositeOperation = P.op; c.lineCap = "round"; c.lineJoin = "round";
    const up = new Path2D(); up.moveTo(pts[0][0], pts[0][1]); up.lineTo(pts[1][0], pts[1][1]);
    const lo = new Path2D(); lo.moveTo(pts[1][0], pts[1][1]); for (let i = 2; i < pts.length; i++) lo.lineTo(pts[i][0], pts[i][1]);
    const layers = P.dark ? [[3.4, 0.07, P.halo], [1.9, 0.2, P.mid], [0.8, 0.62, P.core]] : [[3.4, 0.18, "#FFFFFF"], [1.8, 0.34, P.mid], [0.62, 0.42, P.core]];
    for (const [k, al, col] of layers) {
      const core = k < 1;
      c.strokeStyle = hexA(col, al * a * (core ? 0.8 : 1)); c.lineWidth = core ? Math.min(w0 * k, 0.75) : w0 * k; c.stroke(up);
      c.strokeStyle = hexA(col, al * a); c.lineWidth = core ? Math.min(w1 * k, 0.6) : w1 * k; c.stroke(lo);
    }
    c.restore();
  }

  function drawLeg(c, Sx, front, hip, j, ank, paw, pawRot, a, T, P, pass) {
    const seg = (G, p0, p1) => {
      c.save(); c.translate(p0[0], p0[1]); c.rotate(Math.atan2(p1[1] - p0[1], p1[0] - p0[0]) - Math.PI / 2);
      drawPart(c, G, a, T, P, pass); c.restore();
    };
    seg(front ? Sx.fu : Sx.hu, hip, j);
    seg(front ? Sx.fl : Sx.hl, j, ank);
    c.save(); c.translate(paw[0], paw[1]); c.rotate(pawRot); drawPart(c, Sx.paw, a, T, P, pass); c.restore();
  }

  function eyeDot(c, x, y, w, h, a, P, pass) {
    if (pass === AURA) return;
    c.save(); c.globalCompositeOperation = P.op;
    dot(c, S, P.dark ? "#FFFFFF" : "#2F6CC4", x, y, w, h, a * (P.dark ? 1 : 0.85));
    c.restore();
  }

  // ---------- звери (начало координат — опора: земля под зверем или точка совы) ----------
  const FOX_LEGS = [[-13, -12.6, 0, false, false], [11, -12.2, 0.5, true, false], [-11.4, -12.4, 0.5, false, true], [12.6, -12, 0, true, true]];
  function fox(c, st, T, P, s, a, quiet, pass) {
    const F = parts("fox", P.dark);
    const tr = st.mode === "trot", g = st.g || 0, breath = quiet ? 0 : Math.sin(T * 2.1) * 0.25;
    const bob = -1.8 + (tr ? -0.8 * (0.5 + 0.5 * Math.cos(g * 4 * Math.PI)) : breath * 0.3), pitch = tr ? Math.sin(g * 4 * Math.PI) * 0.015 : 0;
    c.save(); c.scale(s * (st.dir || 1), s);
    const A = tr ? 6.6 : 0;
    const leg = ([hx, hy0, ph, front, near]) => {
      const f = gaitFoot(g, ph, 0.5, A, front ? 3 : 2.6);
      const nx = hx + (front ? 0.6 : -0.4) + f.dx, ankY = f.dy - 1, hy = hy0 + bob + 1;
      const j = front ? ik(hx, hy, nx, ankY, 7.2, 5.8, -1) : ik(hx, hy, nx, ankY, 7.4, 6.2, 1);
      drawLeg(c, F, front, [hx, hy], j, [nx, ankY], f.down ? [nx, f.dy - 0.8] : [nx, ankY], f.down ? 0 : 0.9, a * (near ? 1 : 0.5), T, P, pass);
    };
    for (const L of FOX_LEGS) if (!L[4]) leg(L);
    c.save(); c.translate(-15.5, -19.5 + bob); c.rotate((tr ? -0.1 : 0.12) + Math.sin(T * (tr ? 5.2 : 1.9)) * (tr ? 0.05 : 0.1));
    drawPart(c, F.tail, a, T, P, pass); c.restore();
    c.save(); c.translate(0, bob); c.rotate(pitch); c.scale(1, 1 + breath * 0.012);
    drawPart(c, F.torso, a, T, P, pass); c.restore();
    for (const L of FOX_LEGS) if (L[4]) leg(L);
    c.save(); c.translate(18.6, -25.8 + bob * 1.1);
    c.rotate(-(st.look || 0) * 0.32 + (tr ? Math.sin(g * 4 * Math.PI) * 0.04 : Math.sin(T * 0.9) * 0.02));
    drawPart(c, F.head, a, T, P, pass);
    const blink = (T * 1.1) % 3.6 < 0.12;
    eyeDot(c, 5.9 - 1.4, -2.4 - (blink ? 0.3 : 1.1), 2.8, blink ? 0.6 : 2.2, a, P, pass);
    c.restore();
    c.restore();
  }

  const DEER_LEGS = [[-15.6, -17.6, 0.5, false, false], [11.8, -16.8, 0.75, true, false], [-14, -17.4, 0, false, true], [13.4, -16.6, 0.25, true, true]];
  function deer(c, st, T, P, s, a, quiet, pass) {
    const Dp = parts("deer", P.dark);
    const wk = st.mode === "walk", g = st.g || 0, breath = quiet ? 0 : Math.sin(T * 1.8) * 0.25;
    const bob = wk ? -0.45 * (0.5 + 0.5 * Math.cos(g * 4 * Math.PI)) : breath * 0.3;
    c.save(); c.scale(s * (st.dir || 1), s);
    const A = wk ? 8.4 : 0;
    const leg = ([hx, hy0, ph, front, near]) => {
      const f = gaitFoot(g, ph, 0.62, A, front ? 3.6 : 3);
      const nx = hx + (front ? 0.4 : -0.8) + f.dx, ankY = f.dy - 1.4, hy = hy0 + bob + 1;
      const j = front ? ik(hx, hy, nx, ankY, 8.6, 7.6, -1) : ik(hx, hy, nx, ankY, 8.4, 9.4, 1);
      drawLeg(c, Dp, front, [hx, hy], j, [nx, ankY], f.down ? [nx, f.dy - 0.3] : [nx, ankY + 0.9], f.down ? 0 : 1, a * (near ? 1 : 0.5), T, P, pass);
    };
    for (const L of DEER_LEGS) if (!L[4]) leg(L);
    c.save(); c.translate(0, bob); c.scale(1, 1 + breath * 0.01); drawPart(c, Dp.torso, a, T, P, pass); c.restore();
    for (const L of DEER_LEGS) if (L[4]) leg(L);
    const nk = st.neck || 0;
    c.save(); c.translate(13.5 + Math.max(0, nk) * 1.2, -27 + bob + Math.max(0, nk) * 2.6); c.rotate(nk + (wk ? Math.sin(g * 4 * Math.PI) * 0.03 : 0));
    drawPart(c, Dp.neck, a, T, P, pass);
    c.translate(5.2, -15.6); c.rotate(nk * 0.5 - 0.05); c.scale(1.2, 1.2);
    c.save(); c.translate(1.2, -3.2); c.rotate((st.ear || 0) * 0.2); c.translate(-1.2, 3.2); drawPart(c, Dp.antlers, a, T, P, pass); c.restore();
    drawPart(c, Dp.head, a, T, P, pass);
    if (pass !== AURA) {
      // Искры на концах рогов.
      c.save(); c.globalCompositeOperation = P.op;
      const col = P.dark ? "#FFFFFF" : "#3F7FD0";
      for (const { pts, far } of ANTLER) {
        const [tx, ty] = pts[pts.length - 1], k = 0.5 + 0.5 * Math.sin(T * 3.1 + tx * 2 + ty), r = 1 + k * 1.4;
        dot(c, S, col, tx - r, ty - r, r * 2, r * 2, a * k * (far ? 0.5 : 1) * (P.dark ? 1 : 0.7));
      }
      c.restore();
    }
    const blink = (T * 0.9) % 4.1 < 0.13;
    eyeDot(c, 5.7 - 1.3, -0.7 - (blink ? 0.3 : 1), 2.6, blink ? 0.6 : 2, a, P, pass);
    c.restore();
    c.restore();
  }

  function owl(c, st, T, P, s, a, pass) {
    const O = parts("owl", P.dark);
    c.save(); c.scale(s * (st.dir || 1), s);
    if (st.mode === "perch") {
      const breath = Math.sin(T * 1.7) * 0.02, land = st.land || 0, t = st.turn || 0;
      c.scale(1 + land * 0.06, 1 - land * 0.08);
      c.save(); c.scale(1 + breath, 1 + breath); drawPart(c, O.body, a, T, P, pass); c.restore();
      for (const side of [1, -1]) {
        c.save(); c.scale(side, 1); c.translate(0, -land * 2); c.rotate(-land * 0.5); drawPart(c, O.wing, a, T, P, pass); c.restore();
      }
      // Голова поворачивается почти на месте — как у настоящей совы.
      c.save(); c.translate(t * 1.6, 0); c.translate(0, -25); c.scale(1 - Math.abs(t) * 0.08, 1); c.translate(0, 25);
      drawPart(c, O.head, a, T, P, pass); c.restore();
      for (const ex of [-3.8, 3.8]) {
        const r = st.blink ? 1.6 : 2.8;
        eyeDot(c, ex + t * 2.4 - r, -24.6 - (st.blink ? 0.35 : r), r * 2, st.blink ? 0.7 : r * 2, a, P, pass);
        eyeDot(c, ex + t * 2.4 - r * 0.6, -24.6 - (st.blink ? 0.2 : r * 0.6), r * 1.2, st.blink ? 0.4 : r * 1.2, a, P, pass);
      }
      lightLimb(c, [[t * 2.2, -23], [t * 2.2, -21.4]], 0.9, 0.5, a, P, pass);
      for (const fx of [-3.2, 3.2]) lightLimb(c, [[fx, 0.4], [fx + 0.9 * (fx < 0 ? -1 : 1), 1.8]], 0.8, 0.5, a * 0.8, P, pass);
    } else {
      // Летит на зрителя с раскинутыми крыльями: крылья машут вокруг плеч.
      const f = st.flap || 0;
      c.rotate((st.dir || 1) * 0.1); c.translate(0, 14);
      for (const side of [-1, 1]) {
        c.save(); c.scale(side, 1); c.translate(5.5, -16); c.rotate(-f * 0.55);
        c.transform(0, -1, -1, 0, 0, 0); c.scale(1.2, 1.1 + 0.1 * Math.abs(f));
        drawPart(c, O.flyWing, a, T, P, pass); c.restore();
      }
      c.save(); c.scale(0.86, 0.86); c.translate(0, -2);
      drawPart(c, O.body, a, T, P, pass); drawPart(c, O.head, a, T, P, pass);
      for (const ex of [-3.8, 3.8]) eyeDot(c, ex - 2.6, -24.6 - 2.6, 5.2, 5.2, a, P, pass);
      c.restore();
    }
    c.restore();
  }

  // ---------- сцена зверя: отсвет, зверь, следы, искры ----------
  const lightRadius = (b) => (b.kind === "deer" ? 50 : b.kind === "fox" ? 44 : 30) * b.s / 1.4;
  /** Середина тела (как GlowBeast.center), если ядро её не дало. */
  function centerOf(b) {
    if (b.center) return b.center;
    const p = b.pose, s = b.s;
    if (b.kind === "owl") return { x: p.x, y: p.y - (p.mode === "perch" ? 14 * s : 4) };
    return { x: p.x, y: b.groundY - (b.kind === "deer" ? 24 : 15) * s };
  }
  const live = (b) => b && b.pose && b.pose.mode !== "gone";

  /** Рамка всего, что рисует поле, в DIP экрана (y вниз): {x, y, w, h} или null. */
  function bounds(f) {
    if (!f) return null;
    let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
    const add = (x, y, w, h) => { if (x < x0) x0 = x; if (y < y0) y0 = y; if (x + w > x1) x1 = x + w; if (y + h > y1) y1 = y + h; };
    const b = f.beast;
    if (live(b)) {
      const s = b.s, owlB = b.kind === "owl", bx = b.pose.x, by = owlB ? b.pose.y : b.groundY;
      // У оленя шире, чем на Mac (±48): опущенная к снегу голова с рогами уходит вперёд на ~70 единиц.
      const box = b.kind === "deer" ? [-74, -92, 148, 104] : b.kind === "fox" ? [-52, -48, 104, 58]
        : b.pose.mode === "perch" ? [-26, -46, 52, 56] : [-48, -48, 96, 90];
      add(bx + box[0] * s, by + box[1] * s, box[2] * s, box[3] * s);
      const rw = lightRadius(b), c = centerOf(b);
      add(c.x - rw * 1.4, c.y - rw * 1.4, rw * 2.8, rw * 2.8);
    }
    for (const p of f.sparks || []) add(p.x - 4, p.y - 4, 8, 8);
    for (const p of f.prints || []) add(p.x - 5, p.y - 3, 10, 6);
    if (!(x1 > x0)) return null;
    const ax = Math.floor(x0 - 4), ay = Math.floor(y0 - 4);
    return { x: ax, y: ay, w: Math.ceil(x1 + 4) - ax, h: Math.ceil(y1 + 4) - ay };
  }

  /**
   * Нарисовать поле. c уже переведён в DIP экрана (y вниз); scale — пикселей устройства на DIP (под неё уменьшенные копии).
   * T — время сцены, с; brightness — яркость света (0.4…1); light — отсвет на снег и окна; quiet — меньше движения.
   */
  function draw(c, f, T, dark, brightness, light, quiet, scale) {
    if (!f) return;
    const P = pal(dark), k = brightness == null ? 1 : brightness;
    S = D.sprites(dark);
    c.save();
    const b = f.beast;
    if (live(b)) {
      const st = b.pose, a = (st.a || 0) * k, s = b.s, cen = centerOf(b), x = st.x;
      density = Math.max(0.5, s * (scale || 1));
      if (light && a > 0) {
        const sy = b.kind === "owl" ? (st.mode === "perch" ? st.y : st.y + 34) : b.groundY, rw = lightRadius(b), col = dark ? "#8CC8FF" : "#7FB0E8";
        c.globalCompositeOperation = P.op;
        dot(c, S, col, x - rw, sy - rw * 0.2, rw * 2, rw * 0.4, a * (dark ? 0.5 : 0.22));
        dot(c, S, col, x - rw * 1.4, cen.y - rw * 1.4, rw * 2.8, rw * 2.8, a * (dark ? 0.18 : 0.07));
        c.globalCompositeOperation = "source-over"; c.globalAlpha = 1;
      }
      for (const pass of [AURA, BODY]) {
        c.save();
        if (b.kind === "owl") { c.translate(st.x, st.y); owl(c, st, T, P, s, a, pass); }
        else if (b.kind === "deer") { c.translate(st.x, b.groundY); deer(c, st, T, P, s, a, quiet, pass); }
        else if (b.kind === "fox") { c.translate(st.x, b.groundY); fox(c, st, T, P, s, a, quiet, pass); }
        c.restore();
      }
    }
    c.globalCompositeOperation = P.op;
    const prints = f.prints, sparks = f.sparks;
    if (prints && prints.length) {
      const ps = printSeconds(), col = dark ? "#CDEBFF" : "#6FA8E8", pa = (dark ? 0.9 : 0.55) * k;
      for (const p of prints) {
        const age = T - p.t0;
        if (age < 0 || age > ps) continue;
        const q = 1 - age / ps, r = 2 + q * 1.6;
        dot(c, S, col, p.x - r, p.y - r * 0.6, r * 2, r * 1.2, q * pa);
      }
    }
    if (sparks && sparks.length) {
      const img = D.glow(S, dark ? "#D6EEFF" : "#5E98E2"), sa = (dark ? 1 : 0.75) * k;
      for (const p of sparks) {
        const a = clamp(p.life / p.l0, 0, 1) * (0.55 + 0.45 * Math.sin(T * 14 + p.x * 3)) * sa, r = p.r * 1.9;
        if (!(a > 0.002)) continue;
        c.globalAlpha = a;
        c.drawImage(img, p.x - r, p.y - r, r * 2, r * 2);
      }
    }
    c.restore();
  }

  /** Собрать части заранее (в простое, не в кадре); со scale — сразу и копии под плотность экрана. */
  function prewarm(kind, dark, scale) {
    const kinds = kind ? [kind] : Object.keys(DEFS);
    for (const kd of kinds) {
      if (!DEFS[kd]) continue;
      const set = parts(kd, !!dark);
      if (scale) {
        const core = root.WinterCore && root.WinterCore.GlowBeast;
        const sc = core ? new core(kd, 0).s : { deer: 1.15, fox: 1.5, owl: 1.45 }[kd] * ((C() && C().decorScale) || 1.35); // масштабы как в макете v6
        density = Math.max(0.5, sc * scale);
        for (const name of Object.keys(set)) fitted(set[name]);
      }
    }
  }

  root.WinterGlowDraw = { draw, bounds, prewarm };
})(globalThis);
