"use strict";
// Звук (этап 6): winter/sound.js с заглушкой AudioContext — в тестах ничего не играет и устройство не открывается.
const test = require("node:test");
const assert = require("node:assert/strict");
const { WinterSound, soundLevel } = require("../../winter/sound");
const S = require("../../winter/core/settings");

/** Заглушка Web Audio: считает узлы и запуски, параметры запоминают последнее значение. */
function fakeContext() {
  const param = (v = 0) => ({ value: v, events: [], setTargetAtTime(x, t) { this.events.push(["target", x, t]); this.value = x; },
    setValueAtTime(x, t) { this.events.push(["set", x, t]); }, linearRampToValueAtTime(x, t) { this.events.push(["lin", x, t]); }, exponentialRampToValueAtTime(x, t) { this.events.push(["exp", x, t]); } });
  const node = (extra) => ({ connect() {}, ...extra });
  const c = { sampleRate: 8000, currentTime: 0, state: "running", started: [], destination: {},
    createBuffer: (ch, n) => { const d = new Float32Array(n); return { getChannelData: () => d }; },
    createGain: () => node({ gain: param(1) }),
    createBiquadFilter: () => node({ type: "", frequency: param(0), Q: param(1) }),
    createBufferSource: () => node({ start: (...a) => c.started.push(a) }),
    suspend() { c.state = "suspended"; }, resume() { c.state = "running"; }, close() { c.state = "closed"; } };
  return c;
}

test("пока on не пришёл, контекста нет; on — граф и расписание; off — затухание и сон", (t) => {
  t.mock.timers.enable({ apis: ["setInterval", "setTimeout"] });
  let made = 0, ctx = null;
  const snd = new WinterSound(() => { made++; ctx = fakeContext(); return ctx; });
  snd.set({ on: false, wind: 3, crunch: 2, fire: 3 });
  assert.equal(made, 0, "выключенный звук не открывает аудиоустройство");
  snd.set({ on: true, wind: 3, crunch: 2, fire: 3, windStrength: 3 });
  assert.equal(made, 1);
  assert.ok(snd.playing);
  assert.equal(snd.master.gain.value, 0.9);
  // 10 секунд расписания: щелчки камина ~6/с и хотя бы одна прогулка по снегу
  for (let i = 0; i < 100; i++) { ctx.currentTime += 0.1; t.mock.timers.tick(100); }
  const loops = 2, n = ctx.started.length - loops;
  assert.ok(n > 40, `щелчков и шагов: ${n}`);
  snd.set({ on: false });
  assert.equal(snd.master.gain.value, 0, "гаснет");
  t.mock.timers.tick(1600);
  assert.equal(ctx.state, "suspended", "после затухания контекст спит");
  const before = ctx.started.length;
  for (let i = 0; i < 20; i++) { ctx.currentTime += 0.1; t.mock.timers.tick(100); }
  assert.equal(ctx.started.length, before, "выключен — ничего не расписывается");
  snd.set({ on: true, wind: 0, crunch: 0, fire: 0 });
  assert.equal(made, 1, "контекст переиспользуется");
  assert.equal(ctx.state, "running");
  snd.dispose();
  assert.equal(ctx.state, "closed");
});

test("громкость 0…5: 0 — тишина, 5 — максимум; настройки по умолчанию — звук выключен, уровни 0…5", () => {
  assert.equal(soundLevel(0), 0);
  assert.equal(soundLevel(5), 1);
  assert.ok(soundLevel(2) < soundLevel(3));
  const d = S.defaultWinterSettings();
  assert.equal(d.soundOn, false);
  const n = S.normalizeWinterSettings({ soundOn: true, soundWind: 0, soundCrunch: 9, soundFire: -2 });
  assert.deepEqual([n.soundOn, n.soundWind, n.soundCrunch, n.soundFire], [true, 0, 5, 0]);
  for (const name of Object.keys(S.WinterTitles.ATMOSPHERE)) assert.equal(S.applyAtmosphere(name, d).soundOn, false, `${name} звук не включает`);
});
