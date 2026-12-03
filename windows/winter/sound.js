"use strict";
// Звук «Зимы» (этап 6): ветер, хруст снега, камин — синтез Web Audio прямо в коде, без записанных файлов (своё, CC0).
// Играет только один оверлей (основной монитор) и только когда main прислал on: звук включён явно, зима идёт,
// микрофон свободен, наша трансляция без звука. AudioContext создаётся при первом on — до этого (и в тестах) его нет.
// Громкости 0…5 на каждый звук; смена — плавно, выключение — затухание за ~1 с, потом контекст засыпает.
(function (factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else globalThis.WinterSound = factory().WinterSound;
})(function () {
  const FADE = 0.35; // постоянная времени плавных переходов, с
  const LOOK = 0.4; // на сколько вперёд расписываются щелчки и шаги, с

  /** Детерминированный генератор (как WinterRandom): одинаковый звук от запуска к запуску. */
  function prng(seed) {
    let s = seed >>> 0;
    return () => { s = (s + 0x6d2b79f5) >>> 0; let t = s; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
  }

  /** Уровень 0…5 → множитель громкости (по слуху почти линейно, 0 — тишина). */
  const level = (v) => { const x = Math.min(5, Math.max(0, Number(v) || 0)) / 5; return x * x * 0.7 + x * 0.3; };

  class WinterSound {
    /** makeContext — фабрика AudioContext (в тестах — заглушка или OfflineAudioContext). */
    constructor(makeContext) {
      this.makeContext = makeContext || (() => new (globalThis.AudioContext || globalThis.webkitAudioContext)());
      this.ctx = null; this.want = { on: false, wind: 0, crunch: 0, fire: 0, windStrength: 3 };
      this.timer = null; this.sleepTimer = null; this.rnd = prng(20261203);
      this.nextCrackle = 0; this.nextWalk = 0; this.gust = 0;
    }

    get playing() { return !!this.ctx && this.want.on; }

    /** Что играть: { on, wind, crunch, fire (0…5), windStrength (1…5) }. */
    set(next) {
      const w = { ...this.want, ...next, on: !!(next && next.on) };
      this.want = w;
      if (!w.on) { this.fadeOut(); return; }
      if (!this.ctx) this.build();
      clearTimeout(this.sleepTimer); this.sleepTimer = null;
      try { if (this.ctx.state === "suspended" && this.ctx.resume) { const p = this.ctx.resume(); if (p && p.catch) p.catch(() => {}); } } catch (_) {}
      this.applyLevels();
      if (!this.timer) this.timer = setInterval(() => this.tick(), 100);
      this.tick();
    }

    dispose() {
      clearInterval(this.timer); this.timer = null;
      clearTimeout(this.sleepTimer); this.sleepTimer = null;
      const c = this.ctx; this.ctx = null;
      if (c && c.close) { try { c.close(); } catch (_) {} }
    }

    // ---------- граф ----------
    build() {
      const c = this.ctx = this.makeContext(), r = this.rnd, sr = c.sampleRate;
      // Белый шум (4 с) и «коричневый» (интеграл белого) для гула огня — по одному буферу на всё.
      const n = Math.floor(sr * 4);
      this.white = c.createBuffer(1, n, sr);
      this.brown = c.createBuffer(1, n, sr);
      const w = this.white.getChannelData(0), b = this.brown.getChannelData(0);
      let last = 0;
      for (let i = 0; i < n; i++) { const x = r() * 2 - 1; w[i] = x; last = (last + 0.02 * x) / 1.02; b[i] = last * 3.5; }

      this.master = c.createGain(); this.master.gain.value = 0; this.master.connect(c.destination);
      const loop = (buf) => { const s = c.createBufferSource(); s.buffer = buf; s.loop = true; s.start(); return s; };

      // Ветер: шум через полосу, которая медленно ходит; порывы — громкость и высота.
      this.windBand = c.createBiquadFilter(); this.windBand.type = "bandpass"; this.windBand.frequency.value = 500; this.windBand.Q.value = 0.8;
      this.windLow = c.createBiquadFilter(); this.windLow.type = "lowpass"; this.windLow.frequency.value = 1400;
      this.windGain = c.createGain(); this.windGain.gain.value = 0;
      loop(this.white).connect(this.windBand); this.windBand.connect(this.windLow); this.windLow.connect(this.windGain); this.windGain.connect(this.master);

      // Камин: низкий гул и щелчки (короткие всплески шума, расписываются в tick).
      this.fireLow = c.createBiquadFilter(); this.fireLow.type = "lowpass"; this.fireLow.frequency.value = 320;
      this.fireGain = c.createGain(); this.fireGain.gain.value = 0;
      loop(this.brown).connect(this.fireLow); this.fireLow.connect(this.fireGain); this.fireGain.connect(this.master);
      this.crackleBus = c.createGain(); this.crackleBus.gain.value = 0; this.crackleBus.connect(this.master);

      // Хруст: шаги по снегу (расписываются в tick).
      this.crunchBus = c.createGain(); this.crunchBus.gain.value = 0; this.crunchBus.connect(this.master);
      this.nextCrackle = c.currentTime; this.nextWalk = c.currentTime + 2 + r() * 4;
    }

    applyLevels() {
      const c = this.ctx, t = c.currentTime, w = this.want;
      this.master.gain.setTargetAtTime(0.9, t, FADE);
      this.windLevel = level(w.wind) * (0.55 + 0.09 * Math.min(5, Math.max(1, w.windStrength || 3))) * 0.8;
      this.fireGain.gain.setTargetAtTime(level(w.fire) * 0.5, t, FADE);
      this.crackleBus.gain.setTargetAtTime(level(w.fire) * 0.55, t, FADE);
      this.crunchBus.gain.setTargetAtTime(level(w.crunch) * 0.5, t, FADE);
    }

    fadeOut() {
      clearInterval(this.timer); this.timer = null;
      const c = this.ctx;
      if (!c) return;
      try { this.master.gain.setTargetAtTime(0, c.currentTime, FADE); } catch (_) {}
      clearTimeout(this.sleepTimer);
      this.sleepTimer = setTimeout(() => { this.sleepTimer = null; if (!this.want.on && this.ctx && this.ctx.suspend) { try { const p = this.ctx.suspend(); if (p && p.catch) p.catch(() => {}); } catch (_) {} } }, 1500);
    }

    // ---------- расписание ----------
    /** Раз в 100 мс: порывы ветра, щелчки огня и шаги на LOOK секунд вперёд. */
    tick(until) {
      const c = this.ctx;
      if (!c || !this.want.on) return;
      const t = c.currentTime, end = until ?? t + LOOK, r = this.rnd;
      // Порывы: сумма медленных синусов с несоизмеримыми периодами — без повторов на слух.
      const g = 0.55 + 0.25 * Math.sin(t * 0.21) + 0.15 * Math.sin(t * 0.53 + 1.3) + 0.1 * Math.sin(t * 1.27 + 0.4);
      this.windGain.gain.setTargetAtTime(this.windLevel * Math.max(0.15, g), t, 0.6);
      this.windBand.frequency.setTargetAtTime(320 + 520 * Math.max(0, g), t, 0.8);
      if (this.want.fire > 0) {
        if (this.nextCrackle < t) this.nextCrackle = t;
        while (this.nextCrackle < end) {
          this.crackle(this.nextCrackle);
          this.nextCrackle += -Math.log(1 - r() * 0.999) / 6; // ~6 щелчков в секунду, вразнобой
        }
      }
      if (this.want.crunch > 0) {
        if (this.nextWalk < t) this.nextWalk = t + 1 + r() * 3;
        if (this.nextWalk < end) {
          // Кто-то проходит: 4–8 шагов через ~0.55 с, потом тишина 6–14 с.
          const steps = 4 + Math.floor(r() * 5), gap = 0.5 + r() * 0.12;
          for (let i = 0; i < steps; i++) this.step(this.nextWalk + i * gap * (0.94 + r() * 0.12), 0.65 + 0.35 * Math.sin((i + 0.5) / steps * Math.PI));
          this.nextWalk += steps * gap + 6 + r() * 8;
        }
      }
    }

    /** Щелчок полена: 6–25 мс шума в высокой полосе, острая атака и быстрый спад. */
    crackle(at) {
      const c = this.ctx, r = this.rnd;
      const src = c.createBufferSource(); src.buffer = this.white;
      const f = c.createBiquadFilter(); f.type = "bandpass"; f.frequency.value = 1400 + r() * 3600; f.Q.value = 1.2 + r() * 2;
      const g = c.createGain(), dur = 0.006 + r() * 0.02, amp = 0.15 + r() * r() * 1.2;
      g.gain.setValueAtTime(0, at); g.gain.linearRampToValueAtTime(amp, at + 0.001); g.gain.exponentialRampToValueAtTime(0.0005, at + dur);
      src.connect(f); f.connect(g); g.connect(this.crackleBus);
      src.start(at, r() * 3.5, dur + 0.01);
    }

    /** Шаг по снегу: ~0.14 с шума, внутри — дробь мелких хрустов (зёрна наста ломаются одно за другим). */
    step(at, amp) {
      const c = this.ctx, r = this.rnd;
      const src = c.createBufferSource(); src.buffer = this.white;
      const hp = c.createBiquadFilter(); hp.type = "highpass"; hp.frequency.value = 700;
      const bp = c.createBiquadFilter(); bp.type = "bandpass"; bp.frequency.value = 2200 + r() * 900; bp.Q.value = 0.7;
      const g = c.createGain(), dur = 0.12 + r() * 0.05;
      g.gain.setValueAtTime(0, at);
      const grains = 7 + Math.floor(r() * 6);
      for (let i = 0; i < grains; i++) {
        const t = at + (i / grains) * dur * (0.9 + r() * 0.2);
        const env = Math.sin(Math.PI * (i + 0.5) / grains);
        g.gain.setValueAtTime(amp * env * (0.4 + r() * 0.6), t);
        g.gain.setValueAtTime(amp * env * 0.12, t + 0.004 + r() * 0.006);
      }
      g.gain.setValueAtTime(0, at + dur);
      src.connect(hp); hp.connect(bp); bp.connect(g); g.connect(this.crunchBus);
      src.start(at, r() * 3.5, dur + 0.02);
    }
  }

  return { WinterSound, soundLevel: level };
});
