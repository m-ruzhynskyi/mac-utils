"use strict";
// Снеговики и ёлки (этап 3) — как `Decor.swift` на Mac (docs/winter-behavior.md, «Снеговики и ёлки»). Координаты локальные
// (y вниз, DIP), `y` декорации — точка опоры (низ). Логика без DOM: её проходят тесты в Node и общий вектор `snowman`.
// Отличие Windows: Дока нет — «земля» (anchor "ground") — сугроб панели задач или низа экрана, а без сугроба — верх
// панели задач (или низ экрана). Опора на окне — { window: id }: декорация едет вместе с окном.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function (require) {
  const { WinterRandom, WinterMath: M } = require("./random");
  const { WinterConstants: C } = require("./constants");

  const GROUND = "ground";
  const sameAnchor = (a, b) => a === b || (!!a && !!b && typeof a === "object" && typeof b === "object" && a.window === b.window);
  const isGround = (a) => a === GROUND;

  /** Шапка (из зерна): ведро, вязаная, нет. Шарф: красный, синий, зелёный. */
  const HATS = ["bucket", "beanie", "none"];
  const SCARVES = ["red", "blue", "green"];

  class WinterDecor {
    constructor({ id, kind, tiers = [], scale = 1, x, y, anchor, offset, seed }) {
      this.id = id; this.kind = kind; this.tiers = tiers; this.scale = scale; this.x = x; this.y = y;
      this.anchor = anchor; this.offset = offset; this.vy = 0; this.roll = 0; this.seed = seed;
      this.hidden = false; this.dragging = false; this.melt = null;
    }

    get isBall() { return this.kind === "snowman" && this.tiers.length === 1; }
    get hat() { return HATS[this.seed % 3]; }
    get scarf() { return SCARVES[Math.floor(this.seed / 3) % 3]; }

    /** Центры ярусов относительно опоры (отрицательные): нижний утоплен в снег, следующий заходит в нижний. */
    get tierCenters() {
      const out = [];
      this.tiers.forEach((r, i) => {
        if (i === 0) out.push(-r * (1 - C.ballSink));
        else out.push(out[i - 1] - this.tiers[i - 1] - r + C.tierOverlap * r);
      });
      return out;
    }

    /** Рамка для мыши: тело без веток и хвостов шарфа. */
    get hitRect() {
      if (this.kind === "snowman") {
        if (!this.tiers.length) return { x: this.x, y: this.y, w: 0, h: 0 };
        const r0 = this.tiers[0], rt = this.tiers[this.tiers.length - 1], top = this.tierCenters[this.tiers.length - 1];
        const hatH = this.tiers.length >= 2 && this.hat !== "none" ? rt * 0.9 : 0;
        const topY = this.y + top - rt - hatH;
        return { x: this.x - r0, y: topY, w: 2 * r0, h: this.y - topY + 2 };
      }
      const w = C.treeHalfWidth * this.scale, h = C.treeHeight * this.scale;
      return { x: this.x - w, y: this.y - h, w: 2 * w, h: h + 2 };
    }
  }

  class DecorField {
    constructor(seed) {
      this.items = [];
      this.trail = []; // { x, width, t0 } — примятый снег на земле
      this.trailVersion = 0;
      this.nextID = 1;
      this.rng = new WinterRandom(seed * 977 + 13);
      this.grab = null; // { id, dx, dy }
    }
    get snowmanCount() { return this.items.filter((i) => i.kind === "snowman" && i.melt == null).length; }
    get treeCount() { return this.items.filter((i) => i.kind === "tree" && i.melt == null).length; }
    get draggingID() { return this.grab ? this.grab.id : null; }
    item(id) { return this.items.find((i) => i.id === id) || null; }
  }

  // Методы сцены (WinterScene.prototype): this — сцена с floor, windowDrifts, shed, geometry, baseY.
  const decorMethods = {
    // ---------- опоры ----------
    /** Верх опоры в точке x или null, если опоры там нет (кромка окна не видна). */
    surfaceTop(anchor, x) {
      if (isGround(anchor)) {
        const f = this.floor;
        return f && x >= f.left && x <= f.right ? f.top(x) : this.groundLine;
      }
      const d = anchor && this.windowDrifts.get(anchor.window);
      if (!d || !d.visible.some((s) => x >= s.a && x <= s.b)) return null;
      return d.top(x);
    },

    /** Линия земли без сугроба: верх панели задач внизу или низ экрана. */
    get groundLine() { return this.baseY ?? this.geometry.h; },

    /** Левый край и ширина опоры (декорация на окне едет вместе с ним). */
    surfaceSpan(anchor) {
      if (isGround(anchor)) return { a: 0, b: this.geometry.w };
      const d = anchor && this.windowDrifts.get(anchor.window);
      return d ? { a: d.left, b: d.right } : null;
    },

    /** Первая опора под точкой: кромка окна или земля — что выше, но не выше точки больше чем на dropTolerance. */
    surfaceBelow(x, y) {
      let best = { anchor: GROUND, top: this.surfaceTop(GROUND, x) };
      for (const id of [...this.windowDrifts.keys()].sort((a, b) => a - b)) {
        const a = { window: id }, top = this.surfaceTop(a, x);
        if (top == null || top < y - C.dropTolerance || top >= best.top) continue;
        best = { anchor: a, top };
      }
      return best;
    },

    // ---------- появление ----------
    /** Alt-клик по сугробу или «Слепить снеговика»: ком на земле. null — уже maxSnowmen. */
    addBall(x = null) {
      const dc = this.decor;
      if (dc.snowmanCount >= C.maxSnowmen) return null;
      const r = C.ballStartRadius;
      const px = M.clamp(x ?? this.freeGroundX(r * 3), r, this.geometry.w - r);
      const id = dc.nextID++;
      const seed = 1 + Math.floor(dc.rng.next() * 900);
      const top = this.surfaceTop(GROUND, px);
      dc.items.push(new WinterDecor({ id, kind: "snowman", tiers: [r], x: px, y: top + r * C.ballSink, anchor: GROUND, offset: px, seed }));
      return id;
    },

    /** «Добавить ёлку». null — уже maxTrees. */
    addTree(x = null) {
      const dc = this.decor;
      if (dc.treeCount >= C.maxTrees) return null;
      const scale = 0.9 + dc.rng.next() * 0.2;
      const half = C.treeHalfWidth * scale;
      const px = M.clamp(x ?? this.freeGroundX(half * 1.3), half, this.geometry.w - half);
      const id = dc.nextID++;
      const top = this.surfaceTop(GROUND, px);
      dc.items.push(new WinterDecor({ id, kind: "tree", scale, x: px, y: top + 1, anchor: GROUND, offset: px, seed: 1 + Math.floor(dc.rng.next() * 900) }));
      return id;
    },

    /** Свободное место на земле: подальше от других декораций и не над значками панели задач. */
    freeGroundX(halfWidth) {
      const W = this.geometry.w, dc = this.decor;
      const lo = Math.min(W / 2, 40 + halfWidth), hi = Math.max(W / 2, W - 40 - halfWidth);
      const dip = this.floor && this.floor.kind === "bar" ? this.floor.dip : null;
      let best = { x: W * 0.8, score: -Infinity };
      for (let i = 0; i < 16; i++) {
        const x = lo + dc.rng.next() * (hi - lo);
        let score = dc.items.length ? Math.min(...dc.items.map((it) => Math.abs(it.x - x) - halfWidth - it.hitRect.w / 2)) : W;
        if (dip && x > dip.a - halfWidth && x < dip.b + halfWidth) score -= W;
        if (score > best.score) best = { x, score };
      }
      return best.x;
    },

    // ---------- мышь ----------
    beginDrag(id, p) {
      const it = this.decor.item(id);
      if (!it || it.melt != null) return;
      this.decor.grab = { id, dx: p.x - it.x, dy: p.y - it.y };
      it.dragging = true;
      it.vy = 0;
    },

    /** Тянут. Ком у самой опоры катится: растёт с путём и оставляет след; поднятый выше — просто несут. */
    dragDecor(p, time) {
      const g = this.decor.grab, it = g && this.decor.item(g.id);
      if (!it) return;
      const W = this.geometry.w, H = this.geometry.h, half = it.hitRect.w / 2;
      const nx = M.clamp(p.x - g.dx, half, W - half), ny = M.clamp(p.y - g.dy, 0, H);
      if (it.isBall) {
        const r = it.tiers[0];
        const s = this.surfaceBelow(nx, ny - r);
        const base = s.top + r * C.ballSink;
        if (Math.abs(ny - base) <= r + C.rollSnap) {
          const dx = nx - it.x;
          const grown = Math.min(C.ballMaxRadius, Math.sqrt(r * r + C.rollGrowth * Math.abs(dx)));
          it.tiers[0] = grown;
          it.roll += dx / grown;
          it.x = nx;
          it.y = s.top + grown * C.ballSink;
          it.anchor = s.anchor;
          if (Math.abs(dx) > 0.01 && isGround(s.anchor)) this.addTrail(nx, grown, time);
          return;
        }
      }
      it.x = nx; it.y = ny; it.anchor = null;
    },

    /** Отпустили: ком на ком — новый ярус; иначе декорация падает на опору под собой. */
    endDrag(time) {
      const dc = this.decor, g = dc.grab;
      dc.grab = null;
      const it = g && dc.item(g.id);
      if (!it) return;
      it.dragging = false;
      if (it.isBall) {
        const t = this.stackTarget(it);
        if (t) {
          t.tiers.push(Math.min(it.tiers[0], t.tiers[t.tiers.length - 1] * C.tierShrink));
          dc.items = dc.items.filter((x) => x !== it);
          return;
        }
      }
      const span = it.anchor ? this.surfaceSpan(it.anchor) : null;
      if (span) it.offset = it.x - span.a;
      else { it.anchor = null; it.vy = 0; }
    },

    /** Снеговик, на которого встанет ком: ком над его верхним ярусом и не шире его. */
    stackTarget(ball) {
      const r = ball.tiers[0];
      for (const s of this.decor.items) {
        if (s === ball || s.kind !== "snowman" || s.melt != null || s.hidden || s.tiers.length >= C.maxTiers) continue;
        const rTop = s.tiers[s.tiers.length - 1], cy = s.y + s.tierCenters[s.tiers.length - 1];
        if (Math.abs(ball.x - s.x) >= rTop * 0.9 + r * 0.3) continue;
        const topOfTier = cy - rTop;
        if (ball.y >= topOfTier - r - C.stackReach && ball.y <= cy + rTop * 0.5) return s;
      }
      return null;
    },

    /** Двойной клик: снеговик рассыпается, ёлка тает. */
    destroyDecor(id, time) {
      const dc = this.decor, it = dc.item(id);
      if (!it) return;
      this.shed.puff(it.hitRect, it.kind === "snowman");
      if (dc.grab && dc.grab.id === id) dc.grab = null;
      if (it.kind === "snowman") dc.items = dc.items.filter((x) => x !== it);
      else it.melt = time;
    },

    /** «Убрать декорации»: всё тает за decorMeltSeconds, сугробы расчищаются; снегопад и гирлянда остаются. */
    removeAllDecor(time) {
      const dc = this.decor;
      for (const it of dc.items) if (it.melt == null) { it.melt = time; it.dragging = false; }
      dc.grab = null;
      if (dc.trail.length) { dc.trail = []; dc.trailVersion++; }
      if (this.guestsLeave) this.guestsLeave(time);
      if (this.dismissGlow) this.dismissGlow();
      this.clearSnow(time);
    },

    addTrail(x, width, time) {
      const tr = this.decor.trail, last = tr[tr.length - 1];
      if (last && Math.abs(last.x - x) < 1.5) return;
      tr.push({ x, width: width * 0.5, t0: time });
      if (tr.length > C.maxTrailPoints) tr.splice(0, tr.length - C.maxTrailPoints);
      this.decor.trailVersion++;
    },

    // ---------- время ----------
    /** Декорации следуют за опорой, падают, если её не стало, тают; след гаснет. */
    stepDecor(dt, time) {
      const dc = this.decor, H = this.geometry.h;
      const removed = new Set();
      for (const it of dc.items) {
        if (it.melt != null && time - it.melt >= C.decorMeltSeconds) { removed.add(it); continue; }
        if (it.dragging) continue;
        const sink = it.kind === "snowman" ? (it.tiers[0] || 0) * C.ballSink : 1;
        if (it.anchor) {
          const span = this.surfaceSpan(it.anchor);
          if (span) {
            const half = it.hitRect.w / 2, width = span.b - span.a;
            it.offset = M.clamp(it.offset, Math.min(half, width / 2), Math.max(width - half, width / 2));
            it.x = span.a + it.offset;
            const top = this.surfaceTop(it.anchor, it.x);
            if (top != null) { it.y = top + sink; it.hidden = false; } else it.hidden = true;
          } else {
            // Окно закрыли — падает на то, что ниже.
            it.anchor = null; it.hidden = false; it.vy = 0;
          }
        }
        if (!it.anchor && dt > 0) {
          const s = this.surfaceBelow(it.x, it.y - 1);
          it.vy += C.decorGravity * dt;
          it.y += it.vy * dt;
          if (it.y >= s.top + sink || it.y > H + 200) {
            if (it.vy > 120) { const w = it.hitRect.w; this.shed.puff({ x: it.x - w / 2, y: s.top - 4, w, h: 6 }, false); }
            it.y = Math.min(s.top + sink, H);
            it.vy = 0;
            it.anchor = s.anchor;
            const span = this.surfaceSpan(s.anchor);
            it.offset = it.x - (span ? span.a : 0);
          }
        }
      }
      if (removed.size) dc.items = dc.items.filter((x) => !removed.has(x));
      const before = dc.trail.length;
      dc.trail = dc.trail.filter((p) => time - p.t0 <= C.trailSeconds);
      if (dc.trail.length !== before) dc.trailVersion++;
    },

    // ---------- мышь: где что ----------
    /** Рамки, которые ловят мышь (не меньше minHitSize). */
    get decorHitRects() {
      return this.decor.items.filter((it) => !it.hidden && it.melt == null).map((it) => {
        const r = it.hitRect, pad = Math.max(0, (C.minHitSize - Math.min(r.w, r.h)) / 2);
        return { id: it.id, rect: { x: r.x - pad, y: r.y - pad, w: r.w + 2 * pad, h: r.h + 2 * pad } };
      });
    },

    /** Полоса над землёй, где Alt-клик лепит ком: от низа экрана до верха сугроба − 8 (не ниже altStripMin). */
    get altClickStrip() {
      if (this.decor.snowmanCount >= C.maxSnowmen) return null;
      // Отличие Windows: полоса кончается у верха панели задач (baseY), а не у низа экрана — панель под ней не накрыта.
      const W = this.geometry.w, H = this.baseY ?? this.geometry.h;
      let top = this.groundLine;
      for (let x = 0; x <= W; x += 16) top = Math.min(top, this.surfaceTop(GROUND, x));
      const y = Math.min(H - C.altStripMin, top - 8);
      return { x: 0, y, w: W, h: H - y };
    },

    /** Точка в полосе Alt-клика и не на окне или панели задач (их низ остаётся кликабельным и с зажатым Alt). */
    inAltClickStrip(p) {
      const r = this.altClickStrip;
      if (!r || p.y < r.y || p.y > r.y + r.h || p.x < r.x || p.x > r.x + r.w) return false;
      return !(this.altBlockers || []).some((f) => p.x >= f.x && p.x <= f.x + f.w && p.y >= f.y && p.y <= f.y + f.h);
    },

    // ---------- сохранение ----------
    /** Для winter-scene.json: [{kind, tiers, scale, x, onDock, seed}] (onDock на Windows всегда false). */
    get savedDecor() {
      return this.decor.items.filter((it) => it.melt == null).map((it) => ({
        kind: it.kind, tiers: it.tiers.slice(), scale: it.scale, x: it.x, onDock: false, seed: it.seed,
      }));
    },

    /** Восстановить: всё — на землю (окна после перезапуска другие, ТЗ 4.1). */
    restoreDecor(saved) {
      const dc = this.decor;
      if (dc.items.length || !Array.isArray(saved)) return;
      for (const s of saved.slice(0, C.maxSnowmen + C.maxTrees)) {
        if (!s || (s.kind !== "snowman" && s.kind !== "tree")) continue;
        const tiers = (Array.isArray(s.tiers) ? s.tiers : []).slice(0, C.maxTiers).map((r) => M.clamp(Number(r) || 1, 1, C.ballMaxRadius));
        if (s.kind === "snowman" && !tiers.length) continue;
        const x = M.clamp(Number(s.x) || 0, 0, this.geometry.w);
        const sink = s.kind === "snowman" ? tiers[0] * C.ballSink : 1;
        const seed = Math.max(1, Math.floor(Number(s.seed) || 1));
        dc.items.push(new WinterDecor({ id: dc.nextID++, kind: s.kind, tiers: s.kind === "snowman" ? tiers : [],
          scale: M.clamp(Number(s.scale) || 1, 0.5, 2), x, y: this.surfaceTop(GROUND, x) + sink, anchor: GROUND, offset: x, seed }));
      }
    },
  };

  const install = (Scene) => {
    for (const k of Object.keys(decorMethods)) Object.defineProperty(Scene.prototype, k, Object.getOwnPropertyDescriptor(decorMethods, k));
  };

  return { WinterDecor, DecorField, installDecor: install, DECOR_GROUND: GROUND, sameAnchor, SNOWMAN_HATS: HATS, SNOWMAN_SCARVES: SCARVES };
});
