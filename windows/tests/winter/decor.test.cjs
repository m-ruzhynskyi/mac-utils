"use strict";
// Снеговики и ёлки (этап 3): ядро core/decor.js — пределы, ярусы, опоры (окно, земля, панель задач), падение, таяние,
// мышь, сохранение. Общий вектор `snowman` (катание и ярус) — в spec.test.cjs.
const test = require("node:test");
const assert = require("node:assert/strict");
const { WinterScene } = require("../../winter/core/scene");
const { WinterConstants: C } = require("../../winter/core/constants");
const S = require("../../winter/core/settings");
const { normalizeScene, normalizeDecor } = require("../../winter/store");
const { parseAltLine } = require("../../winter/geometry");
const { winterMenu } = require("../../winter/menu");

const rules = { noDriftApps: new Set(), showInCapture: false };
const settings = S.defaultWinterSettings();
function sceneWith(windows = [], taskbar = null) {
  const sc = new WinterScene({ key: "1", w: 1920, h: 1080 }, 9);
  sc.updateSurfaces({ windows, taskbar, settings, rules, now: 0 });
  sc.advanceGrowth(1200, 3);
  return sc;
}
const step = (sc, seconds, t0 = 0) => { let t = t0; for (let i = 0; i < seconds * 60; i++) { t += 1 / 60; sc.stepDecor(1 / 60, t); } return t; };
const taskbar = { frame: { x: 0, y: 1032, w: 1920, h: 48 }, edge: "bottom", autohide: false, centered: true };

test("пределы: 10 снеговиков (ком — тоже снеговик), 3 ёлки; новые встают на свободное место земли", () => {
  const sc = sceneWith();
  for (let i = 0; i < 10; i++) assert.notEqual(sc.addBall(), null);
  assert.equal(sc.addBall(), null);
  for (let i = 0; i < 3; i++) assert.notEqual(sc.addTree(), null);
  assert.equal(sc.addTree(), null);
  assert.equal(sc.decor.snowmanCount, 10);
  assert.equal(sc.decor.treeCount, 3);
  for (const d of sc.decor.items) {
    assert.ok(d.x >= 0 && d.x <= 1920);
    assert.ok(Math.abs(d.y - (sc.surfaceTop("ground", d.x) + (d.kind === "tree" ? 1 : d.tiers[0] * C.ballSink))) < 1e-9, "стоит на земле");
  }
  assert.equal(sc.altClickStrip, null, "снеговиков 10 — Alt-клик не лепит");
});

test("на панели задач: земля — её сугроб; без сугроба — верх панели; новые ёлки не над значками", () => {
  const sc = sceneWith([], taskbar);
  assert.equal(sc.floor.kind, "bar");
  const id = sc.addTree();
  const t = sc.decor.item(id);
  assert.ok(t.x < sc.floor.dip.a - 30 || t.x > sc.floor.dip.b + 30, `ёлка над значками: ${t.x}`);
  assert.ok(t.y <= 1032 + 1);
  const bare = new WinterScene({ key: "1", w: 1920, h: 1080 }, 9);
  bare.updateSurfaces({ windows: [], taskbar, settings: { ...settings, driftOnDock: false }, rules, now: 0 });
  assert.equal(bare.floor, null);
  assert.equal(bare.surfaceTop("ground", 500), 1032, "без сугроба — верх панели задач");
});

test("ярусы: ком на ком — не больше трёх, каждый не больше 0.85 нижнего; двойной клик — рассыпается", () => {
  const sc = sceneWith();
  const base = sc.addBall(400);
  sc.decor.item(base).tiers[0] = 18;
  for (let k = 0; k < 3; k++) {
    const s = sc.decor.item(base);
    const b = sc.addBall(1200);
    sc.decor.item(b).tiers[0] = 16;
    sc.beginDrag(b, { x: 1200, y: sc.decor.item(b).y });
    const top = s.y + s.tierCenters.at(-1) - s.tiers.at(-1);
    sc.dragDecor({ x: s.x, y: top - 4 }, 1);
    sc.endDrag(1);
    if (k < 2) assert.equal(sc.decor.item(b), null, "ком стал ярусом");
    else assert.notEqual(sc.decor.item(b), null, "четвёртого яруса нет — ком остался комом");
  }
  const s = sc.decor.item(base);
  assert.equal(s.tiers.length, 3);
  assert.ok(Math.abs(s.tiers[1] - 18 * 0.85) < 1e-9 && Math.abs(s.tiers[2] - s.tiers[1] * 0.85) < 1e-9);
  const parts = sc.shed.parts.length;
  sc.destroyDecor(base, 2);
  assert.equal(sc.decor.item(base), null);
  assert.ok(sc.shed.parts.length > parts, "комья и пыль");
});

test("на окне: декорация едет с окном; кромку закрыли — не видна; окно закрыли — падает на землю", () => {
  const win = { id: 7, pid: 1, frame: { x: 400, y: 500, w: 600, h: 300 } };
  const sc = sceneWith([win]);
  const id = sc.addTree(1500);
  sc.beginDrag(id, { x: 1500, y: sc.decor.item(id).y - 20 });
  sc.dragDecor({ x: 700, y: 460 }, 1);
  sc.endDrag(1);
  let t = step(sc, 1, 1);
  const d = sc.decor.item(id);
  assert.deepEqual(d.anchor, { window: 7 }, "упала на кромку окна");
  assert.ok(Math.abs(d.y - (sc.surfaceTop({ window: 7 }, d.x) + 1)) < 1e-6);
  sc.updateSurfaces({ windows: [{ ...win, frame: { ...win.frame, x: 500 } }], taskbar: null, settings, rules, now: 2 });
  t = step(sc, 0.1, t);
  assert.ok(Math.abs(d.x - 800) < 1e-6, "уехала вместе с окном");
  const cover = { id: 8, pid: 1, frame: { x: 700, y: 300, w: 300, h: 400 } };
  sc.updateSurfaces({ windows: [cover, { ...win, frame: { ...win.frame, x: 500 } }], taskbar: null, settings, rules, now: 3 });
  t = step(sc, 0.1, t);
  assert.equal(d.hidden, true);
  assert.ok(!sc.decorHitRects.some((h) => h.id === id), "закрытая мышь не ловит");
  sc.updateSurfaces({ windows: [], taskbar: null, settings, rules, now: 4 });
  t = step(sc, 2, t);
  assert.equal(d.anchor, "ground");
  assert.equal(d.hidden, false);
  assert.ok(Math.abs(d.y - (sc.surfaceTop("ground", d.x) + 1)) < 1e-6);
});

test("катание: след на земле, ком растёт не больше ballMaxRadius; поднятый выше — не растёт и падает", () => {
  const sc = sceneWith();
  const id = sc.addBall(100);
  sc.beginDrag(id, { x: 100, y: sc.decor.item(id).y });
  for (let x = 103; x <= 1600; x += 3) sc.dragDecor({ x, y: sc.decor.item(id).y }, 1);
  const b = sc.decor.item(id);
  assert.equal(b.tiers[0], C.ballMaxRadius);
  assert.ok(sc.decor.trail.length > 50);
  sc.dragDecor({ x: 1600, y: 300 }, 1);
  assert.equal(b.anchor, null);
  assert.equal(b.tiers[0], C.ballMaxRadius);
  sc.endDrag(1);
  step(sc, 2, 1);
  assert.equal(b.anchor, "ground");
  step(sc, C.trailSeconds + 1, 3);
  assert.equal(sc.decor.trail.length, 0, "след гаснет");
});

test("«Убрать декорации»: тают за decorMeltSeconds, сугробы расчищаются, след убран", () => {
  const sc = sceneWith();
  sc.addBall(); sc.addTree();
  sc.removeAllDecor(10);
  assert.ok(sc.isClearing);
  assert.equal(sc.decor.snowmanCount + sc.decor.treeCount, 0);
  assert.equal(sc.decor.items.length, 2, "ещё тают");
  step(sc, C.decorMeltSeconds + 0.1, 10);
  assert.equal(sc.decor.items.length, 0);
});

test("мышь: рамки не меньше minHitSize; полоса Alt-клика — от низа до верха сугроба − 8, не ниже altStripMin", () => {
  const sc = sceneWith();
  sc.addBall(500);
  const [h] = sc.decorHitRects;
  assert.ok(h.rect.w >= C.minHitSize && h.rect.h >= C.minHitSize);
  const strip = sc.altClickStrip;
  assert.equal(strip.y + strip.h, 1080);
  assert.ok(strip.y <= 1080 - C.altStripMin);
  let top = 1080; for (let x = 0; x <= 1920; x += 16) top = Math.min(top, sc.surfaceTop("ground", x));
  assert.equal(strip.y, Math.min(1080 - C.altStripMin, top - 8));
});

test("Windows: полоса Alt-клика кончается у панели задач и не накрывает окна", () => {
  const win = { id: 3, pid: 1, frame: { x: 200, y: 700, w: 600, h: 330 } };
  const sc = new WinterScene({ key: "1", w: 1920, h: 1080 }, 9);
  sc.updateSurfaces({ windows: [win], taskbar: { frame: { x: 0, y: 1032, w: 1920, h: 48 }, edge: "bottom", autohide: false, centered: true },
    settings: S.defaultWinterSettings(), rules: { noDriftApps: new Set(), showInCapture: false }, now: 0 });
  sc.advanceGrowth(600, 3);
  const strip = sc.altClickStrip;
  assert.equal(strip.y + strip.h, 1032, "до верха панели задач");
  const y = strip.y + 4;
  assert.equal(sc.inAltClickStrip({ x: 1500, y }), true);
  assert.equal(sc.inAltClickStrip({ x: 500, y }), false, "на окне — клик окну");
  assert.equal(sc.inAltClickStrip({ x: 1500, y: 1060 }), false, "на панели задач — клик панели");
});

test("сохранение: декорации — на землю после перезапуска; мусор отброшен", () => {
  const win = { id: 7, pid: 1, frame: { x: 400, y: 500, w: 600, h: 300 } };
  const sc = sceneWith([win]);
  const a = sc.addBall(300); sc.decor.item(a).tiers = [18, 13, 9];
  sc.addTree(1500);
  const saved = sc.saved;
  assert.equal(saved.decor.length, 2);
  assert.deepEqual(Object.keys(saved.decor[0]).sort(), ["kind", "onDock", "scale", "seed", "tiers", "x"]);
  const disk = normalizeScene({ displays: { 1: saved } });
  const sc2 = new WinterScene({ key: "1", w: 1920, h: 1080 }, 9);
  sc2.restore(disk.displays[1]);
  sc2.updateSurfaces({ windows: [], taskbar: null, settings, rules, now: 0 });
  sc2.stepDecor(0, 0);
  assert.equal(sc2.decor.items.length, 2);
  assert.deepEqual(sc2.decor.items[0].tiers, [18, 13, 9]);
  for (const d of sc2.decor.items) assert.equal(d.anchor, "ground");
  assert.deepEqual(normalizeDecor([{ kind: "snowman", tiers: [99, -1, "x", 5], x: 1e9, seed: -3, scale: 9 }, { kind: "snowman", tiers: [] }, { kind: "bomb" }, null]),
    [{ kind: "snowman", tiers: [23, 1, 6], scale: 2, x: 100000, onDock: false, seed: 1 }]);
  assert.equal(normalizeDecor(Array.from({ length: 40 }, () => ({ kind: "tree", x: 1 }))).length, 13);
});

test("строка помощника про Alt; меню без декораций на выключенной зиме", () => {
  assert.equal(parseAltLine('{"alt":1}'), true);
  assert.equal(parseAltLine('{"alt":0}'), false);
  assert.equal(parseAltLine('{"w":[]}'), null);
  assert.equal(parseAltLine("мусор"), null);
  const off = winterMenu({ state: "off" }, { ...settings, enabled: false }, { decor: { canTree: true, canSnowman: true, has: true } });
  assert.ok(!off[0].submenu.some((i) => i.label === "Слепить снеговика"));
});
