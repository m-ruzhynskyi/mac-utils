"use strict";
// Сугроб на одной кромке (окно, панель задач, земля) — как `Drift` на Mac. Координаты экранные, y вниз, в DIP.
// Форма (`base`) — от зерна и ширины, рост — `fill` 0…1 по времени. Высота в точке = base × fill × предел.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function (require) {
  const { WinterRandom, WinterMath: M } = require("./random");
  const { WinterConstants: C } = require("./constants");

  const span = (a, b) => ({ a, b });
  /** Предел сугроба на панели задач (Windows): между окном и землёй, как в макете Windows. */
  const BAR_MAX_HEIGHT = 30;

  class Drift {
    /**
     * kind: "window" | "dock" | "ground" — как на Mac; "bar" — только Windows: сугроб по верху панели задач, он же «земля»
     * (как в макете: высокие наносы по бокам, низко над значками, у часов сходит на нет).
     * dip — провал: у земли {a, b} под Доком; у панели задач {a, b, tray} — значки и начало области уведомлений.
     */
    constructor({ kind, seed, left, width, edgeY, fill = 0, dip = null }) {
      this.kind = kind;
      this.seed = seed;
      this.left = left;
      this.width = Math.max(0, width);
      this.edgeY = edgeY;
      this.fill = M.clamp(fill, 0, 1);
      this.dip = dip;
      if (kind === "window") { this.maxHeight = C.windowMaxHeight; this.roughness = 1; }
      else if (kind === "dock") { this.maxHeight = C.dockMaxHeight; this.roughness = 1; }
      else if (kind === "bar") { this.maxHeight = BAR_MAX_HEIGHT; this.roughness = 0.5; }
      else { this.maxHeight = C.groundMaxHeight; this.roughness = 0.45; }
      this.visible = [span(left, left + this.width)];
      this.extraVersion = 0;
      this.rebuild();
    }

    get step() { return C.driftStep; }
    get right() { return this.left + this.width; }
    get overhang() { return this.kind === "window" ? C.windowOverhang : this.kind === "dock" ? C.dockOverhang : 0; }
    /** Сугроб снизу, на котором стоят снеговик, ёлка и звери: земля или панель задач. */
    get isFloor() { return this.kind === "ground" || this.kind === "bar"; }

    /** Форма: огибающая × шум из четырёх синусов, фазы — из зерна (как `buildDrift` в макете). */
    rebuild() {
      const r = new WinterRandom(this.seed * 7919);
      const step = this.step, width = this.width;
      const n = Math.max(2, Math.ceil(width / step) + 1);
      const ph = [0, 1, 2, 3].map(() => r.next() * 2 * Math.PI);
      this.base = new Array(n);
      for (let i = 0; i < n; i++) {
        const x = i * step, u = width > 0 ? x / width : 0;
        const env = this.envelope(u, this.left + x);
        const nz = 1 + this.roughness * (0.2 * Math.sin(x * 0.043 + ph[0]) + 0.14 * Math.sin(x * 0.12 + ph[1])
          + 0.07 * Math.sin(x * 0.29 + ph[2]) + 0.035 * Math.sin(x * 0.71 + ph[3]));
        this.base[i] = env * nz;
      }
      // Горки от упавших комьев: прибавка высоты в точках формы, pt (не зависит от fill).
      this.extra = new Array(n).fill(0);
      this.extraVersion += 1;
      r.next(); // фаза нижней кромки (зарезервирована в спецификации)
      this.drips = [];
      this.icicles = [];
      if (this.kind === "window" || this.kind === "dock") {
        const k = Math.max(2, M.roundHalfAway(width / 45));
        for (let j = 0; j < k; j++) this.drips.push([12 + r.next() * Math.max(0, width - 24), 2.5 + r.next() * 5, 1.2 + r.next() * 3.6]);
        this.drips.push([-1.5, 4, 3 + r.next() * 3]);
        this.drips.push([width + 1.5, 4, 3 + r.next() * 3]);
      }
      if (this.kind === "dock" || this.kind === "bar") {
        const k = M.roundHalfAway(width / 22);
        for (let j = 0; j < k; j++) this.icicles.push([8 + r.next() * Math.max(0, width - 16), 3 + r.next() * 8, 1 + r.next() * 1.4]);
      }
    }

    envelope(u, absX) {
      if (this.kind === "bar") return this.barEnvelope(absX);
      if (this.kind !== "ground") return 0.3 + 0.7 * Math.pow(Math.sin(Math.PI * M.clamp(u, 0, 1)), 0.45);
      // Высокие наносы по краям экрана, низко под панелью задач (как земля в макете).
      const dip = this.dip;
      if (!dip) return 0.82 + 0.18 * Math.sin(absX * 0.03);
      const soft = Math.max(40, (dip.b - dip.a) * 0.2);
      const l = 1 - M.smoothstep(dip.a - soft, dip.a + soft * 0.4, absX);
      const rr = M.smoothstep(dip.b - soft * 0.4, dip.b + soft, absX);
      return 0.13 + 0.87 * Math.max(l * (0.78 + 0.22 * Math.sin(absX * 0.03)), rr * (0.82 + 0.18 * Math.sin(absX * 0.028 + 1)));
    }

    barEnvelope(x) {
      const d = this.dip;
      if (!d) return 0.82 + 0.18 * Math.sin(x * 0.03);
      const soft = Math.max(40, (d.b - d.a) * 0.4);
      const l = d.a > soft ? 1 - M.smoothstep(d.a - soft, d.a, x) : 0;
      const r = M.smoothstep(d.b, d.b + soft * 0.75, x) * (1 - M.smoothstep(d.tray - 44, d.tray, x));
      return 0.1 + 0.9 * Math.max(l * (0.72 + 0.28 * Math.sin(x * 0.03 + 0.4)), r * (0.8 + 0.2 * Math.sin(x * 0.035 + 2)));
    }

    /** Высота сугроба в абсолютной точке x; вне кромки — 0. */
    height(x) {
      const rel = x - this.left;
      if (!(rel >= 0 && rel <= this.width) || this.base.length === 0) return 0;
      const i = M.clamp(rel / this.step, 0, this.base.length - 1);
      const i0 = Math.floor(i), i1 = Math.min(this.base.length - 1, i0 + 1);
      const f = i - i0;
      const bump = this.extra.length === this.base.length ? M.lerp(this.extra[i0], this.extra[i1], f) : 0;
      return M.lerp(this.base[i0], this.base[i1], f) * this.fill * this.maxHeight + bump;
    }

    /** Предел прибавки от упавших комьев, pt: окно, Док, земля (панель задач Windows — как земля). */
    get landCap() { return this.kind === "window" ? C.landCap[0] : this.kind === "dock" ? C.landCap[1] : C.landCap[2]; }

    /** Ком упал в точку x: горка шириной ~3 × amount точек формы (как `bump` в макете). */
    bump(x, amount) {
      if (!(amount > 0) || !this.extra.length) return;
      const i = M.roundHalfAway((x - this.left) / this.step);
      const w = Math.max(3, M.roundHalfAway(amount * 3));
      let changed = false;
      for (let j = -w; j <= w; j++) {
        const k = i + j;
        if (k < 0 || k >= this.extra.length) continue;
        const v = Math.min(this.landCap, this.extra[k] + amount * 0.55 * (1 - Math.abs(j) / (w + 1)));
        if (v !== this.extra[k]) { this.extra[k] = v; changed = true; }
      }
      if (changed) this.extraVersion += 1;
    }

    /** Снег стряхнули: остаётся доля keep наросшего, горки от комьев почти пропадают. */
    shed(keep) { this.fill *= keep; this.clearExtra(0.2); }

    clearExtra(keep = 0) {
      if (!this.extra.some((v) => v > 0)) return;
      this.extra = this.extra.map((v) => v * keep);
      this.extraVersion += 1;
    }

    top(x) { return this.edgeY - this.height(x); }

    /** Низ шапки (свисает за кромку). */
    bottom(x) {
      const rel = x - this.left;
      let y = this.edgeY + 1.5 + 0.7 * Math.sin(rel * 0.37 + this.seed);
      for (const [cx, w, l] of this.drips) { const q = (rel - cx) / w; y += l * Math.exp(-q * q) * (0.4 + 0.6 * this.fill); }
      return y;
    }

    get peak() {
      let m = 0, e = 0;
      for (const b of this.base) if (b > m) m = b;
      for (const v of this.extra) if (v > e) e = v;
      return m * this.fill * this.maxHeight + e;
    }

    move(dx, dy) {
      this.left += dx;
      this.edgeY += dy;
      this.visible = this.visible.map((s) => span(s.a + dx, s.b + dx));
    }

    /** Кромка изменилась: та же ширина — просто сдвиг; иначе форма от того же зерна, наросшее сохраняется. */
    reshape(left, width, edgeY) {
      if (Math.abs(width - this.width) < 0.5) return this.move(left - this.left, edgeY - this.edgeY);
      this.left = left;
      this.width = Math.max(0, width);
      this.edgeY = edgeY;
      this.rebuild();
    }

    setDip(dip) {
      const same = (a, b) => (a === b) || (a && b && a.a === b.a && a.b === b.b && a.tray === b.tray);
      if (same(dip, this.dip)) return;
      this.dip = dip;
      this.rebuild();
    }

    grow(dt, density) {
      const full = this.kind === "window" ? C.windowFullSeconds : this.kind === "dock" ? C.dockFullSeconds : C.groundFullSeconds;
      const k = C.densityGrowth[Math.min(4, Math.max(0, density - 1))];
      this.fill = Math.min(1, this.fill + (dt / full) * k);
    }

    /** Отпечаток для сравнения «изменилось ли» между опросами. */
    signature() { return `${this.kind}:${this.seed}:${this.left}:${this.width}:${this.edgeY}:${this.fill}:${this.extraVersion}:${this.visible.map((s) => s.a + "-" + s.b).join(",")}`; }
  }

  /**
   * Видимые куски кромки окна: всё, что не закрыто окнами впереди, не уходит за экран и не короче минимума.
   * occluders — рамки {x, y, w, h} окон впереди; capHeight — на сколько вверх от кромки поднимается сугроб.
   */
  function visibleSpans(edge, y, occluders, clip, capHeight) {
    let spans = [span(Math.max(edge.a, clip.a), Math.min(edge.b, clip.b))].filter((s) => s.b - s.a > 0);
    for (const o of occluders) {
      if (!(o.y <= y + 1 && o.y + o.h >= y - capHeight)) continue;
      const ox0 = o.x, ox1 = o.x + o.w;
      spans = spans.flatMap((s) => {
        if (ox1 <= s.a || ox0 >= s.b) return [s];
        const out = [];
        if (ox0 > s.a) out.push(span(s.a, ox0));
        if (ox1 < s.b) out.push(span(ox1, s.b));
        return out;
      });
      if (!spans.length) break;
    }
    return spans.filter((s) => s.b - s.a >= C.minVisibleSegment);
  }

  /**
   * Провал сугроба панели задач: значки по центру (Windows 11) или слева (Windows 10, «выравнивание слева»),
   * часы и значки уведомлений справа. Точных рамок кнопок система не даёт — доли ширины, как в макете.
   */
  function barDip(left, width, centered) {
    const tray = left + width - Math.min(260, width * 0.15);
    if (centered) { const half = Math.min(width * 0.14, 420); const c = left + width / 2; return { a: c - half, b: c + half, tray }; }
    return { a: left, b: left + Math.min(width * 0.36, 720), tray };
  }

  return { Drift, visibleSpans, span, barDip, BAR_MAX_HEIGHT };
});
