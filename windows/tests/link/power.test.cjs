"use strict";
// ДБЖ на ПК (MOON-7, docs/mu-link-protocol.md §6.3): разбор NUT / ViewPower / Windows, выбор одного источника, автовыключение
// по времени на батарее, отмена при возвращении света, ViewPower запущен → своё автовыключение выключено, команда Mac.
const test = require("node:test");
const { systemTool } = require("../../link/system-tool");
const assert = require("node:assert/strict");
const W = require("../../link/power");
const { PowerMonitor, UpsSearch, SEARCH_MS, pollDelay, POLL_AC_MS, POLL_BATTERY_MS, POLL_NONE_MS } = require("../../link/power-monitor");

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

test("ДБЖ сам ПК не выключает: shutdown.exe — только в ручных командах с Mac (power-control.js, §6.8), без автовыключения", () => {
  const fs = require("fs"), path = require("path");
  const dir = path.join(__dirname, "../../link");
  for (const f of fs.readdirSync(dir).filter((f) => /\.(js|html)$/.test(f))) {
    const src = fs.readFileSync(path.join(dir, f), "utf8").replace(/\/\/.*$/gm, "");
    assert.ok(!/Выключение через|requestShutdown|shutdownWindows|thresholdMin|power\.json/.test(src), f);
    if (f !== "power-control.js") assert.ok(!/shutdown\.exe/.test(src), `${f}: shutdown.exe — только в power-control.js`);
  }
  for (const f of ["power.js", "power-monitor.js"]) {
    assert.ok(!/power-control/.test(fs.readFileSync(path.join(dir, f), "utf8").replace(/\/\/.*$/gm, "")), `${f}: ДБЖ не вызывает выключение`);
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

test("поиск ДБЖ без Mac: ViewPower без ДБЖ и сбой чтения — не нашёлся, ищем дальше; ответил — found один раз, больше не читаем", async () => {
  let wanted = true, reads = 0, found = 0;
  const answers = [S("unknown"), S("unknown", { via: "viewpower" }), new Error("нет powershell"), S("battery", { via: "nut" })];
  const s = new UpsSearch({ delays: [0], wanted: () => wanted, found: () => { found++; wanted = false; },
    read: async () => { const a = answers[reads++]; if (a instanceof Error) throw a; return a; } });
  s.start();
  await new Promise((r) => setTimeout(r, 60));
  assert.deepEqual([reads, found], [4, 1]);
  await s.look();
  assert.equal(reads, 4);
  assert.equal(s.timer, null, "таймера не осталось");
});

test("поиск ДБЖ: found() бросил — ошибка в журнале, наружу не выходит, следующая попытка по расписанию", async () => {
  let wanted = true, tries = 0;
  const lines = [];
  const s = new UpsSearch({ delays: [0], log: (l) => lines.push(l), wanted: () => wanted, read: async () => S("ac", { via: "nut" }),
    found: () => { if (++tries === 1) throw new Error("диск полон"); wanted = false; } });
  await s.look();
  assert.equal(tries, 1);
  assert.ok(lines.some((l) => /не включён: диск полон/.test(l)), lines.join(" | "));
  assert.notEqual(s.timer, null, "следующая попытка запланирована");
  await new Promise((r) => setTimeout(r, 30));
  assert.deepEqual([tries, s.timer], [2, null], "со второй попытки включился, поиск окончен");
});

test("поиск ДБЖ: не нужен — ни одного чтения; человек решил, пока читали, или MU Station вышел — ничего не включаем", async () => {
  let reads = 0, found = 0, wanted = false, release;
  const make = () => new UpsSearch({ delays: [0], wanted: () => wanted, found: () => found++, read: () => { reads++; return new Promise((r) => { release = r; }); } });
  let s = make();
  s.start(); await s.look();
  assert.deepEqual([reads, s.timer], [0, null]);
  wanted = true;
  let done = s.look(); s.look(); // второй вызов во время чтения — без второго чтения
  wanted = false; release(S("ac")); await done;
  assert.deepEqual([reads, found, s.timer], [1, 0, null]);
  wanted = true; s = make();
  done = s.look(); s.stop(); release(S("ac")); await done;
  assert.deepEqual([reads, found, s.timer], [2, 0, null]);
  assert.deepEqual(SEARCH_MS, [5000, 300000, 3600000], "запуск, через 5 мин, дальше раз в час");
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

// MARK: ViewPower — данные монитора (reqMonitorData). line.json — живой ответ (сокращён), battery.json — синтетика.

const fs = require("node:fs");
const path = require("node:path");
const http = require("node:http");
const vpFixture = (name) => JSON.parse(fs.readFileSync(path.join(__dirname, "..", "fixtures", "viewpower", `${name}.json`), "utf8"));
const vpAt = (name, patch = {}) => {
  const d = vpFixture(name);
  Object.assign(d.workInfo, patch);
  return d;
};
const VP_NOW = vpFixture("line").workInfo.currentTime.time;

test("ViewPower: Line mode — от сети; Battery mode — батарея, заряд и минуты", () => {
  assert.deepEqual(W.parseViewPower(JSON.stringify(vpFixture("line")), VP_NOW), { source: "ac", low: false, percent: 100, minutesLeft: null },
    "на сети batteryRemainTime 0 — это не «осталось 0 мин»");
  assert.deepEqual(W.parseViewPower(vpFixture("battery"), VP_NOW), { source: "battery", low: false, percent: 80, minutesLeft: 25 });
  for (const mode of ["ECO mode", "Bypass mode", "LINE MODE"]) assert.equal(W.parseViewPower(vpAt("line", { workMode: mode }), VP_NOW).source, "ac", mode);
});

test("ViewPower: тест батареи, Standby, Fault, нет связи, незнакомое — неизвестно (ни пропажи, ни возвращения)", () => {
  for (const mode of ["Battery test mode", "Battery Test", "Standby mode", "Fault mode", "Shutdown mode", "No connection", "----", "", "Режим X"]) {
    assert.deepEqual(W.parseViewPower(vpAt("battery", { workMode: mode }), VP_NOW), { source: "unknown", low: false, percent: null, minutesLeft: null }, mode);
  }
});

test("ViewPower: батарея садится — предупреждение ДБЖ или заряд ≤ 20 %; на сети — никогда", () => {
  assert.equal(W.parseViewPower(vpAt("battery", { batteryCapacity: 20 }), VP_NOW).low, true);
  assert.equal(W.parseViewPower(vpAt("battery", { batteryCapacity: 21 }), VP_NOW).low, false);
  assert.equal(W.parseViewPower(vpAt("battery", { warnings: ["Battery low"] }), VP_NOW).low, true);
  assert.equal(W.parseViewPower(vpAt("battery", { warnings: ["[warning.lowBattery]"] }), VP_NOW).low, true);
  assert.equal(W.parseViewPower(vpAt("battery", { warnings: ["Overload"] }), VP_NOW).low, false);
  assert.equal(W.parseViewPower(vpAt("line", { batteryCapacity: 10, warnings: ["Battery low"] }), VP_NOW).low, false);
});

test("ViewPower: заряда нет или чушь — null, а не 0 %; минуты вне разумного — null", () => {
  for (const v of [null, "", "----", -1, 101]) assert.equal(W.parseViewPower(vpAt("battery", { batteryCapacity: v }), VP_NOW).percent, null, String(v));
  assert.equal(W.parseViewPower(vpAt("battery", { batteryCapacity: "64" }), VP_NOW).percent, 64);
  for (const v of [null, 0, -5, 99999, "----"]) assert.equal(W.parseViewPower(vpAt("battery", { batteryRemainTime: v }), VP_NOW).minutesLeft, null, String(v));
});

test("ViewPower: устаревшие данные (часы монитора отстали > 60 с) — неизвестно", () => {
  assert.equal(W.parseViewPower(vpFixture("battery"), VP_NOW + W.VIEWPOWER_STALE_MS + 1).source, "unknown");
  assert.equal(W.parseViewPower(vpFixture("battery"), VP_NOW + 30000).source, "battery");
  const noClock = vpFixture("battery");
  delete noClock.workInfo.currentTime;
  assert.equal(W.parseViewPower(noClock, VP_NOW).source, "battery", "нет часов — верим режиму");
});

test("ViewPower: не JSON, «nologin» (пароль), без workInfo — null", () => {
  for (const t of ["nologin", "<html>login</html>", "", "null", "{}", '{"workInfo":"x"}']) assert.equal(W.parseViewPower(t, VP_NOW), null, t);
});

test("один источник: ViewPower — состояние из монитора; монитор не ответил — из Windows; найден, но молчит — неизвестно", () => {
  const vp = { source: "battery", low: false, percent: 80, minutesLeft: 25 };
  const win = { source: "ac", low: false, percent: 100, minutesLeft: null };
  const unknown = { source: "unknown", low: false, percent: null, minutesLeft: null };
  assert.deepEqual(W.pickSource({ viewpower: true, vp, windows: win }), { via: "viewpower", ...vp });
  assert.deepEqual(W.pickSource({ vp }), { via: "viewpower", ...vp }, "ответ монитора — уже признак ViewPower");
  assert.deepEqual(W.pickSource({ viewpower: true, vp: null, windows: win }), { via: "viewpower", ...win });
  assert.deepEqual(W.pickSource({ viewpower: true, vp: unknown, windows: win }), { via: "viewpower", ...win });
  assert.deepEqual(W.pickSource({ viewpower: true, vp: unknown }), { via: "viewpower", ...unknown });
});

/** Локальный сервер на свободном порту: handler(req, res). */
async function withServer(handler, fn) {
  const server = http.createServer(handler);
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  try { return await fn(server.address().port); } finally { server.closeAllConnections?.(); await new Promise((r) => server.close(r)); }
}

test("ViewPower по HTTP: GET reqMonitorData на петле, 200 JSON → показание", async () => {
  let seen;
  const r = await withServer((req, res) => { seen = req; res.writeHead(200, { "Content-Type": "text/html;charset=UTF-8" }); res.end(JSON.stringify(vpFixture("battery"))); },
    (port) => W.queryViewPower({ port, now: () => VP_NOW }));
  assert.deepEqual(r, { source: "battery", low: false, percent: 80, minutesLeft: 25 });
  assert.equal(seen.method, "GET", "только чтение");
  assert.ok(seen.url.startsWith(W.VIEWPOWER_PATH + "?"), seen.url);
});

test("ViewPower по HTTP: вход (302/401), 500, «nologin», чужое, обрыв, таймаут, нет службы — null без исключений", async () => {
  const cases = [
    (req, res) => { res.writeHead(302, { Location: "/ViewPower/login" }); res.end(); },
    (req, res) => { res.writeHead(401); res.end(); },
    (req, res) => { res.writeHead(500); res.end("x"); },
    (req, res) => { res.writeHead(200); res.end("nologin"); },
    (req, res) => { res.writeHead(200); res.end("<html></html>"); },
    (req, res) => { res.writeHead(200); res.write('{"workInfo":'); res.destroy(); },
  ];
  for (const h of cases) assert.equal(await withServer(h, (port) => W.queryViewPower({ port, now: () => VP_NOW })), null);
  const started = Date.now();
  assert.equal(await withServer(() => {}, (port) => W.queryViewPower({ port, timeout: 150 })), null, "молчит — таймаут");
  assert.ok(Date.now() - started < 2000);
  const closed = await withServer(() => {}, async (port) => port);
  assert.equal(await W.queryViewPower({ port: closed, timeout: 500 }), null, "порт закрыт");
});

test("ViewPower по HTTP: ответ больше 1 МБ — не монитор, null", async () => {
  const big = "x".repeat((1 << 20) + 10);
  assert.equal(await withServer((req, res) => { res.writeHead(200); res.end(big); }, (port) => W.queryViewPower({ port })), null);
});

test("readSample: ViewPower ответил — via viewpower и его состояние (Windows ДБЖ не видит)", async () => {
  const execFile = (file, args, opts, cb) => cb(null, file === systemTool("tasklist.exe") ? '"ViewPower.exe","5120","Services","0","88 000 K"' : '{"line":"Online","batteries":[],"portable":false}');
  const s = await W.readSample({ execFile, platform: "win32", readViewPower: async () => ({ source: "battery", low: false, percent: 80, minutesLeft: 25 }) });
  assert.deepEqual(s, { via: "viewpower", source: "battery", low: false, percent: 80, minutesLeft: 25 });
  const silent = await W.readSample({ execFile, platform: "win32", readViewPower: async () => null });
  assert.deepEqual(silent, { via: "viewpower", source: "unknown", low: false, percent: null, minutesLeft: null }, "как раньше: найден, состояние неизвестно");
  assert.deepEqual(await W.readSample({ platform: "darwin", readViewPower: async () => { throw new Error("не зовётся"); } }),
    { via: null, source: "unknown", low: false, percent: null, minutesLeft: null });
});

test("ревью #262: сбой монитора посреди пропажи (1–2 опроса «неизвестно») не обнуляет время на батарее", () => {
  const g = new W.PowerState();
  const vp = (source) => ({ via: "viewpower", source, low: false, percent: source === "battery" ? 80 : null, minutesLeft: null });
  g.observe(vp("battery"), 0, { poll: true });
  g.observe(vp("unknown"), 5000, { poll: true });
  g.observe(vp("unknown"), 10000, { poll: true });
  assert.equal(g.power(15000).source, "battery");
  assert.equal(g.power(15000).onBatterySec, 15, "отсчёт с начала пропажи");
  g.observe(vp("battery"), 20000, { poll: true });
  assert.equal(g.power(20000).onBatterySec, 20);
  // Третий подряд — уже правда «неизвестно».
  g.observe(vp("unknown"), 25000, { poll: true });
  g.observe(vp("unknown"), 30000, { poll: true });
  g.observe(vp("unknown"), 35000, { poll: true });
  assert.equal(g.power(35000).source, "unknown");
  // От сети «неизвестно» не держится.
  const h = new W.PowerState();
  h.observe(vp("ac"), 0, { poll: true });
  h.observe(vp("unknown"), 5000, { poll: true });
  assert.equal(h.power(5000).source, "unknown");
});
