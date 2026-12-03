"use strict";
// Снег в воздухе (3 слоя, ветер) и осыпание с сугробов — как `SnowField`/`ShedField` на Mac.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function (require) {
  const { WinterRandom, WinterMath: M } = require("./random");
  const { WinterConstants: C } = require("./constants");
  const { flakeShare } = require("./settings");
  const lvl = (arr, v) => arr[Math.min(4, Math.max(0, v - 1))];

  /** Ветер в момент времени: скорость по x (DIP/с) и сила порыва 0…1. */
  function windAt(t, settings, calm) {
    if (calm) return { speed: C.calmWind * (settings.wind === "left" ? -1 : 1), gust: 0 };
    const k = lvl(C.windStrength, settings.windStrength);
    const ga = 0.5 + 0.5 * Math.sin(t * 0.42), gb = 0.5 + 0.5 * Math.sin(t * 0.19 + 1.3);
    const g = Math.pow(ga, 3) * (0.4 + 0.6 * gb);
    if (settings.wind === "gusts") return { speed: (C.windBase + g * C.windGust) * k, gust: g * Math.min(1.8, k) };
    const sign = settings.wind === "left" ? -1 : 1;
    return { speed: sign * (C.windBase * 2.5 + g * C.windGust * 0.5) * k, gust: g * 0.5 * Math.min(1.8, k) };
  }

  class SnowField {
    constructor(width, height, seed) {
      this.width = width; this.height = height;
      this.rng = new WinterRandom(seed * 101);
      this.created = 0;
      this.flakes = [];
    }

    static target(width, height, settings) {
      if (!settings.snowOn) return 0;
      return M.roundHalfAway((width * height) / 1e6 * lvl(C.flakesPerMegapoint, settings.density) * flakeShare(settings.performance));
    }

    /** Делит общий предел между мониторами пропорционально потребности. */
    static budget(targets) {
      const total = targets.reduce((a, b) => a + b, 0);
      if (total <= C.maxFlakes) return targets.slice();
      const k = C.maxFlakes / total;
      return targets.map((t) => Math.floor(t * k));
    }

    resize(width, height) {
      this.width = width; this.height = height;
      this.flakes = this.flakes.filter((f) => !(f.x > width + 60 || f.y > height + 20));
    }

    setCount(count, settings) {
      if (this.flakes.length > count) this.flakes.length = count;
      while (this.flakes.length < count) this.flakes.push(this.spawn(true, settings));
    }

    clear() { this.flakes = []; }

    layerFor(i, depth) { if (!depth) return 1; const m = i % 20; return m < 11 ? 0 : m < 18 ? 1 : 2; }

    spawn(initial, settings, forced) {
      const r = this.rng;
      const z = forced ?? this.layerFor(this.created, settings.depth);
      this.created += 1;
      const size = lvl(C.sizeScale, settings.flakeSize);
      const f = { x: -40 + r.next() * (this.width + 80), y: initial ? r.next() * this.height : -14 - r.next() * 30, layer: z,
        radius: 0, fallSpeed: 0, alpha: 0, swayAmp: 0, swayFreq: 0, phase: r.next() * 2 * Math.PI, windFactor: 0, crystal: false, rotation: 0, spin: 0 };
      if (z === 0) {
        f.radius = 0.9 + r.next() * 1.3; f.fallSpeed = 11 + r.next() * 8; f.alpha = 0.4 + r.next() * 0.3;
        f.swayAmp = 3 + r.next() * 6; f.swayFreq = 0.5 + r.next() * 0.7; f.windFactor = 0.45;
      } else if (z === 1) {
        f.radius = 1.9 + r.next() * 1.8; f.fallSpeed = 24 + r.next() * 14; f.alpha = 0.8 + r.next() * 0.2;
        f.swayAmp = 6 + r.next() * 12; f.swayFreq = 0.6 + r.next() * 0.9; f.windFactor = 0.8;
      } else {
        f.crystal = r.next() < 0.45;
        f.radius = f.crystal ? 4 + r.next() * 2.6 : 6 + r.next() * 8;
        f.fallSpeed = f.crystal ? 38 + r.next() * 14 : 52 + r.next() * 24;
        f.alpha = f.crystal ? 0.55 + r.next() * 0.25 : 0.22 + r.next() * 0.22;
        f.swayAmp = 10 + r.next() * 16; f.swayFreq = 0.4 + r.next() * 0.5; f.windFactor = 1.3;
        f.rotation = r.next() * 2 * Math.PI; f.spin = (r.next() - 0.5) * 1.8;
      }
      f.radius *= size;
      return f;
    }

    static drawX(f, time, sway) { return f.x + f.swayAmp * sway * Math.sin(time * f.swayFreq + f.phase); }

    step(dt, time, wind, settings, calm) {
      if (!(dt > 0)) return;
      const speedK = lvl(C.speedScale, settings.speed) * (calm ? C.calmSpeed : 1);
      const sway = calm ? C.calmSway : 1;
      const fl = this.flakes;
      for (let i = 0; i < fl.length; i++) {
        let f = fl[i];
        f.y += f.fallSpeed * speedK * dt * (1 - 0.15 * wind.gust);
        f.x += wind.speed * f.windFactor * dt;
        if (f.spin !== 0) f.rotation += f.spin * dt * (calm ? 0.3 : 1 + wind.gust * 2);
        if (f.y > this.height + 16) f = fl[i] = this.spawn(false, settings, f.layer);
        const xd = SnowField.drawX(f, time, sway);
        if (xd > this.width + 30) f.x -= this.width + 60; else if (xd < -30) f.x += this.width + 60;
      }
    }
  }

  /** Осыпающийся снег: комья (падают с ускорением, крутятся) и снежная пыль (тает). */
  class ShedField {
    constructor(seed) { this.rng = new WinterRandom(seed * 31 + 5); this.parts = []; }

    /** Снеговик рассыпался или декорация упала: комья и пыль из рамки {x, y, w, h} (как `puff` на Mac). */
    puff(rect, big) {
      if (!(rect.w > 0 && rect.h > 0)) return;
      const r = this.rng, n = big ? Math.floor(Math.min(40, rect.w * rect.h / 60)) : 10;
      for (let i = 0; i < Math.max(6, n); i++) {
        const x = rect.x + r.next() * rect.w, y = rect.y + r.next() * rect.h;
        if (big && r.next() < 0.45) {
          this.add({ kind: "clump", x, y, vx: (r.next() - 0.5) * 90, vy: -r.next() * 120, radius: 1.5 + r.next() * 3.5,
            stretch: 1 + r.next() * 0.6, rotation: r.next() * 2 * Math.PI, spin: (r.next() - 0.5) * 8, life: 4, life0: 4, seed: 1 + Math.floor(r.next() * 90) });
        }
        this.add({ kind: "powder", x, y, vx: (r.next() - 0.5) * 70, vy: -r.next() * 50, radius: 0.6 + r.next() * 1.4,
          stretch: 1, rotation: 0, spin: 0, life: 0.8 + r.next() * 1.2, life0: 2, seed: 0 });
      }
    }

    burst(drift, share) {
      const r = this.rng, big = share > 0.6;
      if (big) {
        // Пласты шапки — крупные вытянутые куски (как в макете).
        for (const s of drift.visible) {
          let x = s.a + 10;
          while (x < s.b - 20) {
            this.add({ kind: "clump", x, y: drift.top(x) + 4, vx: (r.next() - 0.5) * 30, vy: -r.next() * 25,
              radius: 4 + r.next() * 3, stretch: 1.9 + r.next() * 0.9, rotation: (r.next() - 0.5) * 0.4,
              spin: (r.next() - 0.5) * 3, life: 4, life0: 4, seed: 1 + Math.floor(r.next() * 90) });
            x += 34 + r.next() * 40;
          }
        }
      }
      for (const s of drift.visible) {
        let x = s.a + 3;
        while (x < s.b - 3) {
          const top = drift.top(x);
          if (r.next() < 0.7) {
            this.add({ kind: "clump", x, y: top + 2, vx: (r.next() - 0.5) * 55, vy: -r.next() * 45,
              radius: (0.9 + r.next() * 2.4) * (big ? 1.4 : 0.8), stretch: 1 + r.next() * 0.7,
              rotation: r.next() * 2 * Math.PI, spin: (r.next() - 0.5) * 9, life: 4, life0: 4, seed: 1 + Math.floor(r.next() * 90) });
          }
          for (let j = 0; j < 3; j++) {
            this.add({ kind: "powder", x: x + (r.next() - 0.5) * 8, y: top + r.next() * 6, vx: (r.next() - 0.5) * 80, vy: -r.next() * 45,
              radius: 0.6 + r.next() * 1.3, stretch: 1, rotation: 0, spin: 0, life: 1.2 + r.next() * 1.6, life0: 2.8, seed: 0 });
          }
          x += (big ? 9 : 16) * (0.6 + r.next() * 0.8);
        }
      }
    }

    add(p) {
      this.parts.push(p);
      if (this.parts.length > C.maxShedParticles) this.parts.splice(0, this.parts.length - C.maxShedParticles);
    }

    /**
     * Шаг: комья падают до floor(x) (верх сугроба под ними или низ экрана), рассыпаются в пыль и ненадолго остаются лежать
     * (landedSeconds). Возвращает, куда и сколько упало: [{ x, amount }] — сцена насыпает горки.
     */
    step(dt, wind, floor) {
      if (!(dt > 0) || !this.parts.length) return [];
      const r = this.rng, extra = [], landings = [];
      for (const p of this.parts) {
        if (p.kind === "powder") {
          p.vx += (wind * 0.6 - p.vx) * dt * 1.4;
          p.vy += (30 - p.vy) * dt * 1.3;
          p.x += p.vx * dt; p.y += p.vy * dt;
          p.life -= dt;
        } else if (p.kind === "landed") {
          p.life -= dt;
        } else {
          p.vy += 330 * dt; p.vx *= 1 - dt * 0.6;
          p.x += p.vx * dt; p.y += p.vy * dt; p.rotation += p.spin * dt;
          p.life -= dt;
          const ground = floor(p.x);
          if (p.y + p.radius * 0.4 >= ground) {
            landings.push({ x: p.x, amount: p.radius * 0.45 * p.stretch });
            const n = Math.trunc(4 + p.radius * 1.5);
            for (let j = 0; j < n; j++) {
              extra.push({ kind: "powder", x: p.x + (r.next() - 0.5) * p.radius * 2, y: p.y - 1, vx: (r.next() - 0.5) * 55, vy: -12 - r.next() * 34,
                radius: 0.6 + r.next() * 1.2, stretch: 1, rotation: 0, spin: 0, life: 0.6 + r.next() * 0.7, life0: 1.3, seed: 0 });
            }
            if (p.radius > 3.2) {
              // Крупный кусок раскалывается на три.
              for (let j = 0; j < 3; j++) {
                extra.push({ kind: "clump", x: p.x + (j - 1) * p.radius, y: ground - p.radius, vx: (j - 1) * 30 + (r.next() - 0.5) * 20,
                  vy: -50 - r.next() * 40, radius: p.radius * 0.4, stretch: 1.2, rotation: r.next() * 2 * Math.PI,
                  spin: (r.next() - 0.5) * 10, life: 3, life0: 3, seed: p.seed + j + 1 });
              }
            }
            p.kind = "landed";
            p.y = ground - p.radius * 0.3;
            p.life = C.landedSeconds; p.life0 = C.landedSeconds;
          }
        }
      }
      this.parts = this.parts.filter((p) => p.life > 0);
      for (const p of extra) this.add(p);
      return landings;
    }

    clear() { this.parts = []; }
  }

  return { windAt, SnowField, ShedField };
});
