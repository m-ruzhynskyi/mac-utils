"use strict";
// Сияющие звери (этап 5) — как `Glow.swift` на Mac (перенос `deerAt` / `foxAt` / `owlAt`, искр и следов из макета v6):
// олень и лиса из света проходят по земле, сова прилетает на кромку окна. Здесь только поведение (тесты в Node);
// рисует render/glow.js. Не больше одного зверя на монитор. Отличие Windows: вместо Дока — значки панели задач
// (звери на земле идут в стороне от них), «земля» — сугроб панели задач или её верх.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function (require) {
  const { WinterRandom, WinterMath: M } = require("./random");
  const { WinterConstants: C } = require("./constants");

  const GLOW_KINDS = ["deer", "fox", "owl"];
  const GLOW_TITLES = { deer: "Олень", fox: "Лиса", owl: "Сова" };
  const KIND = {
    deer: { scale: 1.15, duration: 16.6 },
    fox: { scale: 1.5, duration: 12.6 }, // как в макете v6 (Mac 3cab4fd)
    owl: { scale: 1.45, duration: 13 },
  };
  // Искры и следы — общие константы спецификации.
  const GLOW = { maxSparks: C.glowMaxSparks, burst: C.glowBurst, printSeconds: C.glowPrintSeconds, maxPrints: C.glowMaxPrints };

  /** Шаг ноги (перенос `gaitFoot`): смещение стопы, подъём, стоит ли на снегу, фаза. */
  function glowGaitFoot(g, ph, duty, A, lift) {
    const v = (((g + ph) % 1) + 1) % 1;
    if (v < duty) return { dx: A - 2 * A * (v / duty), dy: 0, down: true, v };
    const w = (v - duty) / (1 - duty);
    return { dx: -A + 2 * A * M.ease(w), dy: -lift * Math.sin(Math.PI * w), down: false, v };
  }

  const newPose = (u = 0) => ({ mode: "stand", x: 0, y: 0, a: 0, g: 0, neck: 0, ear: 0, look: 0, flap: 0, land: 0, turn: 0, blink: false, dir: 1, u });

  class GlowBeast {
    constructor(kind, start) {
      this.kind = kind; this.start = start;
      this.x0 = 0; this.x1 = 0; this.x2 = 0;
      this.from = { x: 0, y: 0 }; this.via = { x: 0, y: 0 }; this.to = { x: 0, y: 0 };
      this.perch = "ground"; this.perchOffset = 0; this.perchPoint = { x: 0, y: 0 };
      this.pose = newPose(); this.groundY = 0; this.started = false;
    }
    get s() { return KIND[this.kind].scale * C.decorScale; }
    get duration() { return KIND[this.kind].duration; }

    /** Середина тела: оттуда вспышка искр и отсвет. */
    get center() {
      const p = this.pose, s = this.s;
      if (this.kind === "owl") return { x: p.x, y: p.y - (p.mode === "perch" ? 14 * s : 4) };
      return { x: p.x, y: this.groundY - (this.kind === "deer" ? 24 : 15) * s };
    }

    poseAt(u, quiet = false) {
      if (this.kind === "owl") return this.owlAt(u, quiet);
      const p = this.kind === "deer" ? this.deerAt(u, quiet) : this.foxAt(u, quiet);
      p.dir = this.x1 >= this.x0 ? 1 : -1;
      return p;
    }

    deerAt(u, quiet) {
      const p = newPose(u), { x0, x1, x2 } = this, e = M.ease;
      if (quiet) { p.mode = "stand"; p.x = x1; p.a = 1; p.u = 8; return p; }
      const S = 17 * this.s, gait = (x) => Math.abs(x - x0) / S;
      if (u < 1.3) { p.x = x0; p.a = e(u / 1.3); p.neck = -0.1; return p; }
      if (u < 6.3) { p.mode = "walk"; p.x = M.lerp(x0, x1, (u - 1.3) / 5); p.a = 1; p.g = gait(p.x); return p; }
      if (u < 12.6) {
        const k = u - 6.3;
        p.neck = k < 0.6 ? -0.2 * e(k / 0.6) : k < 2.4 ? -0.2 : k < 3.4 ? M.lerp(-0.2, 1.5, e((k - 2.4) / 1))
          : k < 4.8 ? 1.5 + Math.sin((k - 3.4) * 9) * 0.04 : k < 5.8 ? M.lerp(1.5, 0, e((k - 4.8) / 1)) : 0;
        p.ear = k > 0.5 && k < 1.5 ? Math.sin((k - 0.5) * 2 * Math.PI * 2) : 0;
        p.x = x1; p.a = 1;
        return p;
      }
      if (u < 16.6) {
        const v = (u - 12.6) / 4;
        p.mode = "walk"; p.x = M.lerp(x1, x2, v); p.a = v > 0.7 ? 1 - (v - 0.7) / 0.3 : 1; p.g = gait(p.x) + 0.31;
        return p;
      }
      p.mode = "gone";
      return p;
    }

    foxAt(u, quiet) {
      const p = newPose(u), { x0, x1, x2 } = this, e = M.ease;
      if (quiet) { p.x = x1; p.a = 1; p.u = 6; return p; }
      const S = 14 * this.s, gait = (x) => Math.abs(x - x0) / S;
      if (u < 0.8) { p.x = x0; p.a = u / 0.8; return p; }
      if (u < 5) { p.mode = "trot"; p.x = M.lerp(x0, x1, (u - 0.8) / 4.2); p.a = 1; p.g = gait(p.x); return p; }
      if (u < 8.6) {
        const k = u - 5;
        p.x = x1; p.a = 1;
        p.look = k < 0.6 ? e(k / 0.6) : k < 2.4 ? 1 : k < 3 ? 1 - e((k - 2.4) / 0.6) : 0;
        return p;
      }
      if (u < 12.6) {
        const v = (u - 8.6) / 4;
        p.mode = "trot"; p.x = M.lerp(x1, x2, v); p.a = v > 0.8 ? 1 - (v - 0.8) / 0.2 : 1; p.g = gait(p.x) + 0.37;
        return p;
      }
      p.mode = "gone";
      return p;
    }

    owlAt(u0, quiet) {
      const u = quiet ? 7 : u0, p = newPose(u), e = M.ease;
      const P0 = this.from, P1 = this.perchPoint, P2 = this.to, via = this.via;
      const dirIn = P1.x >= P0.x ? 1 : -1, dirOut = P2.x >= P1.x ? 1 : -1;
      if (u < 0.8) { p.mode = "fly"; p.x = P0.x; p.y = P0.y; p.a = u / 0.8; p.flap = Math.sin(u * 9); p.dir = dirIn; return p; }
      if (u < 5) {
        const v = (u - 0.8) / 4.2, q = e(v);
        const bx = (1 - q) * (1 - q) * P0.x + 2 * (1 - q) * q * via.x + q * q * P1.x;
        const by = (1 - q) * (1 - q) * P0.y + 2 * (1 - q) * q * via.y + q * q * P1.y;
        const k = (v * 2.6) % 1;
        p.mode = "fly"; p.x = bx; p.y = by + Math.sin(v * 2 * Math.PI * 2) * 3; p.a = 1;
        p.flap = k < 0.55 ? Math.cos(k / 0.55 * 2 * Math.PI * 2) : 0.55 + 0.1 * Math.sin(u * 3);
        p.dir = dirIn;
        return p;
      }
      if (u < 10.4) {
        const k = u - 5;
        p.mode = "perch"; p.x = P1.x; p.y = P1.y; p.a = 1; p.dir = dirIn;
        p.land = k < 0.5 ? 1 - k / 0.5 : 0;
        p.turn = k < 1.2 ? 0 : k < 2 ? -Math.sin((k - 1.2) / 0.8 * Math.PI / 2) : k < 3.2 ? -1 : k < 4 ? -1 + 2 * e((k - 3.2) / 0.8)
          : k < 4.8 ? 1 : 1 - e(M.clamp((k - 4.8) / 0.6, 0, 1));
        p.blink = (k * 1.3) % 2.6 < 0.13;
        return p;
      }
      if (u < 13) {
        const v = (u - 10.4) / 2.6, q = v * v;
        p.mode = "fly"; p.x = M.lerp(P1.x, P2.x, q); p.y = M.lerp(P1.y, P2.y, q) - Math.sin(v * Math.PI) * 14;
        p.a = v > 0.72 ? 1 - (v - 0.72) / 0.28 : 1; p.flap = Math.cos(u * 8.5); p.dir = dirOut;
        return p;
      }
      p.mode = "gone";
      return p;
    }

    /** Ближние стопы, что сейчас встают на снег (для следов-искр), x экрана. */
    get feetDown() {
      const st = this.pose, s = this.s, out = [];
      const legs = this.kind === "deer" && st.mode === "walk" ? [[-14, 0, false, 0.62, 8.4, 0.08], [13.4, 0.25, true, 0.62, 8.4, 0.08]]
        : this.kind === "fox" && st.mode === "trot" ? [[-11.4, 0.5, false, 0.5, 6.6, 0.1], [12.6, 0, true, 0.5, 6.6, 0.1]] : [];
      for (const [h, ph, front, duty, amp, vmax] of legs) {
        const lift = this.kind === "deer" ? (front ? 3.6 : 3) : (front ? 3 : 2.6);
        const f = glowGaitFoot(st.g, ph, duty, amp, lift);
        if (!f.down || f.v >= vmax) continue;
        const off = this.kind === "deer" ? (front ? 0.4 : -0.8) : (front ? 0.6 : -0.4);
        out.push(st.x + (h + off + f.dx) * s * st.dir);
      }
      return out;
    }

    get moving() { const m = this.pose.mode; return m === "walk" || m === "trot" || m === "fly"; }

    /** Искр в секунду с края (на ходу — вдвое). */
    get emitRate() {
      const base = { deer: [9, 20.5], fox: [10, 36], owl: [8.5, 15] }[this.kind][this.moving ? 1 : 0];
      return base * (this.moving ? 2 : 1);
    }

    /** Полуоси эллипса вокруг середины, где срываются искры. */
    get bodyRadii() {
      const s = this.s;
      if (this.kind === "deer") return { w: 22 * s, h: 16 * s };
      if (this.kind === "fox") return { w: 22 * s, h: 9 * s };
      return this.pose.mode === "fly" ? { w: 26 * s, h: 12 * s } : { w: 10 * s, h: 14 * s };
    }
  }

  class GlowField {
    constructor(seed) { this.beast = null; this.sparks = []; this.prints = []; this.rng = new WinterRandom(seed * 821 + 13); }
    get isEmpty() { return !this.beast && !this.sparks.length && !this.prints.length; }
  }

  const glowMethods = {
    /** Позвать зверя на этот монитор; занято — false. */
    summonGlow(kind, time) {
      const gl = this.glow;
      if (gl.beast || !KIND[kind]) return false;
      const b = new GlowBeast(kind, time), W = this.geometry.w, s = b.s;
      if (kind === "deer" || kind === "fox") {
        // По земле, в стороне от значков панели задач — там, где свободнее.
        let regions = [{ a: 40, b: W - 40 }];
        const dip = this.floor && this.floor.kind === "bar" ? this.floor.dip : null;
        if (dip) regions = [{ a: 40, b: dip.a - 30 }, { a: dip.b + 30, b: W - 40 }];
        // Тело выступает от опорной точки (у лисы хвост 44 ед. назад, у оленя 26 в обе стороны): полоса сужается на вылет,
        // чтобы ни хвост, ни морда не заходили на значки панели задач.
        const pad = (kind === "deer" ? 26 : 44) * s;
        const widest = regions.reduce((best, x) => (x.b - x.a > best.b - best.a ? x : best));
        const r = widest.b - widest.a > 2 * pad + 20 ? { a: widest.a + pad, b: widest.b - pad } : widest;
        const width = r.b - r.a;
        const [first, second] = kind === "deer" ? [126, 104] : [110, 185];
        const need = (first + second) * s, k = Math.min(1, Math.max(0.3, width / need));
        const leftToRight = width >= need ? gl.rng.next() < 0.5 : r.a > W / 2;
        const dir = leftToRight ? 1 : -1, x0 = leftToRight ? r.a + 10 : r.b - 10;
        b.x0 = x0; b.x1 = x0 + dir * first * s * k; b.x2 = b.x1 + dir * second * s * k;
        b.pose.x = x0;
        b.groundY = this.surfaceTop("ground", x0) + 0.6;
      } else {
        // Сова садится на кромку окна (не над кнопками заголовка) или на сугроб; прилетает из-за ближнего края.
        const all = this.perchCandidates();
        const wins = all.filter((c) => c.anchor !== "ground");
        const pool = wins.length ? wins : all;
        if (!pool.length) return false;
        const c = pool[Math.min(pool.length - 1, Math.floor(gl.rng.next() * pool.length))];
        const top = this.surfaceTop(c.anchor, c.x) ?? this.geometry.h;
        const span = this.surfaceSpan(c.anchor);
        b.perch = c.anchor; b.perchOffset = c.x - (span ? span.a : 0); b.perchPoint = { x: c.x, y: top + 0.5 };
        const fromLeft = c.x < W / 2, edgeIn = fromLeft ? -20 : W + 20, edgeOut = fromLeft ? W + 40 : -40;
        const hy = Math.max(30, top - 140);
        b.from = { x: edgeIn, y: hy }; b.via = { x: (edgeIn + c.x) / 2, y: Math.max(24, hy - 20) }; b.to = { x: edgeOut, y: Math.max(24, top - 220) };
        b.pose.x = edgeIn; b.pose.y = hy;
      }
      b.pose = b.poseAt(0);
      gl.beast = b;
      return true;
    },

    /** Зверь тает сразу (выключили, «Убрать декорации»): вспышка искр на месте. */
    dismissGlow() {
      const b = this.glow.beast;
      if (!b) return;
      if (b.pose.mode !== "gone") this.glowBurst(b.center, 30, 20);
      this.glow.beast = null;
    },

    glowBurst(p, n, spread) {
      const gl = this.glow, r = gl.rng;
      for (let i = 0; i < n; i++) {
        const a = r.next() * 2 * Math.PI, v = 8 + r.next() * 26;
        gl.sparks.push({ x: p.x + (r.next() - 0.5) * spread, y: p.y + (r.next() - 0.5) * spread, vx: Math.cos(a) * v, vy: Math.sin(a) * v - 8,
          life: 0.9 + r.next() * 1.2, l0: 2, r: 0.6 + r.next() * 1.3 });
      }
    },

    stepGlow(dt, time, calm) {
      const gl = this.glow, r = gl.rng, b = gl.beast;
      if (b) {
        const u = time - b.start;
        b.pose = b.poseAt(u);
        if (b.pose.mode === "gone") gl.beast = null;
        else {
          if (b.kind === "owl") {
            // Окно сдвинулось — насест едет с кромкой.
            const span = this.surfaceSpan(b.perch), top = span ? this.surfaceTop(b.perch, span.a + b.perchOffset) : null;
            if (span && top != null) { b.perchPoint = { x: span.a + b.perchOffset, y: top + 0.5 }; b.pose = b.poseAt(u); }
          } else b.groundY = this.surfaceTop("ground", b.pose.x) + 0.6;
          const c = b.center;
          if (!b.started) { b.started = true; if (!calm) this.glowBurst(c, GLOW.burst, b.kind === "deer" ? 26 : 16); }
          if (!calm) {
            // С края срываются искры; на ходу их сносит назад.
            const dir = b.moving ? b.pose.dir : 0, want = b.emitRate * dt * b.pose.a;
            let n = Math.floor(want);
            if (r.next() < want - n) n++;
            const R = b.bodyRadii;
            for (let i = 0; i < n; i++) {
              const ang = r.next() * 2 * Math.PI, rr = 0.75 + 0.25 * r.next();
              gl.sparks.push({ x: c.x + Math.cos(ang) * R.w * rr, y: c.y + Math.sin(ang) * R.h * rr, vx: (r.next() - 0.5) * 5 - dir * (3 + r.next() * 5),
                vy: -2 - r.next() * 5, life: 1 + r.next() * 1.6, l0: 2.6, r: 0.45 + r.next() * 0.75 });
            }
            // Тает — рассыпается искрами.
            if (b.pose.a < 1 && u > 1) this.glowBurst(c, Math.ceil(120 * dt), b.kind === "deer" ? 30 : 18);
            for (const fx of b.feetDown) {
              const last = gl.prints[gl.prints.length - 1];
              if (last && Math.abs(last.x - fx) <= 3) continue;
              gl.prints.push({ x: fx, y: this.surfaceTop("ground", fx) + 0.4, t0: time });
            }
          }
        }
      }
      if (gl.sparks.length) {
        const k = 1 - dt * 1.2;
        gl.sparks = gl.sparks.filter((p) => {
          p.vx *= k; p.vy = p.vy * k - 4 * dt; p.x += p.vx * dt; p.y += p.vy * dt; p.life -= dt;
          return p.life > 0;
        });
        if (gl.sparks.length > GLOW.maxSparks) gl.sparks.splice(0, gl.sparks.length - GLOW.maxSparks);
      }
      if (gl.prints.length) {
        gl.prints = gl.prints.filter((p) => time - p.t0 <= GLOW.printSeconds);
        if (gl.prints.length > GLOW.maxPrints) gl.prints.splice(0, gl.prints.length - GLOW.maxPrints);
      }
    },
  };

  const installGlow = (Scene) => {
    for (const k of Object.keys(glowMethods)) Object.defineProperty(Scene.prototype, k, Object.getOwnPropertyDescriptor(glowMethods, k));
  };

  return { GlowBeast, GlowField, installGlow, glowGaitFoot, GLOW_KINDS, GLOW_TITLES, GLOW_LIMITS: GLOW };
});
