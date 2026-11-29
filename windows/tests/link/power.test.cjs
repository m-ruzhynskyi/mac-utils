"use strict";
// ДБЖ на ПК (MOON-7, docs/mu-link-protocol.md §6.3): разбор NUT / ViewPower / Windows, выбор одного источника, автовыключение
// по времени на батарее, отмена при возвращении света, ViewPower запущен → своё автовыключение выключено, команда Mac.
const test = require("node:test");
const assert = require("node:assert/strict");
const W = require("../../link/power");
const { PowerMonitor } = require("../../link/power-monitor");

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

test("автовыключение: по умолчанию вкл, 3 мин на батарее → окно 60 с → выключение; отсчёт в power", () => {
  const g = new W.PowerGuard();
  assert.deepEqual(g.settings, { auto: true, thresholdMin: 3 });
  assert.equal(g.observe(S("ac"), 0), null);
  assert.equal(g.observe(S("battery"), 1000), null);
  assert.deepEqual(g.power(31000), { source: "battery", percent: null, minutesLeft: null, via: "nut", shutdownBy: "share", onBatterySec: 30, shutdownInSec: 150 });
  assert.equal(g.observe(S("battery"), 1000 + 179000), null, "ещё 1 с");
  assert.equal(g.observe(S("battery"), 1000 + 180000), "open");
  assert.equal(g.power(181000).shuttingDown, true);
  assert.equal(g.windowLeft(181000 + 13000), 47);
  assert.ok(!g.due(181000 + 59000));
  assert.ok(g.due(181000 + 60000));
});

test("свет вернулся — отсчёт и окно автовыключения отменяются; «Отменить» — до следующей пропажи", () => {
  const g = new W.PowerGuard({ thresholdMin: 1 });
  g.observe(S("battery"), 0);
  assert.equal(g.observe(S("battery"), 60000), "open");
  assert.equal(g.observe(S("ac"), 70000), "close");
  assert.equal(g.power(70000).shuttingDown, undefined);
  assert.equal(g.power(70000).shutdownInSec, undefined);
  g.observe(S("battery"), 80000);
  assert.equal(g.observe(S("battery"), 140000), "open", "новая пропажа — новый отсчёт с нуля");
  g.cancel();
  assert.equal(g.observe(S("battery"), 300000), null, "отменили на ПК — не повторять в эту пропажу");
  assert.equal(g.power(300000).shutdownInSec, undefined);
  g.observe(S("ac"), 310000);
  g.observe(S("battery"), 320000);
  assert.equal(g.observe(S("battery"), 380000), "open");
});

test("низкий заряд — окно сразу; ViewPower запущен — своё автовыключение выключено; выключено настройкой — off", () => {
  const g = new W.PowerGuard();
  g.observe(S("battery"), 0);
  assert.equal(g.observe(S("battery", { low: true }), 5000), "open");
  const vp = new W.PowerGuard();
  vp.observe({ ...S("battery"), via: "viewpower" }, 0);
  assert.equal(vp.observe({ ...S("battery", { low: true }), via: "viewpower" }, 600000), null, "выключает ViewPower");
  assert.equal(vp.power(600000).shutdownBy, "viewpower");
  assert.equal(vp.power(600000).shutdownInSec, undefined, "настройки ViewPower не читаем — отсчёта нет");
  const off = new W.PowerGuard({ auto: false });
  off.observe(S("battery"), 0);
  assert.equal(off.observe(S("battery"), 600000), null);
  assert.equal(off.power(600000).shutdownBy, "off");
});

test("команда Mac: окно 60 с, свет его не отменяет; повтор во время окна — то же окно", () => {
  const g = new W.PowerGuard();
  g.observe(S("ac"), 0);
  assert.equal(g.request("MacBook Air", 1000), "open");
  assert.equal(g.observe(S("ac"), 2000), null, "по команде — не отменяется светом");
  assert.equal(g.request("MacBook Air", 3000), null);
  assert.equal(g.windowLeft(3000), 58);
  assert.ok(g.due(61000));
});

test("ДБЖ не найден — power как в первой версии; строка трея", () => {
  assert.deepEqual(new W.PowerGuard().power(0), { source: "unknown", percent: null, minutesLeft: null });
  assert.equal(W.describePower({ source: "unknown", percent: null, minutesLeft: null }), "ДБЖ: не найден");
  assert.equal(W.describePower({ source: "ac", via: "viewpower", shutdownBy: "viewpower" }), "ДБЖ: от сети · ViewPower");
  assert.equal(W.describePower({ source: "battery", via: "nut", onBatterySec: 75, shutdownBy: "share", shutdownInSec: 105 }),
    "ДБЖ: на батарее 1:15 · выключение через 1:45");
  assert.equal(W.describePower({ source: "battery", via: "viewpower", onBatterySec: 75, shutdownBy: "viewpower" }),
    "ДБЖ: на батарее 1:15 · выключит ViewPower");
});

test("монитор: status Mac сразу при смене и раз в 10 с на батарее; окно; выключение один раз; отмена с ПК", async () => {
  let now = 0;
  let sample = S("ac");
  const events = [];
  const mon = new PowerMonitor({ now: () => now, read: async () => sample, shutdown: async () => { events.push("shutdown"); return null; },
    pushStatus: () => events.push("status"), openWindow: (v) => events.push(`open ${v.left}`), closeWindow: () => events.push("close"),
    windowState: () => {} });
  await mon.poll();
  events.length = 0;
  sample = S("battery");
  now = 1000; await mon.poll();
  assert.deepEqual(events, ["status"], "пропал свет — status сразу");
  now = 5000; mon.step();
  assert.deepEqual(events, ["status"], "внутри 10 с — без лишних кадров");
  now = 11000; mon.step();
  assert.deepEqual(events, ["status", "status"]);
  events.length = 0;
  now = 181000; mon.step();
  assert.deepEqual(events, ["open 60", "status"]);
  events.length = 0;
  mon.cancel();
  assert.deepEqual(events, ["close", "status"]);
  events.length = 0;
  assert.equal(await mon.requestFromMac("MacBook Air"), null);
  assert.equal(events[0], "open 60");
  now = 181000 + 60000; mon.step();
  await new Promise((r) => setImmediate(r));
  assert.ok(events.includes("shutdown"));
  now += 5000; mon.step();
  assert.equal(events.filter((e) => e === "shutdown").length, 1, "выключение — один раз");
  assert.equal(mon.power().shuttingDown, true);
});

test("настройки: порог только 1/3/5 мин, сохраняются", () => {
  const fs = require("fs");
  const os = require("os");
  const path = require("path");
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "mu-power-")), "power.json");
  const mon = new PowerMonitor({ file, read: async () => S("ac") });
  mon.setSettings({ thresholdMin: 7 });
  assert.equal(mon.settings.thresholdMin, 3);
  mon.setSettings({ thresholdMin: 5, auto: false });
  assert.deepEqual(new PowerMonitor({ file }).settings, { auto: false, thresholdMin: 5 });
});

test("ревью #234: после «Отменить» Mac видит «никто не выключит»; низкий заряд — окно всё равно, один раз", () => {
  const g = new W.PowerGuard({ thresholdMin: 1 });
  g.observe(S("battery"), 0);
  assert.equal(g.observe(S("battery"), 60000), "open");
  g.cancel();
  assert.equal(g.power(61000).shutdownBy, "off", "отменили на ПК — до конца пропажи никто не выключит");
  assert.equal(g.power(61000).shutdownInSec, undefined);
  assert.equal(g.observe(S("battery", { low: true }), 90000), "open", "батарея садится — окно даже после «Отменить»");
  g.cancel();
  assert.equal(g.observe(S("battery", { low: true }), 95000), null, "один раз");
  g.observe(S("ac"), 100000);
  assert.equal(g.power(100000).shutdownBy, "share", "свет вернулся — снова как в настройке");
});

test("ревью #234: признак ViewPower держится 3 опроса — сбой tasklist не включает второе выключение", () => {
  const g = new W.PowerGuard({ thresholdMin: 1 });
  const vp = { ...S("battery"), via: "viewpower" };
  g.observe(vp, 0, { poll: true });
  assert.equal(g.observe(S("battery"), 61000, { poll: true }), null, "один опрос без ViewPower — всё ещё ViewPower");
  assert.equal(g.observe(S("battery"), 62000), null, "секундный шаг промахом не считается");
  assert.equal(g.power(62000).shutdownBy, "viewpower");
  g.observe(S("battery"), 66000, { poll: true });
  assert.equal(g.observe(S("battery"), 71000, { poll: true }), "open", "три опроса подряд без ViewPower — выключает Share");
});

test("ревью #234: shutdown.exe не сработал — «выключается» снимается, автоматически не повторяется", async () => {
  let now = 0;
  const mon = new PowerMonitor({ now: () => now, read: async () => S("battery", { low: true }), shutdown: async () => "access denied",
    pushStatus: () => {}, openWindow: () => {}, closeWindow: () => {}, windowState: () => {} });
  await mon.poll();
  now = 60000; mon.step();
  await new Promise((r) => setImmediate(r));
  assert.equal(mon.power().shuttingDown, undefined);
  now = 70000; mon.step();
  assert.equal(mon.guard.window, null, "повторно само не открывается");
});

test("журнал ПК 29.11: «power: unknown, источник viewpower» — ни окна, ни выключения, ни остановки; в журнале кто выключит после показания", async () => {
  let now = 0;
  const events = [], logs = [];
  const mon = new PowerMonitor({ now: () => now, read: async () => S("unknown", { via: "viewpower" }), log: (l) => logs.push(l),
    shutdown: async () => { events.push("shutdown"); return null; }, pushStatus: () => {}, openWindow: () => events.push("open"),
    closeWindow: () => events.push("close"), windowState: () => {} });
  for (let i = 0; i < 30; i++) { now += 60000; await mon.poll(); mon.step(); }
  assert.deepEqual(events, [], "unknown — ни окна, ни shutdown.exe");
  assert.equal(mon.power().shuttingDown, undefined);
  assert.equal(logs.length, 1);
  assert.equal(logs[0], "power: unknown, источник viewpower, при пропаже света выключит ViewPower");
  const src = require("fs").readFileSync(require("path").join(__dirname, "../../link/power-monitor.js"), "utf8")
    + require("fs").readFileSync(require("path").join(__dirname, "../../link/power.js"), "utf8");
  assert.ok(!/app\.(quit|exit)|process\.exit/.test(src), "модуль питания Share не завершает");
});
