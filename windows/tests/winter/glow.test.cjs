"use strict";
// Сияющие звери (этап 5): core/glow.js — выход оленя, лисы, совы по времени, искры и следы, один зверь на монитор,
// «Убрать декорации», настройки и меню.
const test = require("node:test");
const assert = require("node:assert/strict");
const { WinterScene } = require("../../winter/core/scene");
const { GLOW_LIMITS, glowGaitFoot } = require("../../winter/core/glow");
const S = require("../../winter/core/settings");
const { winterMenu } = require("../../winter/menu");

const rules = { noDriftApps: new Set(), showInCapture: false };
const settings = S.defaultWinterSettings();
const taskbar = { frame: { x: 0, y: 1032, w: 1920, h: 48 }, edge: "bottom", autohide: false, centered: true };
function sceneWith(windows = [], bar = null) {
  const sc = new WinterScene({ key: "1", w: 1920, h: 1080 }, 9);
  sc.updateSurfaces({ windows, taskbar: bar, settings, rules, now: 0 });
  sc.advanceGrowth(1200, 3);
  return sc;
}
const run = (sc, from, seconds, calm = false) => { let t = from; for (let i = 0; i < Math.round(seconds * 30); i++) { t += 1 / 30; sc.stepGlow(1 / 30, t, calm); } return t; };

test("олень: появляется, идёт, стоит (нюхает снег), уходит и тает; следы-искры на земле; искр не больше предела", () => {
  const sc = sceneWith([], taskbar);
  assert.equal(sc.summonGlow("deer", 0), true);
  assert.equal(sc.summonGlow("owl", 0), false, "один зверь на монитор");
  const b = sc.glow.beast;
  const dip = sc.floor.dip;
  for (const x of [b.x0, b.x1, b.x2]) assert.ok(x < dip.a - 29 || x > dip.b + 29, `над значками панели задач: ${x}`);
  let t = run(sc, 0, 3);
  assert.equal(b.pose.mode, "walk");
  assert.ok(sc.glow.prints.length > 0, "следы");
  for (const p of sc.glow.prints) assert.ok(Math.abs(p.y - (sc.surfaceTop("ground", p.x) + 0.4)) < 1e-6);
  t = run(sc, t, 6);
  assert.equal(b.pose.mode, "stand");
  assert.ok(sc.glow.sparks.length > 0 && sc.glow.sparks.length <= GLOW_LIMITS.maxSparks);
  t = run(sc, t, 9);
  assert.equal(sc.glow.beast, null, "ушёл");
  t = run(sc, t, 4);
  assert.ok(sc.glow.isEmpty, "искры и следы погасли");
});

test("сова садится на кромку окна не над кнопками заголовка и едет с окном; «Убрать декорации» — тает сразу", () => {
  const win = { id: 5, pid: 1, frame: { x: 300, y: 400, w: 700, h: 400 } };
  const sc = sceneWith([win]);
  sc.summonGlow("owl", 0);
  const b = sc.glow.beast;
  assert.deepEqual(b.perch, { window: 5 });
  assert.ok(b.perchPoint.x <= 1000 - 140);
  let t = run(sc, 0, 6);
  assert.equal(b.pose.mode, "perch");
  const x0 = b.pose.x;
  sc.updateSurfaces({ windows: [{ ...win, frame: { ...win.frame, x: 330 } }], taskbar: null, settings, rules, now: 1 });
  t = run(sc, t, 0.1);
  assert.ok(Math.abs(b.pose.x - (x0 + 30)) < 1e-6);
  const sparks = sc.glow.sparks.length;
  sc.removeAllDecor(t);
  assert.equal(sc.glow.beast, null);
  assert.ok(sc.glow.sparks.length > sparks || sparks >= GLOW_LIMITS.maxSparks, "вспышка на месте");
});

test("«Уменьшить движение»: ни искр, ни следов; лиса уходит за 12.6 с", () => {
  const sc = sceneWith();
  sc.summonGlow("fox", 0);
  run(sc, 0, 13, true);
  assert.equal(sc.glow.beast, null);
  assert.equal(sc.glow.sparks.length + sc.glow.prints.length, 0);
});

test("шаг ноги: опора до duty, перенос после", () => {
  assert.equal(glowGaitFoot(0, 0, 0.6, 8, 3).down, true);
  assert.equal(glowGaitFoot(0.7, 0, 0.6, 8, 3).down, false);
  assert.ok(glowGaitFoot(0.8, 0, 0.6, 8, 3).dy < 0);
});

test("настройки и меню «Сияющие звери ›»", () => {
  assert.deepEqual(settings.glowKinds, ["deer", "fox", "owl"]);
  assert.equal(settings.glowInterval, 30);
  assert.equal(S.glowAlpha(settings), 1);
  assert.equal(S.glowAlpha({ glowBrightness: 1 }), 0.4);
  const n = S.normalizeWinterSettings({ glowKinds: ["owl", "owl", "cat"], glowInterval: 5, glowBrightness: 9 });
  assert.deepEqual(n.glowKinds, ["owl"]);
  assert.equal(n.glowInterval, 30);
  assert.equal(n.glowBrightness, 5);
  const called = [];
  const m = winterMenu({ state: "running" }, { ...settings, enabled: true }, { set: (p) => called.push(p),
    decor: { canCallGlow: (k) => k === "owl", callGlow: (k) => called.push(k) } })[0].submenu;
  const sub = m.find((i) => i.label === "Сияющие звери").submenu;
  assert.deepEqual(sub.filter((i) => i.label).map((i) => [i.label, i.enabled !== false]), [["Позвать случайного", true], ["Олень", false], ["Лиса", false], ["Сова", true], ["Приходят сами", true]]);
  sub.find((i) => i.label === "Позвать случайного").click();
  sub.find((i) => i.label === "Сова").click();
  sub.find((i) => i.label === "Приходят сами").click();
  assert.deepEqual(called, ["owl", "owl", { glowAuto: false }]);
});
