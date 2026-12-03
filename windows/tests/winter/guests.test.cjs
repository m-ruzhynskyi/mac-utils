"use strict";
// Гости (этап 4): core/guests.js — пределы, ходьба и стояние, курсор, насесты птиц, отклик на клик, уход; меню и настройки.
const test = require("node:test");
const assert = require("node:assert/strict");
const { WinterScene } = require("../../winter/core/scene");
const { WinterConstants: C } = require("../../winter/core/constants");
const { WIN_TITLE_BUTTONS } = require("../../winter/core/guests");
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
const run = (sc, seconds, t0 = 0, cursor = null) => { let t = t0; for (let i = 0; i < Math.round(seconds * 30); i++) { t += 1 / 30; sc.stepGuests(1 / 30, t, cursor); } return t; };

test("не больше трёх гостей; снегири — парой и только если есть место на двоих", () => {
  const sc = sceneWith();
  assert.equal(sc.spawnGuest("bullfinches", 0), 2);
  assert.equal(sc.spawnGuest("bullfinches", 0), 0, "место только на одного");
  assert.equal(sc.spawnGuest("penguin", 0), 1);
  assert.equal(sc.spawnGuest("hare", 0), 0);
  assert.equal(sc.guests.count, 3);
  assert.equal(sc.spawnGuest("bomb", 0), 0);
});

test("зверь приходит из-за края, ходит по земле (ноги в снегу), стоит, через guestStayMax уходит за край", () => {
  const sc = sceneWith([], taskbar);
  sc.spawnGuest("penguin", 0);
  const g = sc.guests.items[0];
  assert.ok(g.pose.x < 0 || g.pose.x > 1920, "из-за края");
  let t = run(sc, 60);
  assert.ok(g.pose.x > 0 && g.pose.x < 1920, "дошёл до экрана");
  assert.ok(Math.abs(g.pose.y - (sc.surfaceTop("ground", g.pose.x) + 1.2 * g.unit)) < 1e-6);
  t = run(sc, C.guestStayMax + 400, t);
  assert.equal(sc.guests.items.length, 0, "ушёл");
});

test("курсор впереди у земли — зверь останавливается и смотрит на него", () => {
  const sc = sceneWith();
  sc.spawnGuest("hare", 0);
  const g = sc.guests.items[0];
  let t = 0;
  for (let i = 0; i < 600 && g.segment.type !== "stand"; i++) {
    t += 1 / 30;
    const cursor = g.pose.x > 0 && g.pose.x < 1920 ? { x: g.pose.x + g.pose.dir * 50, y: g.pose.y - 20 } : null;
    sc.stepGuests(1 / 30, t, cursor);
  }
  assert.equal(g.segment.type, "stand");
  assert.ok(g.segment.until - g.segment.start < 2.5, "короткая остановка у курсора, а не обычное стояние");
  assert.equal(g.pose.gaze, g.pose.dir);
});

test("снегири садятся на кромки окон и землю, у переднего окна — не над кнопками заголовка справа", () => {
  const front = { id: 5, pid: 1, frame: { x: 300, y: 400, w: 700, h: 400 } };
  const sc = sceneWith([front]);
  const cands = sc.perchCandidates();
  const onWin = cands.filter((c) => c.anchor !== "ground");
  assert.ok(onWin.length > 0);
  for (const c of onWin) assert.ok(c.x <= 1000 - WIN_TITLE_BUTTONS, `насест над кнопками: ${c.x}`);
  sc.spawnGuest("bullfinches", 0);
  let t = run(sc, 4);
  const perched = sc.guests.items.filter((g) => g.segment.type === "perch");
  assert.ok(perched.length >= 1, "сели");
  for (const g of perched) {
    const top = sc.surfaceTop(g.anchor, g.pose.x);
    assert.ok(Math.abs(g.pose.y - (top + 0.4)) < 1e-6, "на кромке");
  }
  // Курсор рядом — птица улетает на другой насест.
  const b = perched[0];
  sc.stepGuests(1 / 30, t + 1 / 30, { x: b.pose.x + 5, y: b.pose.y - 5 });
  assert.equal(b.segment.type, "fly");
});

test("окно с птицей уехало — птица едет с ним; клик — отзыв; «Убрать декорации» — все уходят", () => {
  const win = { id: 5, pid: 1, frame: { x: 300, y: 400, w: 700, h: 400 } };
  const sc = sceneWith([win]);
  sc.spawnGuest("bullfinches", 0);
  let t = 0, b = null;
  for (let i = 0; i < 400 && !b; i++) { t = run(sc, 0.1, t); b = sc.guests.items.find((g) => g.segment.type === "perch" && g.anchor !== "ground"); }
  if (b) {
    const x0 = b.pose.x;
    sc.updateSurfaces({ windows: [{ ...win, frame: { ...win.frame, x: 340 } }], taskbar: null, settings, rules, now: 1 });
    sc.stepGuests(1 / 30, t + 1 / 30, null);
    assert.ok(Math.abs(b.pose.x - (x0 + 40)) < 1e-6);
  }
  sc.spawnGuest("penguin", t);
  const p = sc.guests.items.find((g) => g.species === "penguin");
  sc.pokeGuest(p.id, t);
  assert.deepEqual([p.segment.type, p.segment.flap], ["stand", true]);
  sc.removeAllDecor(t);
  assert.ok(sc.guests.items.every((g) => g.leaving));
  assert.equal(sc.guestHitRects.length, 0, "уходящие мышь не ловят");
  run(sc, 120, t);
  assert.equal(sc.guests.items.length, 0);
});

test("лиса на клик ныряет в снег; рамка гостя не заходит на панель задач", () => {
  const sc = sceneWith([], taskbar);
  sc.spawnGuest("fox", 0);
  const f = sc.guests.items[0];
  run(sc, 40);
  sc.pokeGuest(f.id, 40);
  assert.equal(f.segment.type, "pounce");
  for (const h of sc.guestHitRects) assert.ok(h.rect.y + h.rect.h <= 1032 + 1e-9);
});

test("настройки гостей: по умолчанию все, кроме лисы, сами раз в 20 минут; мусор отброшен", () => {
  assert.deepEqual(settings.guestKinds, ["penguin", "bullfinches", "hare"]);
  assert.equal(settings.guestsAuto, true);
  assert.equal(settings.guestInterval, 20);
  const n = S.normalizeWinterSettings({ guestKinds: ["fox", "fox", "dragon", 5], guestInterval: 7, guestsAuto: "yes" });
  assert.deepEqual(n.guestKinds, ["fox"]);
  assert.equal(n.guestInterval, 20);
  assert.equal(n.guestsAuto, true);
  assert.equal(S.normalizeWinterSettings({ guestInterval: 60 }).guestInterval, 60);
});

test("меню «Позвать гостей ›»: четверо, «Заходят сами»; недоступные — серые", () => {
  const called = [];
  const m = winterMenu({ state: "running" }, { ...settings, enabled: true }, {
    set: (p) => called.push(p),
    decor: { canTree: true, canSnowman: true, has: false, canCallGuest: (k) => k !== "bullfinches", callGuest: (k) => called.push(k) },
  })[0].submenu;
  const sub = m.find((i) => i.label === "Позвать гостей").submenu;
  assert.deepEqual(sub.filter((i) => i.label).map((i) => i.label), ["Пингвинёнок", "Снегири", "Заяц", "Лиса", "Заходят сами"]);
  assert.equal(sub.find((i) => i.label === "Снегири").enabled, false);
  sub.find((i) => i.label === "Лиса").click();
  sub.find((i) => i.label === "Заходят сами").click();
  assert.deepEqual(called, ["fox", { guestsAuto: false }]);
});
