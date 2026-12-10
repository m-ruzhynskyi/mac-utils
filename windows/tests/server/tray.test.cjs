"use strict";
// Трей — ядро Share (tray.js): сбой группы не ломает меню, «Выйти» есть всегда.
const test = require("node:test");
const assert = require("node:assert/strict");
const T = require("../../tray");

test("группы через черту; пустые и упавшие выпадают; лишние черты по краям убираются", () => {
  const errors = [];
  const menu = T.buildTemplate([
    () => [{ label: "A" }],
    () => { throw new Error("сбой"); },
    () => [],
    () => [{ type: "separator" }, { label: "B" }, { type: "separator" }],
  ], () => [{ label: "Выйти" }], { onError: (n) => errors.push(n) });
  assert.deepEqual(menu.map((i) => i.label || i.type), ["A", "separator", "B", "separator", "Выйти"]);
  assert.deepEqual(errors, ["группа 2"]);
});

test("упала последняя группа (экран, выход) — запасной «Выйти»", () => {
  let quit = 0;
  const menu = T.buildTemplate([() => [{ label: "A" }]], () => { throw new Error("x"); }, { fallbackQuit: () => quit++ });
  assert.equal(menu.at(-1).label, "Выйти из Mac Utils Share");
  menu.at(-1).click();
  assert.equal(quit, 1);
});

test("значок: меню пересобирается, подсказки без звука, ошибка в журнал один раз", () => {
  const made = [], logs = [];
  let n = 0;
  const electron = { Tray: class { constructor() { made.push(this); } setToolTip(t) { this.tip = t; } on(e, f) { this.click = f; } setContextMenu(m) { this.menu = m; }
    displayBalloon(b) { this.balloon = b; } destroy() { this.destroyed = true; } }, Menu: { buildFromTemplate: (t) => t }, nativeImage: { createEmpty: () => ({}) } };
  const tray = T.createTray(electron, { log: (l) => logs.push(l), sections: [() => { if (n++ > 0) throw new Error("boom"); return [{ label: "A" }]; }], core: () => [{ label: "Выйти" }] });
  assert.equal(made[0].tip, "Mac Utils Share");
  assert.deepEqual(made[0].menu.map((i) => i.label || i.type), ["A", "separator", "Выйти"]);
  tray.refresh(); tray.refresh();
  assert.deepEqual(made[0].menu.map((i) => i.label), ["Выйти"]);
  assert.equal(logs.length, 1);
  tray.notify("Заголовок", "Текст");
  assert.deepEqual(made[0].balloon, { title: "Заголовок", content: "Текст", iconType: "info", noSound: true });
  tray.destroy();
  assert.ok(made[0].destroyed);
});
