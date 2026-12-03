"use strict";
// Гости (этап 4) — как `Guests.swift` на Mac (docs/winter-behavior.md, «Гости»): пингвинёнок, пара снегирей, заяц, лиса.
// Звери ходят по земле, снегири перелетают между насестами (кромки окон, земля); курсор обходят, на клик отзываются,
// через 1–3 минуты уходят. Логика без DOM (тесты в Node); вид — render/guests.js. Гостей не сохраняем.
// Отличия Windows: Дока нет (земля — сугроб панели задач или её верх); кнопки заголовка у окна справа — птица не садится
// на правые WIN_TITLE_BUTTONS DIP кромки переднего окна; рамка гостя для мыши не заходит на панель задач.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function (require) {
  const { WinterRandom, WinterMath: M } = require("./random");
  const { WinterConstants: C } = require("./constants");

  const GROUND = "ground";
  /** «свернуть», «развернуть», «закрыть» — 3 × 46 DIP у Windows 10/11, с запасом. */
  const WIN_TITLE_BUTTONS = 140;
  const GUEST_KINDS = ["penguin", "bullfinches", "hare", "fox"];
  const GUEST_TITLES = { penguin: "Пингвинёнок", bullfinches: "Снегири", hare: "Заяц", fox: "Лиса" };

  const SPECIES = {
    penguin: { scale: 0.8, speed: 12, box: { x: -15, y: -43, w: 30, h: 45 } },
    bullfinchMale: { scale: 1, speed: 0, box: { x: -15, y: -22, w: 26, h: 23 }, flies: true },
    bullfinchFemale: { scale: 0.96, speed: 0, box: { x: -15, y: -22, w: 26, h: 23 }, flies: true },
    hare: { scale: 0.95, speed: 46, box: { x: -17, y: -34, w: 32, h: 35 } },
    fox: { scale: 1, speed: 38, box: { x: -33, y: -27, w: 58, h: 28 } },
  };

  const newPose = () => ({ mode: "stand", x: 0, y: 0, dir: 1, ph: 0, tilt: 0, gaze: 0, flap: 0, peck: 0, head: 1, fluff: 0, squash: 0,
    wing: 0, folded: true, lift: 0, twitch: 0 });

  class WinterGuest {
    constructor(id, species, segment, leaveAt) {
      this.id = id; this.species = species; this.pose = newPose(); this.anchor = null; this.offset = 0;
      this.segment = segment; this.leaveAt = leaveAt; this.leaving = false; this.gone = false; this.hidden = false;
    }
    get flies() { return !!SPECIES[this.species].flies; }
    get unit() { return SPECIES[this.species].scale * C.decorScale; }
    /** Рамка для мыши (экранные координаты). */
    get hitRect() {
      const b = SPECIES[this.species].box, k = this.unit, p = this.pose;
      const x = p.dir >= 0 ? b.x : -(b.x + b.w);
      return { x: p.x + x * k, y: p.y + (b.y - p.lift) * k, w: b.w * k, h: b.h * k };
    }
  }

  class GuestField {
    constructor(seed) { this.items = []; this.nextID = 1; this.rng = new WinterRandom(seed * 613 + 29); }
    get count() { return this.items.filter((g) => !g.leaving).length; }
    guest(id) { return this.items.find((g) => g.id === id) || null; }
  }

  const sameAnchor = (a, b) => a === b || (!!a && !!b && typeof a === "object" && typeof b === "object" && a.window === b.window);

  const guestMethods = {
    // ---------- приход ----------
    /** Позвать гостя. Снегири — парой. Возвращает, сколько пришло (0 — места нет). */
    spawnGuest(kind, time) {
      const gf = this.guests, room = C.maxGuests - gf.count, W = this.geometry.w;
      if (kind === "bullfinches") {
        if (room < 2) return 0;
        const fromRight = gf.rng.next() < 0.5;
        this.addBird("bullfinchMale", time, fromRight, 0);
        this.addBird("bullfinchFemale", time, fromRight, 0.8);
        return 2;
      }
      if (!SPECIES[kind] || room < 1) return 0;
      const fromRight = gf.rng.next() < 0.5;
      const x0 = fromRight ? W + 40 : -40;
      const target = fromRight ? W - 120 - gf.rng.next() * W * 0.3 : 120 + gf.rng.next() * W * 0.3;
      const g = new WinterGuest(gf.nextID++, kind, { type: "walk", to: target }, time + this.lifeSpan());
      g.anchor = GROUND;
      g.pose.x = x0;
      g.pose.dir = fromRight ? -1 : 1;
      g.pose.mode = kind === "hare" ? "hop" : "walk";
      g.pose.y = this.guestGroundY(x0, g);
      gf.items.push(g);
      return 1;
    },

    lifeSpan() { return C.guestStayMin + this.guests.rng.next() * (C.guestStayMax - C.guestStayMin); },

    addBird(species, time, fromRight, delay) {
      const gf = this.guests, W = this.geometry.w;
      const fx = fromRight ? W + 30 : -30, fy = 60 + gf.rng.next() * 120;
      const g = new WinterGuest(gf.nextID++, species, { type: "stand", start: time, until: time + delay, flap: false }, time + this.lifeSpan());
      g.pose.x = fx; g.pose.y = fy; g.pose.dir = fromRight ? -1 : 1; g.pose.mode = "fly";
      g.hidden = true;
      gf.items.push(g);
    },

    /** Уйти всем («Убрать декорации», гостей выключили). */
    guestsLeave(time) { for (const g of this.guests.items) if (!g.leaving) this.startLeaving(g, time); },

    /** Клик: птица перелетает, пингвин хлопает крылышками, заяц отпрыгивает, лиса ныряет в снег. */
    pokeGuest(id, time) {
      const g = this.guests.guest(id);
      if (!g || g.leaving) return;
      const W = this.geometry.w;
      switch (g.species) {
        case "bullfinchMale": case "bullfinchFemale": this.flyToNewPerch(g, time, g.pose.x); break;
        case "penguin": g.segment = { type: "stand", start: time, until: time + 2.2, flap: true }; g.pose.mode = "stand"; break;
        case "hare": {
          const away = g.pose.x < W / 2 ? g.pose.x + 160 : g.pose.x - 160;
          g.segment = { type: "walk", to: M.clamp(away, 40, W - 40) }; g.pose.mode = "hop"; break;
        }
        case "fox": this.startPounce(g, time); break;
      }
    },

    // ---------- шаг ----------
    /** cursor — курсор этого монитора (y вниз) или null. */
    stepGuests(dt, time, cursor) {
      const gf = this.guests;
      if (!gf.items.length) return;
      for (const g of gf.items) { if (g.flies) this.stepBird(g, dt, time, cursor); else this.stepWalker(g, dt, time, cursor); }
      gf.items = gf.items.filter((g) => !g.gone);
    },

    guestGroundY(x, g) { return this.surfaceTop(GROUND, x) + 1.2 * g.unit; },

    startLeaving(g, time) {
      g.leaving = true;
      const W = this.geometry.w;
      if (g.flies) {
        g.segment = { type: "fly", start: time, from: { x: g.pose.x, y: g.pose.y }, perch: null, offset: 0, exit: { x: g.pose.x < W / 2 ? -40 : W + 40, y: -40 } };
        g.anchor = null; g.hidden = false;
      } else {
        g.segment = { type: "walk", to: g.pose.x < W / 2 ? -60 : W + 60 };
        g.pose.mode = g.species === "hare" ? "hop" : "walk";
      }
    },

    // ---------- звери на земле ----------
    stepWalker(g, dt, time, cursor) {
      const W = this.geometry.w, k = g.unit, rng = this.guests.rng, p = g.pose, sg = g.segment;
      switch (sg.type) {
        case "walk": {
          const speed = SPECIES[g.species].speed * (g.leaving ? 1.6 : 1);
          const d = sg.to - p.x;
          p.dir = d >= 0 ? 1 : -1;
          // Курсор впереди у земли — остановиться, посмотреть на него, потом уйти в другую сторону.
          if (!g.leaving && cursor && (cursor.x - p.x) * p.dir > 0 && Math.abs(cursor.x - p.x) < C.guestCursorGap + 20 * k
            && cursor.y > p.y - 140 && cursor.y < p.y + 30) {
            g.segment = { type: "stand", start: time, until: time + 1.4 + rng.next(), flap: false };
            p.mode = "stand"; p.gaze = p.dir; p.lift = 0;
            break;
          }
          const stepX = Math.min(Math.abs(d), speed * dt) * p.dir;
          p.x += stepX;
          p.ph += Math.abs(stepX) / (3.2 * k) * Math.PI;
          p.y = this.guestGroundY(p.x, g);
          if (g.species === "hare") {
            p.mode = "hop";
            const hop = ((p.ph / Math.PI) % 4) / 4;
            p.lift = Math.sin(hop * Math.PI) * 8;
          } else if (g.species === "penguin") {
            p.mode = "walk"; p.tilt = Math.sin(p.ph) * 0.05; p.gaze = p.dir * 0.7;
          } else p.mode = "walk";
          if (Math.abs(d) < 0.5) {
            if (g.leaving || p.x < -50 || p.x > W + 50) { g.gone = true; break; }
            p.lift = 0;
            if (g.species === "fox" && rng.next() < 0.45) { this.startPounce(g, time); break; }
            g.segment = { type: "stand", start: time, until: time + 2.6 + rng.next() * 2.6, flap: g.species === "penguin" && rng.next() < 0.5 };
            p.mode = "stand";
          }
          break;
        }
        case "stand": {
          p.mode = "stand"; p.lift = 0;
          p.y = this.guestGroundY(p.x, g);
          const u = time - sg.start;
          p.tilt = u < 1.2 ? M.ease(u / 1.2) * 0.2 : u < 2.2 ? 0.2 - M.ease(u - 1.2) * 0.38 : -0.18 + M.ease(M.clamp(u - 2.2, 0, 1)) * 0.18;
          p.gaze = u < 1.4 ? p.dir : u < 2.4 ? -p.dir : 0;
          p.flap = sg.flap && u > 0.6 && u < 1.8 ? Math.abs(Math.sin((u - 0.6) * 2 * Math.PI * 2.5)) : 0;
          p.twitch = Math.max(0, Math.sin(u * 5.3)) * ((u % 2.7) < 0.5 ? 1 : 0);
          if (time >= sg.until) {
            if (time >= g.leaveAt) { this.startLeaving(g, time); break; }
            let target = M.clamp(p.x + (rng.next() < 0.5 ? -1 : 1) * (80 + rng.next() * 260), 50, W - 50);
            if (cursor && Math.abs(target - cursor.x) < C.guestCursorGap * 1.5) {
              target = M.clamp(cursor.x + (target < cursor.x ? -1 : 1) * C.guestCursorGap * 3, 50, W - 50);
            }
            g.segment = { type: "walk", to: target };
          }
          break;
        }
        case "pounce": {
          // Лиса мышкует: прыжок дугой и нырок в снег.
          const v = M.clamp((time - sg.start) / 0.75, 0, 1);
          p.mode = "pounce";
          p.x = M.lerp(sg.from, sg.to, v);
          p.y = this.guestGroundY(p.x, g);
          p.lift = Math.sin(v * Math.PI) * 22;
          p.tilt = (v - 0.5) * 1.2;
          if (v >= 1) {
            this.shed.puff({ x: p.x - 10 * k, y: p.y - 6 * k, w: 20 * k, h: 6 * k }, false);
            p.lift = 0; p.tilt = 0;
            g.segment = { type: "stand", start: time, until: time + 2 + rng.next() * 2, flap: false };
          }
          break;
        }
        default: g.segment = { type: "walk", to: p.x };
      }
    },

    startPounce(g, time) {
      const W = this.geometry.w;
      const to = M.clamp(g.pose.x + g.pose.dir * (40 + this.guests.rng.next() * 30), 40, W - 40);
      g.pose.dir = to >= g.pose.x ? 1 : -1;
      g.segment = { type: "pounce", start: time, from: g.pose.x, to };
    },

    // ---------- птицы ----------
    /** Насесты: видимые кромки окон (у переднего окна — не над кнопками заголовка), земля. */
    perchCandidates() {
      const out = [];
      for (const id of [...this.windowDrifts.keys()].sort((a, b) => a - b)) {
        const d = this.windowDrifts.get(id);
        for (const s of d.visible) {
          if (s.b - s.a < 40) continue;
          let a = s.a + 12, b = s.b - 12;
          if (id === this.frontWindowID) b = Math.min(b, d.right - Math.max(C.titleButtonsZone, WIN_TITLE_BUTTONS));
          if (b - a < 16) continue;
          for (let k = 0; k < 3; k++) out.push({ anchor: { window: id }, x: a + (b - a) * (0.2 + 0.3 * k) });
        }
      }
      const W = this.geometry.w;
      for (const u of [0.1, 0.3, 0.7, 0.9]) out.push({ anchor: GROUND, x: W * u });
      return out;
    },

    flyToNewPerch(g, time, avoid) {
      const others = this.guests.items;
      const cands = this.perchCandidates().filter((c) => (avoid == null || Math.abs(c.x - avoid) > 60)
        && !others.some((o) => o.id !== g.id && sameAnchor(o.anchor, c.anchor) && Math.abs(o.pose.x - c.x) < 30));
      if (!cands.length) { this.startLeaving(g, time); return; }
      const c = cands[Math.floor(this.guests.rng.next() * cands.length) % cands.length];
      const span = this.surfaceSpan(c.anchor);
      g.segment = { type: "fly", start: time, from: { x: g.pose.x, y: g.pose.y }, perch: c.anchor, offset: c.x - (span ? span.a : 0), exit: { x: 0, y: 0 } };
      g.anchor = null; g.hidden = false; g.pose.mode = "fly";
    },

    stepBird(g, dt, time, cursor) {
      const p = g.pose, sg = g.segment;
      switch (sg.type) {
        case "stand": if (time >= sg.until) this.flyToNewPerch(g, time, null); break; // вторая птица пары ещё не прилетела
        case "fly": {
          let target;
          if (sg.perch) {
            const span = this.surfaceSpan(sg.perch), top = span ? this.surfaceTop(sg.perch, span.a + sg.offset) : null;
            if (!span || top == null) { this.flyToNewPerch(g, time, null); return; }
            target = { x: span.a + sg.offset, y: top + 0.4 };
          } else target = sg.exit;
          const dist = Math.hypot(target.x - sg.from.x, target.y - sg.from.y);
          const dur = Math.max(1.1, Math.min(2.6, dist / 380));
          const v = M.clamp((time - sg.start) / dur, 0, 1), e = M.ease(v);
          const beat = (v * 4 * dur / 1.3) % 1, flapping = beat < 0.55;
          p.mode = "fly";
          p.folded = !flapping;
          p.wing = flapping ? Math.sin(beat / 0.55 * 2 * Math.PI * 2) : 0;
          p.dir = target.x >= sg.from.x ? 1 : -1;
          p.x = M.lerp(sg.from.x, target.x, e);
          const arc = Math.min(60, 26 + dist * 0.05);
          p.y = M.lerp(sg.from.y, target.y, e) - Math.sin(Math.PI * v) * arc - (flapping ? Math.sin(beat / 0.55 * Math.PI) * 1.5 : -(beat - 0.55) * 4);
          if (v >= 1) {
            if (!sg.perch) { g.gone = true; return; }
            p.x = target.x; p.y = target.y;
            g.anchor = sg.perch; g.offset = sg.offset;
            g.segment = { type: "perch", start: time };
            p.mode = "perch"; p.wing = 0; p.folded = true;
          }
          break;
        }
        case "perch": {
          const span = g.anchor ? this.surfaceSpan(g.anchor) : null, top = span ? this.surfaceTop(g.anchor, span.a + g.offset) : null;
          if (!span || top == null) { this.flyToNewPerch(g, time, null); return; }
          p.x = span.a + g.offset; p.y = top + 0.4;
          if (cursor && Math.hypot(cursor.x - p.x, cursor.y - p.y) < C.guestCursorGap) { this.flyToNewPerch(g, time, p.x); return; }
          const u = time - sg.start;
          p.mode = "perch";
          p.squash = u < 0.45 ? Math.sin(u / 0.45 * Math.PI) * (1 - u / 0.45) : 0;
          if (u > 1.3 && u < 2.1) {
            const kk = u < 1.5 ? (u - 1.3) / 0.2 : u < 1.9 ? 1 : 1 - (u - 1.9) / 0.2;
            p.head = Math.cos(M.ease(M.clamp(kk, 0, 1)) * Math.PI);
          } else p.head = 1;
          p.peck = 0;
          for (const q of [2.7, 3.15, 3.6]) if (u > q && u < q + 0.3) p.peck = Math.sin((u - q) / 0.3 * Math.PI);
          p.fluff = u > 4.3 && u < 5.3 ? Math.sin((u - 4.3) * Math.PI) : 0;
          p.tilt = u > 5.3 && u < 6.1 ? Math.sin((u - 5.3) / 0.8 * Math.PI) * 0.35 : 0;
          if (u >= C.perchSeconds) { if (time >= g.leaveAt) this.startLeaving(g, time); else this.flyToNewPerch(g, time, p.x); }
          break;
        }
        default: this.flyToNewPerch(g, time, null);
      }
    },

    /** Рамки гостей для мыши: видимые и не уходящие; на панель задач не заходят (её значки остаются кликабельными). */
    get guestHitRects() {
      const floorY = this.groundLine;
      return this.guests.items.filter((g) => !g.hidden && !g.leaving).map((g) => {
        const r = g.hitRect, pad = Math.max(0, (C.minHitSize - Math.min(r.w, r.h)) / 2);
        const y = r.y - pad, bottom = Math.min(r.y + r.h + pad, floorY);
        return { id: g.id, rect: { x: r.x - pad, y, w: r.w + 2 * pad, h: Math.max(0, bottom - y) } };
      }).filter((h) => h.rect.h > 4);
    },
  };

  const installGuests = (Scene) => {
    for (const k of Object.keys(guestMethods)) Object.defineProperty(Scene.prototype, k, Object.getOwnPropertyDescriptor(guestMethods, k));
  };

  return { WinterGuest, GuestField, installGuests, GUEST_KINDS, GUEST_TITLES, GUEST_SPECIES: SPECIES, WIN_TITLE_BUTTONS };
});
