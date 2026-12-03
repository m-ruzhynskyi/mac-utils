"use strict";
// Гирлянда: провисающие дуги, на каждой три огонька — как `Garland` на Mac. На Windows висит по верхнему краю экрана (y0 = 0).
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function (require) {
  const { WinterRandom, WinterMath: M } = require("./random");
  const { WinterConstants: C } = require("./constants");
  const { PALETTE_COLORS, BRIGHTNESS_VALUE, calmGarlandMode } = require("./settings");

  class Garland {
    constructor(width, y0, settings, calm) {
      this.width = width;
      this.y0 = y0;
      this.spans = Math.max(4, M.roundHalfAway(width / C.garlandSpan));
      this.mode = calm ? calmGarlandMode(settings.garlandMode) : settings.garlandMode;
      this.colors = PALETTE_COLORS[settings.palette] || PALETTE_COLORS.warm;
      this.brightness = BRIGHTNESS_VALUE[settings.garlandBrightness] ?? C.brightness[1];
      this.starsAndTrees = settings.starsAndTrees;
      this.calm = calm;
    }

    get spanWidth() { return this.width / this.spans; }

    /** Дуга i: квадратичная Безье от (ax, y0) до (bx, y0) с контрольной точкой (cx, cy). */
    arc(i, time = 0, gust = 0) {
      const sp = this.spanWidth, ax = i * sp, bx = ax + sp;
      const sag = C.garlandSag + (this.calm ? 0 : 2.2 * Math.sin(time * 0.9 + i * 1.7) + gust * 3);
      const sw = this.calm ? 0 : Math.sin(time * 0.7 + i) * 2 + gust * 5;
      return { ax, bx, cx: ax + sp / 2 + sw, cy: this.y0 + 2 * sag };
    }

    bulbs(time = 0, gust = 0) {
      const out = [];
      let k = 0;
      for (let i = 0; i < this.spans; i++) {
        const a = this.arc(i, time, gust);
        for (const t of C.garlandBulbT) {
          const x = (1 - t) * (1 - t) * a.ax + 2 * (1 - t) * t * a.cx + t * t * a.bx;
          const y = (1 - t) * (1 - t) * this.y0 + 2 * (1 - t) * t * a.cy + t * t * this.y0;
          let kind = "bulb";
          if (this.starsAndTrees) kind = k % 5 === 3 ? "star" : k % 5 === 4 ? "tree" : "bulb";
          out.push({ index: k, x, y, kind, color: this.colors[k % this.colors.length], phase: k * 0.9 });
          k += 1;
        }
      }
      return out;
    }

    /** Яркость огонька 0…1 (с учётом настройки яркости). */
    level(bulb, t) {
      let raw;
      switch (this.mode) {
        case "steady": raw = 0.9; break;
        case "breath": {
          const period = C.breathPeriod * (this.calm ? 2 : 1);
          raw = this.calm ? 0.8 + 0.1 * Math.sin((t * 2 * Math.PI) / period + bulb.phase)
            : 0.5 + 0.5 * (0.5 + 0.5 * Math.sin((t * 2 * Math.PI) / period + bulb.phase));
          break;
        }
        case "chase": {
          const u = bulb.index / 3 - t * 1.2;
          const w = 0.5 + 0.5 * Math.cos(2 * Math.PI * u);
          raw = 0.3 + 0.7 * Math.pow(w, 3);
          break;
        }
        default: {
          const r = new WinterRandom(bulb.index * 131 + 7);
          const f = 0.6 + r.next() * 1.6, p = r.next() * 2 * Math.PI;
          raw = 0.55 + 0.45 * Math.pow(Math.max(0, Math.sin(t * f + p)), 6);
        }
      }
      return M.clamp(raw, 0, 1) * this.brightness;
    }

    /** Нижняя граница гирлянды с огоньками, DIP от верха экрана. */
    get bottom() { return this.y0 + C.garlandSag + 2.2 + 3 + 11 * C.garlandBulbScale; }
  }

  return { Garland };
});
