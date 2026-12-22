"use strict";
// «Как вы пользуетесь этим ПК?»: вопрос только у новой установки, три набора функций, «Режим сервера», обычный ПК без Mac.
// ui/ и server/ — настоящие; Electron, MU Link, «Удалённые подключения» и запуск программ — подставные.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs"), os = require("os"), path = require("path");
const { EventEmitter } = require("events");

const catalog = require("../../ui/catalog");
const view = require("../../ui/view");
const Ui = require("../../ui");
const Server = require("../../server");
const i18n = require("../../i18n");

const MAC = catalog.MAC_FEATURES;
const flush = () => new Promise((r) => setImmediate(() => setImmediate(r)));

function world(t, { dir = fs.mkdtempSync(path.join(os.tmpdir(), "setup-")), upgraded = false, paired = false } = {}) {
  i18n.setLang("ru");
  const w = { dir, runs: [], applied: 0, remote: [], ipc: new Map(), installs: [], rules: [], kids: [], opened: 0, pairs: 0 };
  class BrowserWindow extends EventEmitter {
    constructor() { super(); this.webContents = Object.assign(new EventEmitter(), { setWindowOpenHandler() {}, send() {} }); }
    loadFile() { return Promise.resolve(); } isDestroyed() { return !!this.gone; } destroy() { this.gone = true; } close() { this.gone = true; }
    isMinimized() { return false; } isVisible() { return true; } isFocused() { return true; } show() {} focus() {} setBackgroundColor() {}
  }
  BrowserWindow.getAllWindows = () => [];
  const electron = { app: { getPath: () => dir, isPackaged: false }, BrowserWindow, nativeTheme: { on() {}, shouldUseDarkColors: false }, shell: {}, screen: {},
    powerMonitor: { getSystemIdleTime: () => 0 },
    ipcMain: { handle: (n, f) => w.ipc.set(n, f), removeHandler() {}, on() {}, removeListener() {}, removeAllListeners() {} } };
  const link = { linkPrefs: { enabled: true, set(on) { this.enabled = on; } }, store: { name: "PC", hasPairs: paired }, view: () => ({ macs: paired ? [{ name: "MacBook", online: true, rtt: 5 }] : [] }),
    power: { power: () => ({ source: "ac" }), line: () => "ДБЖ" }, applyFeatures: () => { w.applied++; }, openWindow: () => { w.pairs++; } };
  const prefs = new catalog.StationPrefs(path.join(dir, "station.json"));
  prefs.initSetup(upgraded);
  w.prefs = prefs; w.link = link;
  w.ui = Ui.init(electron, { userData: dir, prefs, upgraded, version: "9.9.9", execFile: (file, args, _o, done) => { w.runs.push([file, ...args]); done(null, ""); },
    link: () => link, server: () => w.server, winter: () => ({ settings: { enabled: false }, state: { state: "off" }, trayItems: () => [], setEnabled() {} }),
    remote: () => ({ setActive: (on) => w.remote.push(on), settings: { data: {} }, service: { view: () => ({ sections: [] }) }, groupTrayItems: () => [{ label: "Список" }] }),
    screen: { enabled: () => true, set() {}, open: () => { w.opened++; }, close() {}, isOpen: () => false, live: () => false } });
  w.server = Server.init(electron, { userData: dir, helper: "mu-audio.exe", exists: () => true, wolInfo: () => ({ mac: "AA:BB:CC:DD:EE:FF", ip: "192.168.1.5", prefix: 24 }),
    spawn: () => { const c = Object.assign(new EventEmitter(), { stdout: new EventEmitter(), stdin: { end() {} }, kill() {} }); w.kids.push(c); return c; },
    peers: () => [{ name: "MacBook", address: "100.64.0.7" }], onRules: (r) => w.rules.push(r), install: (v) => w.installs.push(v),
    loadDeps: { cpus: () => [], totalmem: () => 8e9, freemem: () => 2e9, uptime: () => 10, statfs: () => ({ bavail: 1e6, bsize: 1000 }) } });
  w.ui.serverReady(); // main.js — сразу после server.init
  w.session = (d) => w.kids[0].stdout.emit("data", Buffer.from(JSON.stringify({ sid: 2, proto: 2, state: 0, locked: 0, w: 1920, h: 1080, rdpclip: 1, client: "MACBOOK", addr: "100.64.0.7", ...d }) + "\n"));
  w.act = async (name, arg) => { // как окно: через station:act
    if (!w.ui.isOpen()) w.ui.open("overview");
    const sender = w.sender || (w.sender = grabSender(w));
    return w.ipc.get("station:act")({ sender }, name, arg);
  };
  t.after(() => { w.server.dispose(); w.ui.dispose(); });
  return w;
}
// Окно создаёт ui/window.js: webContents берём из open().
const grabSender = (w) => w.ui.open("overview").webContents;
const tiles = (m) => m.overview.tiles.map((x) => x.id);
const cards = (m) => Object.fromEntries(m.features.categories.flatMap((c) => c.cards).map((c) => [c.id, c.on]));
const upsCard = (m) => m.features.categories.flatMap((c) => c.cards).find((c) => c.id === "ups");
const trayText = (w) => w.ui.menu.sections.flatMap((f) => f()).map((i) => i.label).join(" | ");

test("уже стояла: вопроса нет, все разделы, плитки и выключатели на месте, обновления не тронуты", async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "setup-"));
  fs.writeFileSync(path.join(dir, "station.json"), JSON.stringify({ features: { clip: false, files: true, sendToMac: true, ups: true, remote: true, power: false }, theme: "dark" }));
  fs.writeFileSync(path.join(dir, "server.json"), JSON.stringify({ autostart: false, updates: "night", winterRdp: "pause", rdpRules: true }));
  const w = world(t, { dir, upgraded: true });
  const m = w.ui.model();
  assert.equal(m.first, null);
  assert.equal(m.nav.server, true);
  assert.equal(m.nav.sections[0].id, "link", "раздел «Связь с Mac» есть и без связанного Mac — как раньше");
  assert.deepEqual(tiles(m), ["link", "session", "power", "load", "update", "server"]);
  assert.equal(w.prefs.data.features.clip, false);
  assert.equal(w.prefs.data.features.power, false);
  assert.equal(w.prefs.data.theme, "dark");
  assert.deepEqual([w.server.prefs.data.updates, w.server.prefs.data.winterRdp, w.server.prefs.data.autostart], ["night", "pause", false]);
  assert.equal(w.link.linkPrefs.enabled, true);
  assert.equal((await w.act("chooseSetup", "pc")).ok, false, "ответить на незаданный вопрос нельзя");
  assert.equal(w.server.prefs.data.updates, "night");
});

test("уже стояла и всё для Mac выключено: «Связь с Mac» не пропадает", (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "setup-"));
  fs.writeFileSync(path.join(dir, "station.json"), JSON.stringify({ features: { clip: false, files: false, sendToMac: false, ups: false, remote: false, power: false } }));
  const w = world(t, { dir, upgraded: true });
  w.link.linkPrefs.enabled = false;
  assert.equal(w.ui.model().nav.sections[0].id, "link");
  assert.ok(tiles(w.ui.model()).includes("power"));
});

test("от прежней версии остался только station.json — это не новая установка", (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "setup-"));
  fs.writeFileSync(path.join(dir, "station.json"), JSON.stringify({ theme: "dark" }));
  const w = world(t, { dir, upgraded: false });
  assert.equal(w.ui.model().first, null);
  assert.equal(w.ui.featureOn("clip"), true);
});

test("новая: вопрос до ответа, и после перезапуска тоже; до ответа функции для Mac выключены", (t) => {
  const w = world(t);
  assert.deepEqual(w.ui.model().first, { suggest: "pc" });
  for (const id of [...MAC, "remote", "serverMode"]) assert.equal(w.ui.featureOn(id), false, id);
  assert.equal(w.server.prefs.data.updates, "idle", "до ответа обновления — как в «Просто ПК»");
  assert.equal(w.server.planner.mode, "idle");
  // Второй запуск: server.json уже есть — main считает установку старой, но вопрос остаётся.
  const again = new catalog.StationPrefs(path.join(w.dir, "station.json"));
  again.initSetup(true);
  assert.equal(again.data.setup, "ask");
  w.session({});
  assert.deepEqual(w.ui.model().first, { suggest: "server" }, "открыли по RDP — отмечен «Сервер»");
});

test("«Просто ПК»: только трансляция, «Зима», автозапуск и обновления; про Mac и сервер в окне и трее ничего", async (t) => {
  const w = world(t);
  assert.equal((await w.act("chooseSetup", "pc")).ok, true);
  const m = w.ui.model();
  assert.equal(m.first, null);
  assert.equal(m.nav.server, false);
  assert.deepEqual(m.nav.sections.map((s) => s.id), ["broadcast"], "«Зима» по умолчанию выключена — раздела нет, пока не включат");
  assert.deepEqual(tiles(m), ["broadcast", "winter", "update"]);
  assert.deepEqual(m.overview.tiles[1].actions[0].arg, { id: "winter", on: true });
  const c = cards(m);
  for (const id of [...MAC, "remote", "serverMode"]) assert.equal(c[id], false, `${id}: выключена, но в «Функциях» есть`);
  assert.ok(c.broadcast && c.autostart && c.updates);
  assert.ok(!("rdpRules" in c));
  assert.equal(w.server.prefs.data.updates, "idle");
  assert.equal(w.link.linkPrefs.enabled, false);
  assert.equal(w.remote.at(-1), false, "клавиша палитры свободна");
  assert.doesNotMatch(trayText(w), /Mac|RDP|Список/);
  assert.doesNotMatch(m.tray.tooltip + m.overview.subtitle + m.overview.chip.text, /Mac|RDP/);
  const page = JSON.stringify([m.overview, m.nav]);
  assert.doesNotMatch(page.replace(/Mac Utils/g, ""), /Mac|Сервер|Нагрузка/);
});

test("«Просто ПК»: трансляция открывается, в отключённом RDP запрещена; обновление ставится; зима в RDP — по правилам", async (t) => {
  const w = world(t);
  await w.act("chooseSetup", "pc");
  assert.equal((await w.act("openBroadcast")).ok, true);
  assert.equal(w.opened, 1);
  w.session({});
  assert.equal(w.rules.at(-1).winter, "eco");
  w.session({ state: 4 });
  assert.equal(w.server.rules.broadcastBlocked, true);
  assert.match(w.ui.model().overview.tiles[0].sub, /RDP отключён/, "почему не транслируется — видно");
  w.server.setUpdate({ version: "10.0.0" });
  assert.equal(tiles(w.ui.model()).includes("update"), true);
  assert.doesNotMatch(w.ui.model().overview.tiles.find((x) => x.id === "update").sub, /Mac/);
  assert.equal((await w.act("installUpdate")).ok, true);
  assert.deepEqual(w.installs, ["10.0.0"]);
});

test("«Просто ПК» → включили буфер: появились «Связь с Mac» и её группа в трее; выключили — снова нет; связан — раздел остаётся", async (t) => {
  const w = world(t);
  await w.act("chooseSetup", "pc");
  await w.act("feature", { id: "clip", on: true });
  assert.equal(w.ui.model().nav.sections[0].id, "link");
  assert.match(trayText(w), /Связать с Mac/);
  await w.act("feature", { id: "clip", on: false });
  assert.ok(!w.ui.model().nav.sections.some((s) => s.id === "link"));
  w.link.store.hasPairs = true;
  assert.equal(w.ui.model().nav.sections[0].id, "link", "порт открыт — человек это видит");
});

const saved = (w) => JSON.parse(fs.readFileSync(path.join(w.dir, "station.json"), "utf8"));

test("«Просто ПК», нашёлся ДБЖ (до ответа или после): «ДБЖ для Mac» включён сам, остальное и вид окна — как у «Просто ПК»", async (t) => {
  for (const before of [true, false]) {
    const w = world(t);
    assert.equal(w.prefs.upsWanted, true, "ищем и до ответа");
    if (before) w.ui.upsFound();
    await w.act("chooseSetup", "pc");
    const applied = w.applied;
    if (!before) { assert.equal(w.prefs.upsWanted, true); w.ui.upsFound(); assert.equal(w.applied, applied + 1, "MU Link применил"); }
    assert.equal(w.ui.featureOn("ups"), true);
    assert.equal(w.prefs.upsWanted, false, "нашли — больше не ищем");
    for (const id of MAC.filter((x) => x !== "ups")) assert.equal(w.ui.featureOn(id), false, id);
    const m = w.ui.model();
    assert.deepEqual(tiles(m), ["broadcast", "winter", "update"]);
    assert.doesNotMatch(trayText(w), /Mac/);
    assert.match(JSON.stringify(m.features), /ДБЖ найден, ждёт связи с Mac/);
    // Раздела «Связь с Mac» и пункта трея нет — связать можно прямо с карточки.
    assert.deepEqual(upsCard(m).action, { act: "openPair", label: "Связать с Mac", kind: "" });
    assert.equal((await w.act("openPair")).ok, true);
    assert.equal(w.pairs, 1, "открылось окно связывания");
    assert.deepEqual([saved(w).features.ups, saved(w).upsAuto], [true, "on"]);
    w.link.store.hasPairs = true;
    assert.ok(tiles(w.ui.model()).includes("power"), "связали Mac — плитка «Питание»");
    assert.doesNotMatch(JSON.stringify(w.ui.model().features), /ДБЖ найден/);
    assert.equal(upsCard(w.ui.model()).action, undefined, "уже связан — кнопки нет");
  }
});

test("ДБЖ: выбор человека важнее автоматики — выключил, и найденный ДБЖ ничего не включает, после перезапуска тоже", async (t) => {
  const w = world(t);
  await w.act("chooseSetup", "pc");
  w.ui.upsFound();
  await w.act("feature", { id: "ups", on: false });
  w.ui.upsFound();
  assert.equal(w.ui.featureOn("ups"), false);
  const again = world(t, { dir: w.dir });
  assert.equal(again.prefs.upsWanted, false);
  again.ui.upsFound();
  assert.equal(again.ui.featureOn("ups"), false);
  // Включил и выключил сам до того, как ДБЖ нашёлся.
  const x = world(t);
  await x.act("chooseSetup", "pc");
  await x.act("feature", { id: "ups", on: true });
  assert.equal(x.ui.model().nav.sections[0].id, "link", "включил человек — «Связь с Mac» видна, как у любой функции для Mac");
  await x.act("feature", { id: "ups", on: false });
  assert.equal(x.prefs.upsWanted, false);
});

test("ДБЖ не найден — поиск продолжается после перезапуска; «ПК и мой Mac», «Сервер» и прежние установки не ищут", async (t) => {
  const w = world(t);
  await w.act("chooseSetup", "pc");
  assert.equal(w.ui.featureOn("ups"), false);
  assert.equal(new catalog.StationPrefs(path.join(w.dir, "station.json")).upsWanted, true);
  for (const id of ["mac", "server"]) {
    const m = world(t);
    await m.act("chooseSetup", id);
    assert.deepEqual([m.ui.featureOn("ups"), m.prefs.upsWanted], [true, false], id);
    await m.act("feature", { id: "ups", on: false });
    m.ui.upsFound();
    assert.equal(m.ui.featureOn("ups"), false, id);
  }
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "setup-"));
  fs.writeFileSync(path.join(dir, "station.json"), JSON.stringify({ features: { ups: false } }));
  const old = world(t, { dir, upgraded: true });
  old.ui.upsFound();
  assert.deepEqual([old.prefs.upsWanted, old.ui.featureOn("ups")], [false, false], "выключил в прежней версии — так и остаётся");
});

test("«ПК и мой Mac»: функции для Mac и подключения включены, сервера и нагрузки нет, чек-лист не читается", async (t) => {
  const w = world(t);
  await w.act("chooseSetup", "mac");
  await flush();
  const m = w.ui.model();
  assert.deepEqual(m.nav.sections.map((s) => s.id), ["link", "files", "remote", "broadcast"]);
  assert.deepEqual(tiles(m), ["link", "power", "update"]);
  for (const id of [...MAC, "remote"]) assert.equal(w.ui.featureOn(id), true, id);
  assert.equal(m.nav.server, false);
  assert.equal(m.sections.winter.rdp, null);
  assert.equal(m.overview.tiles[2].actions[0].arg, "params");
  assert.equal(w.server.prefs.data.updates, "idle");
  assert.equal(w.remote.at(-1), true);
  assert.ok(w.applied > 0, "MU Link применил выключатели");
  await w.act("refreshChecklist");
  assert.deepEqual(w.runs.filter((r) => !r.join(" ").includes("Personalize")), [], "powercfg и reg для чек-листа не запускались");
});

test("«Сервер»: всё, обновления ночью; «Режим сервера» выкл и вкл — настройки те же", async (t) => {
  const w = world(t);
  await w.act("chooseSetup", "server");
  assert.deepEqual(tiles(w.ui.model()), ["link", "session", "power", "load", "update", "server"]);
  assert.equal(w.server.prefs.data.updates, "night", "до ответа было «сразу» — «Сервер» возвращает ночь");
  await w.act("setWinterRdp", "pause");
  const before = { ...w.server.prefs.data };
  await w.act("feature", { id: "serverMode", on: false });
  assert.equal(w.ui.model().nav.server, false);
  assert.deepEqual(w.ui.model().server.checklist.items, []);
  await w.act("feature", { id: "serverMode", on: true });
  assert.equal(w.ui.model().nav.server, true);
  assert.deepEqual(w.server.prefs.data, before);
});

test("status для Mac — настоящие сеанс, нагрузка и Wake-on-LAN при любом ответе; «Режим сервера» их не меняет", async (t) => {
  for (const id of ["pc", "mac", "server"]) {
    const w = world(t);
    await w.act("chooseSetup", id);
    w.session({});
    w.server.setUpdate({ version: "10.0.0" });
    for (const on of [true, false]) {
      await w.act("feature", { id: "serverMode", on });
      const s = w.server.extraStatus();
      assert.deepEqual([s.session.kind, s.session.state, s.session.client], ["rdp", "active", "MACBOOK"], id);
      assert.ok(s.load, id);
      assert.equal(s.wol.mac, "AA:BB:CC:DD:EE:FF", id);
      assert.deepEqual(s.update, { pending: "10.0.0", when: id === "server" ? "night" : "idle" }, id);
    }
  }
});

test("без режима сервера: в «Параметрах» и плитке обновления нет RDP, новой установке не говорят про прежнее имя", async (t) => {
  for (const lang of i18n.LANGS) {
    const w = world(t);
    await w.act("chooseSetup", "pc");
    i18n.setLang(lang);
    w.server.setUpdate({ version: "10.0.0" });
    for (const mode of view.UPDATE_MODES) {
      await w.act("setUpdateMode", mode);
      const m = w.ui.model();
      assert.doesNotMatch(JSON.stringify([m.server.updates, m.params, m.overview.tiles.find((x) => x.id === "update")]), /RDP|Mac Utils Share|"station\./, `${lang} ${mode}`);
    }
    await w.act("feature", { id: "serverMode", on: true });
    assert.match(JSON.stringify(w.ui.model().server.updates), /RDP/, "на сервере — как было");
    const old = fs.mkdtempSync(path.join(os.tmpdir(), "setup-"));
    const u = world(t, { dir: old, upgraded: true });
    i18n.setLang(lang);
    assert.match(u.ui.model().params.about, /Mac Utils Share/, "обновились — прежнее имя названо");
  }
  i18n.setLang("ru");
});

test("вопрос и окно «Просто ПК» — на трёх языках, en без кириллицы", () => {
  const s = { now: Date.now(), setup: "pc", features: { serverMode: false, broadcast: true, winter: false }, link: { macs: [], paired: false }, update: { mode: "idle" }, journal: { items: [] } };
  for (const lang of i18n.LANGS) {
    const m = view.build({ ...s, lang }), q = view.build({ ...s, lang, setup: "ask" });
    assert.deepEqual(q.first, { suggest: "pc" });
    assert.doesNotMatch(JSON.stringify([m.overview, q.strings.firstTitle]), /"station\./);
    if (lang === "en") assert.doesNotMatch(JSON.stringify([m.overview, m.nav, Object.entries(m.strings).filter(([k]) => k.startsWith("first"))]), /[а-яё]/i);
  }
});

test("main.js решает про вопрос до MU Link: выключатели читаются уже готовыми", () => {
  const main = fs.readFileSync(path.join(__dirname, "../../main.js"), "utf8");
  assert.ok(main.indexOf("stationPrefs.initSetup(upgraded)") > 0);
  assert.ok(main.indexOf("stationPrefs.initSetup(upgraded)") < main.indexOf('require("./link").init'));
});
