"use strict";
// Общая часть «Зимы» (Mac и Windows): ГПСЧ Парка–Миллера и мелкая математика. Тот же генератор, что `prng` в макете
// и `WinterRandom` на Mac: одинаковое зерно — одинаковые сугробы и снег на обеих платформах (docs/winter-behavior.md).
// Файлы core/ работают и в Node (тесты, main), и на странице оверлея (<script>, без require): там всё складывается
// в одно пространство имён `WinterCore`, поэтому имена экспорта во всех файлах core/ разные.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require);
  else { const W = (globalThis.WinterCore ||= {}); Object.assign(W, factory(() => W)); }
})(function () {
  const TAU = Math.PI * 2;

  /** Генератор: числа в (0, 1). Зерно — как у Mac: |floor(seed)| mod (2³¹−2) + 1. */
  class WinterRandom {
    constructor(seed) { this.state = (Math.floor(Math.abs(seed)) % 2147483646) + 1; }
    next() { this.state = (this.state * 16807) % 2147483647; return this.state / 2147483647; }
    range(a, b) { return a + (b - a) * this.next(); }
  }

  const clamp = (v, a, b) => (v < a ? a : v > b ? b : v);
  const lerp = (a, b, u) => a + (b - a) * u;
  const smoothstep = (a, b, x) => { const u = clamp((x - a) / (b - a), 0, 1); return u * u * (3 - 2 * u); };
  const ease = (u) => (u < 0.5 ? 2 * u * u : 1 - Math.pow(-2 * u + 2, 2) / 2);
  /** Округление как `.rounded()` в Swift: половина — от нуля. */
  const roundHalfAway = (x) => Math.sign(x) * Math.round(Math.abs(x));

  return { WinterRandom, WinterMath: { clamp, lerp, smoothstep, ease, roundHalfAway, TAU } };
});
