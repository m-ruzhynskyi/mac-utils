"use strict";
// ДБЖ на ПК (MOON-7, docs/mu-link-protocol.md §6.3): разбор NUT / ViewPower / Windows, выбор одного источника, автовыключение
// по времени на батарее, отмена при возвращении света, ViewPower запущен → своё автовыключение выключено, команда Mac.
const test = require("node:test");
const assert = require("node:assert/strict");
const W = require("../../link/power");
const { PowerMonitor, pollDelay, POLL_AC_MS, POLL_BATTERY_MS, POLL_NONE_MS } = require("../../link/power-monitor");

const nutOB = 'BEGIN LIST VAR ups\nVAR ups battery.charge "87"\nVAR ups battery.runtime "540"\nVAR ups ups.status "OB DISCHRG"\nEND LIST VAR ups\n';

test("NUT: OL/OB/LB, заряд и время; LIST UPS — первый ДБЖ", () => {
  assert.deepEqual(W.parseNut(nutOB), { source: "battery", low: false, percent: 87, minutesLeft: 9 });
  assert.deepEqual(W.parseNut('VAR ups ups.status "OB LB"'), { source: "battery", low: true, percent: null, minutesLeft: null });
  assert.equal(W.parseNut('VAR ups ups.status "OL CHRG"').source, "ac");
  assert.equal(W.parseNut("ERR UNKNOWN-UPS"), null);
  assert.equal(W.firstNutUps('BEGIN LIST UPS\nUPS prologix "Megatec"\nEND LIST UPS\n'), "prologix");
  assert.equal(W.firstNutUps("BEGIN LIST UPS\nEND LIST UPS\n"), null);
});

test("ViewPower — по процессу; настройки не читаются", () => {
  assert.ok(W.viewPowerInTasklist('"System","4","Services","0","144 K"\r\n"ViewPower.exe","5120","Services","0","88 000 K"'));
  assert.ok(!W.viewPowerInTasklist('"explorer.exe","1","Console","1","90 000 K"'));
});

test("батарея Windows: сеть/батарея, низкий заряд; ноутбук — не ДБЖ; нет батареи — null", () => {
  assert.deepEqual(W.parseWindowsBattery({ line: "Offline", batteries: [{ status: 1, charge: 64, runtime: 7 }], portable: false }),
    { source: "battery", low: false, percent: 64, minutesLeft: 7 });
  assert.deepEqual(W.parseWindowsBattery('{"line":"Online","batteries":{"status":2,"charge":100,"runtime":71582788},"portable":false}'),
    { source: "ac", low: false, percent: 100, minutesLeft: null });
  assert.equal(W.parseWindowsBattery({ line: "Offline", batteries: [{ status: 4, charge: 9, runtime: 2 }], portable: false }).low, true);
  assert.equal(W.parseWindowsBattery({ line: "Offline", batteries: [{ status: 1, charge: 50, runtime: 90 }], portable: true }), null);
  assert.equal(W.parseWindowsBattery({ line: "Online", batteries: [], portable: false }), null);
  assert.equal(W.parseWindowsBattery("не json"), null);
});

test("один источник: ViewPower → NUT → Windows", () => {
  const nut = { source: "battery", low: false, percent: 87, minutesLeft: 9 };
  const win = { source: "ac", low: false, percent: 100, minutesLeft: null };
  assert.equal(W.pickSource({ viewpower: true, nut, windows: win }).via, "viewpower");
  assert.equal(W.pickSource({ viewpower: true }).source, "unknown", "ViewPower держит USB, в Windows ДБЖ нет — источник известен, состояние нет");
  assert.equal(W.pickSource({ nut, windows: win }).via, "nut");
  assert.equal(W.pickSource({ windows: win }).via, "windows");
  assert.deepEqual(W.pickSource({}), { via: null, source: "unknown", low: false, percent: null, minutesLeft: null });
});

const S = (source, extra = {}) => ({ via: "nut", source, low: false, percent: null, minutesLeft: null, ...extra });
const tick = () => new Promise((r) => setImmediate(r));

test("состояние ДБЖ: только чтение — source/percent/minutesLeft/via/onBatterySec/low; полей выключения нет", () => {
  const g = new W.PowerState();
  assert.deepEqual(g.power(0), { source: "unknown", percent: null, minutesLeft: null }, "не найден — как в первой версии");
  g.observe(S("battery", { percent: 64, minutesLeft: 9 }), 1000);
  assert.deepEqual(g.power(31000), { source: "battery", percent: 64, minutesLeft: 9, via: "nut", onBatterySec: 30 });
  g.observe(S("battery", { low: true }), 40000);
  assert.equal(g.power(40000).low, true);
  g.observe(S("ac"), 50000);
  assert.deepEqual(g.power(50000), { source: "ac", percent: null, minutesLeft: null, via: "nut" });
  for (const p of [g.power(0), g.power(99999)]) for (const k of ["shutdownBy", "shutdownInSec", "shuttingDown"]) assert.ok(!(k in p), k);
});

test("ViewPower держит признак 3 опроса (сбой tasklist не сбивает источник)", () => {
  const g = new W.PowerState();
  g.observe(S("unknown", { via: "viewpower" }), 0, { poll: true });
  g.observe(S("ac", { via: "windows" }), 1, { poll: true });
  assert.equal(g.power(1).via, "viewpower");
  g.observe(S("ac", { via: "windows" }), 2, { poll: true });
  g.observe(S("ac", { via: "windows" }), 3, { poll: true });
  assert.equal(g.power(3).via, "windows");
});

test("строка трея: сеть / батарея с временем и зарядом / не найден — без «выключения»", () => {
  assert.equal(W.describePower({ source: "unknown", percent: null, minutesLeft: null }), "ДБЖ: не найден");
  assert.equal(W.describePower({ source: "ac", via: "viewpower" }), "ДБЖ: от сети · ViewPower");
  assert.equal(W.describePower({ source: "battery", via: "nut", onBatterySec: 75, percent: 64 }), "ДБЖ: на батарее 1:15 · 64 %");
  assert.equal(W.describePower({ source: "battery", via: "windows", onBatterySec: 5, low: true }), "ДБЖ: на батарее 0:05 · садится");
});

test("Share ПК не выключает: нет shutdown.exe, окна выключения, автовыключения и настройки в коде", () => {
  const fs = require("fs"), path = require("path");
  const dir = path.join(__dirname, "../../link");
  for (const f of fs.readdirSync(dir).filter((f) => /\.(js|html)$/.test(f))) {
    const src = fs.readFileSync(path.join(dir, f), "utf8").replace(/\/\/.*$/gm, "");
    assert.ok(!/shutdown\.exe|Выключение через|requestShutdown|shutdownWindows|thresholdMin|power\.json/.test(src), f);
  }
  assert.ok(!fs.existsSync(path.join(dir, "power.html")), "окна выключения нет");
  const P = require("../../link/protocol");
  assert.ok(!P.CAPS.includes("shutdown"));
});

test("опрос: ДБЖ не найден — раз в 5 мин; найден — 15 с; на батарее — 5 с", () => {
  assert.equal(POLL_NONE_MS, 300000);
  assert.equal(pollDelay(W.pickSource({})), POLL_NONE_MS);
  assert.equal(pollDelay(S("ac")), POLL_AC_MS);
  assert.equal(pollDelay(S("unknown", { via: "viewpower" })), POLL_AC_MS);
  assert.equal(pollDelay(S("battery")), POLL_BATTERY_MS);
});

test("друг без Mac: ни одного опроса (ни tasklist, ни powershell); связали Mac — опрос сразу; отвязали — снова тишина", async () => {
  let paired = false, reads = 0;
  const mon = new PowerMonitor({ read: async () => { reads++; return S("ac", { via: "viewpower" }); }, paired: () => paired });
  mon.start();
  try {
    await new Promise((r) => setTimeout(r, 30)); mon.step(); await tick();
    assert.equal(reads, 0, "без Mac — readSample не зовётся вовсе");
    assert.equal(mon.power().source, "unknown");
    paired = true;
    mon.wake(); await new Promise((r) => setTimeout(r, 10));
    assert.equal(reads, 1, "связали — опрос сразу");
    assert.equal(mon.power().via, "viewpower");
    paired = false;
    mon.wake(); mon.gen++; mon.schedule(0); await new Promise((r) => setTimeout(r, 10));
    assert.equal(reads, 1, "отвязали — не опрашиваем");
    assert.equal(mon.power().source, "unknown", "старое показание забыто");
  } finally { mon.stop(); }
});

test("status Mac: сразу при смене источника и раз в 10 с на батарее", async () => {
  let now = 0, sample = S("ac");
  const pushes = [];
  const mon = new PowerMonitor({ now: () => now, read: async () => sample, paired: () => true, pushStatus: () => pushes.push(now) });
  await mon.poll();
  pushes.length = 0;
  sample = S("battery"); now = 1000; await mon.poll();
  assert.deepEqual(pushes, [1000], "пропал свет — status сразу");
  now = 5000; mon.step();
  assert.deepEqual(pushes, [1000]);
  now = 11000; mon.step();
  assert.deepEqual(pushes, [1000, 11000]);
  const src = require("fs").readFileSync(require("path").join(__dirname, "../../link/power-monitor.js"), "utf8");
  assert.ok(!/app\.(quit|exit)|process\.exit/.test(src), "модуль питания Share не завершает");
});
