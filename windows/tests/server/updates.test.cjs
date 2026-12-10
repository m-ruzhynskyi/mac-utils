"use strict";
// Тихие обновления (server/updates.js): когда ставить скачанное.
const test = require("node:test");
const assert = require("node:assert/strict");
const U = require("../../server/updates");

const at = (h, m = 0) => new Date(2026, 11, 10, h, m).getTime();
const rdpActive = { kind: "rdp", state: "active" }, rdpAway = { kind: "rdp", state: "disconnected" }, consoleActive = { kind: "console", state: "active" };

test("кто-то работает: эфир, активный RDP, консоль с вводом за 10 мин; неизвестный сеанс — тоже не трогаем", () => {
  assert.equal(U.busy({ session: rdpAway, broadcasting: true }), true);
  assert.equal(U.busy({ session: rdpActive, idleSec: 99999 }), true, "в активном RDP могут просто читать");
  assert.equal(U.busy({ session: rdpAway }), false);
  assert.equal(U.busy({ session: { kind: "rdp", state: "locked" } }), false);
  assert.equal(U.busy({ session: consoleActive, idleSec: 30 }), true);
  assert.equal(U.busy({ session: consoleActive, idleSec: 601 }), false);
  assert.equal(U.busy({ session: consoleActive, idleSec: null }), true);
  assert.equal(U.busy({ session: null }), true);
});

test("ночью: только 03:00–06:00 и когда никто не работает; без скачанного — никогда", () => {
  let now = at(3, 10);
  const p = new U.UpdatePlanner({ now: () => now });
  assert.equal(p.tick({ session: rdpAway }), false, "нечего ставить");
  p.setPending({ version: "1.3.40" });
  assert.equal(p.tick({ session: rdpActive }), false, "RDP активен");
  assert.equal(p.tick({ session: rdpAway, broadcasting: true }), false, "эфир");
  assert.equal(p.tick({ session: rdpAway }), true);
  now = at(12);
  assert.equal(p.tick({ session: rdpAway }), false, "днём — ждём ночи");
  now = at(6);
  assert.equal(p.tick({ session: rdpAway }), false, "06:00 — уже утро");
  assert.equal(p.line(), "Обновление 1.3.40 скачано — поставлю ночью (03:00–06:00)");
  assert.deepEqual(p.status(), { pending: "1.3.40", when: "night" });
});

test("в простое: 5 мин подряд никто не работает; вручную — никогда само", () => {
  let now = at(12);
  const p = new U.UpdatePlanner({ mode: "idle", now: () => now });
  p.setPending({ version: "1.3.40" });
  assert.equal(p.tick({ session: rdpActive }), false);
  now += 4 * 60_000;
  assert.equal(p.tick({ session: rdpAway }), false, "4 мин после ухода — рано");
  now += 61_000;
  assert.equal(p.tick({ session: rdpAway }), true);
  p.setMode("manual");
  now += 3600_000;
  assert.equal(p.tick({ session: rdpAway }), false);
  assert.match(p.line(), /ждёт «Обновить сейчас»/);
  p.setMode("потом");
  assert.equal(p.mode, "manual", "незнакомый режим не принимается");
  p.setPending(null);
  assert.equal(p.line(), null);
  assert.deepEqual(p.status(), { pending: null, when: "manual" });
});
