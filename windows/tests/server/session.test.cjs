"use strict";
// Сеанс Windows (server/session.js): строки mu-audio.exe session → сеанс; наблюдатель перезапускается; без помощника — SESSIONNAME.
const test = require("node:test");
const assert = require("node:assert/strict");
const { EventEmitter } = require("events");
const S = require("../../server/session");

const line = (d) => JSON.stringify({ sid: 2, proto: 2, state: 0, locked: 0, w: 2560, h: 1600, rdpclip: 1, client: "MACBOOKAIR", addr: "100.64.0.7", ...d });

test("разбор: RDP активен, заблокирован, отключён; консоль; мусор — null", () => {
  assert.deepEqual(S.parseLine(line({})), { kind: "rdp", state: "active", client: "MACBOOKAIR", address: "100.64.0.7", width: 2560, height: 1600, rdpClipboard: true });
  assert.equal(S.parseLine(line({ locked: 1 })).state, "locked");
  assert.equal(S.parseLine(line({ state: 4 })).state, "disconnected");
  assert.equal(S.parseLine(line({ state: 6 })).state, "unknown", "WTSDown и прочее — неизвестно");
  assert.equal(S.parseLine(line({ rdpclip: 0 })).rdpClipboard, false);
  const c = S.parseLine(line({ proto: 0, client: "X", addr: "1.2.3.4" }));
  assert.deepEqual(c, { kind: "console", state: "active", client: "", address: "", width: null, height: null, rdpClipboard: false }, "у консоли нет клиента");
  assert.equal(S.parseLine(line({ addr: "fe80::1" })).address, "", "только IPv4");
  assert.equal(S.parseLine(line({ client: "A\u0000B\u0007C" })).client, "ABC", "управляющие символы — вон");
  for (const bad of ["", "не json", "{}", '{"proto":"2","state":0}', "null", "[]"]) assert.equal(S.parseLine(bad), null, bad);
});

test("без помощника: SESSIONNAME — RDP или консоль, состояние неизвестно; строки для трея без имени клиента", () => {
  assert.equal(S.fromEnvironment({ SESSIONNAME: "RDP-Tcp#3" }).kind, "rdp");
  assert.equal(S.fromEnvironment({ SESSIONNAME: "Console" }).kind, "console");
  assert.equal(S.fromEnvironment({}).state, "unknown");
  assert.equal(S.describe(S.parseLine(line({}))), "Сеанс RDP · 2560×1600");
  assert.equal(S.describe(S.parseLine(line({ state: 4 }))), "Сеанс RDP отключён");
  assert.equal(S.describe(S.parseLine(line({ locked: 1 }))), "Сеанс RDP заблокирован");
  assert.equal(S.describe(S.parseLine(line({ proto: 0 }))), "Консоль");
  assert.equal(S.describe(null), "Сеанс: неизвестно");
  assert.ok(!/MACBOOKAIR|100\.64/.test(S.describe(S.parseLine(line({})))));
});

function fakeSpawn() {
  const kids = [];
  const spawn = (file, args) => {
    const c = Object.assign(new EventEmitter(), { stdout: new EventEmitter(), stdin: { end() { c.ended = true; } }, kill() { c.killed = true; }, args });
    kids.push(c); return c;
  };
  return { spawn, kids };
}

test("наблюдатель: смена — onChange один раз (повтор и куски строки не дёргают); помощник упал — перезапуск с паузой", () => {
  const { spawn, kids } = fakeSpawn();
  const seen = [], timers = [];
  const w = S.watchSession(spawn, (s) => seen.push(s.state), { helper: "mu-audio.exe", exists: () => true, log: () => {},
    timers: { set: (fn, ms) => { timers.push([fn, ms]); return timers.length; }, clear: () => {} } });
  assert.deepEqual(kids[0].args, ["session"]);
  const half = line({});
  kids[0].stdout.emit("data", Buffer.from(half.slice(0, 10)));
  kids[0].stdout.emit("data", Buffer.from(half.slice(10) + "\n" + half + "\n"));
  kids[0].stdout.emit("data", Buffer.from(line({ state: 4 }) + "\n"));
  assert.deepEqual(seen, ["active", "disconnected"]);
  kids[0].emit("exit", 1);
  assert.equal(timers.length, 1);
  assert.equal(timers[0][1], S.RESTART_MS[0]);
  timers[0][0]();
  assert.equal(kids.length, 2, "перезапущен");
  kids[1].emit("exit", 1);
  assert.equal(timers[1][1], S.RESTART_MS[1], "вторая пауза длиннее");
  assert.equal(w.current.state, "disconnected");
  w.stop();
  assert.ok(kids[1].ended, "stdin закрыт — помощник выходит сам");
});

test("наблюдатель без помощника — один раз сеанс по SESSIONNAME", () => {
  const seen = [];
  const w = S.watchSession(() => { throw new Error("не должен запускаться"); }, (s) => seen.push(s), { helper: "нет.exe", exists: () => false, env: { SESSIONNAME: "RDP-Tcp#1" } });
  assert.equal(seen.length, 1);
  assert.equal(w.current.kind, "rdp");
  w.stop();
});

test("счёт падений сбрасывает только помощник, проживший минуту: строка и сразу падение — паузы растут", () => {
  const { spawn, kids } = fakeSpawn();
  const waits = [];
  let now = 0, run = null;
  const w = S.watchSession(spawn, () => {}, { helper: "mu-audio.exe", exists: () => true, now: () => now,
    timers: { set: (fn, ms) => { waits.push(ms); run = fn; return waits.length; }, clear: () => {} } });
  for (let i = 0; i < 3; i++) { kids.at(-1).stdout.emit("data", Buffer.from(line({ state: i % 2 ? 4 : 0 }) + "\n")); kids.at(-1).emit("exit", 1); run(); }
  assert.deepEqual(waits, S.RESTART_MS, "2 → 10 → 60 с, хотя каждый успел напечатать строку");
  now += S.STABLE_MS;
  kids.at(-1).emit("exit", 1);
  assert.equal(waits.at(-1), S.RESTART_MS[0], "проработал минуту — снова короткая пауза");
  w.stop();
});
