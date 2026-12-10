"use strict";
// winter/index.js с поддельным Electron: выключена — ни окон, ни помощника; включена — оверлей на каждый монитор,
// исключён из захвата, сквозь него кликается; в трансляции без подтверждённого исключения — спрятан; игра — пауза.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { EventEmitter } = require("events");
const winter = require("../../winter");

const tick = () => new Promise((r) => setImmediate(r));

function fakeElectron(displays) {
  const wins = [];
  class Win extends EventEmitter {
    constructor(opts) {
      super();
      this.opts = opts; this.visible = false; this.destroyed = false; this.protection = false; this.ignore = false; this.level = null; this.sent = [];
      this.id = wins.length + 1;
      this.webContents = Object.assign(new EventEmitter(), { send: (ch, d) => this.sent.push([ch, d]), setWindowOpenHandler() {} });
      wins.push(this);
    }
    setAlwaysOnTop(_on, level) { this.level = level; }
    setIgnoreMouseEvents(v, opts) { this.ignore = v; this.forward = !!(opts && opts.forward); }
    setContentProtection(v) { this.protection = v; }
    setMenuBarVisibility() {}
    loadFile() { setImmediate(() => this.webContents.emit("did-finish-load")); return Promise.resolve(); }
    getNativeWindowHandle() { const b = Buffer.alloc(8); b.writeBigUInt64LE(BigInt(5000 + this.id)); return b; }
    isDestroyed() { return this.destroyed; }
    destroy() { if (this.destroyed) return; this.destroyed = true; this.emit("closed"); }
    isVisible() { return this.visible; }
    showInactive() { this.visible = true; }
    show() { this.visible = true; }
    hide() { this.visible = false; }
    focus() {} restore() {} isMinimized() { return false; }
    sentOf(ch) { return this.sent.filter(([c]) => c === ch).map(([, d]) => d); }
  }
  const ipc = { on: new Map(), handle: new Map() };
  const screen = Object.assign(new EventEmitter(), {
    getAllDisplays: () => displays,
    getPrimaryDisplay: () => displays[0],
    dipToScreenRect: (_w, b) => { const d = displays.find((x) => x.bounds === b); const k = d.scaleFactor; return { x: d.physX, y: 0, width: b.width * k, height: b.height * k }; },
  });
  const electron = {
    app: { getPath: () => fs.mkdtempSync(path.join(os.tmpdir(), "winter-mod-")) },
    BrowserWindow: Win,
    screen,
    ipcMain: { on: (c, f) => ipc.on.set(c, f), handle: (c, f) => ipc.handle.set(c, f), removeHandler: (c) => ipc.handle.delete(c), removeAllListeners: (c) => ipc.on.delete(c) },
    powerMonitor: Object.assign(new EventEmitter(), { isOnBatteryPower: () => false }),
    nativeTheme: Object.assign(new EventEmitter(), { shouldUseDarkColors: true }),
    systemPreferences: { getAnimationSettings: () => ({ prefersReducedMotion: false }) },
  };
  return { electron, wins, ipc };
}

function fakeHelper() {
  const children = [];
  const spawn = (file, args) => {
    const child = new EventEmitter();
    child.file = file; child.args = args; child.input = []; child.killed = false;
    child.stdout = Object.assign(new EventEmitter(), { setEncoding() {} });
    child.stdin = Object.assign(new EventEmitter(), { write: (s) => child.input.push(s), end: (s) => { child.input.push(s); child.ended = true; } });
    child.kill = () => { child.killed = true; };
    children.push(child);
    return child;
  };
  return { spawn, children };
}

const displays = () => [
  { id: 1, bounds: { x: 0, y: 0, width: 2560, height: 1440 }, size: { width: 2560, height: 1440 }, scaleFactor: 1.5, physX: 0 },
  { id: 2, bounds: { x: 2560, y: 0, width: 1920, height: 1080 }, size: { width: 1920, height: 1080 }, scaleFactor: 1, physX: 3840 },
];

function make({ affinity = "0x11", helperExists = true } = {}) {
  const f = fakeElectron(displays());
  const h = fakeHelper();
  const calls = [];
  const execFile = (file, args, _opts, cb) => { calls.push(args); cb(null, args[0] === "protect" ? `affinity=${affinity}\n` : "0 0 3840 2160 144\n"); };
  const mod = winter.init(f.electron, { helper: "mu-audio.exe", winterHelper: "mu-winter.exe", spawn: h.spawn, execFile, exists: () => helperExists, log() {} });
  return { ...f, ...h, calls, mod };
}
const live = (wins) => wins.filter((w) => !w.destroyed && w.opts.focusable === false);
const enable = async (t) => { t.mod.trayItems()[0].submenu[0].click(); await tick(); await tick(); };

test("по умолчанию выключена: ни окон, ни помощника; в меню «Включить зиму» без галочки", () => {
  const t = make();
  assert.equal(t.mod.state.state, "off");
  assert.equal(t.wins.length, 0);
  assert.equal(t.children.length, 0);
  const item = t.mod.trayItems()[0].submenu[0];
  assert.equal(item.label, "Включить зиму");
  assert.equal(item.checked, false);
  t.mod.dispose();
});

test("включили: оверлей на каждый монитор — прозрачный, без фокуса, сквозь него кликается, исключён из захвата, поверх всех", async () => {
  const t = make();
  await enable(t);
  assert.equal(t.mod.state.state, "running");
  const o = live(t.wins);
  assert.equal(o.length, 2);
  for (const w of o) {
    assert.equal(w.opts.transparent, true);
    assert.equal(w.opts.skipTaskbar, true);
    assert.equal(w.ignore, true);
    assert.equal(w.protection, true);
    assert.equal(w.level, "screen-saver");
    assert.equal(w.visible, true);
    assert.equal(w.sentOf("winter:config").at(-1).settings.enabled, true);
  }
  assert.deepEqual(t.calls.filter((a) => a[0] === "place").map((a) => a.slice(2)), [["0", "0", "3840", "2160"], ["3840", "0", "1920", "1080"]]);
  assert.equal(t.children.length, 1, "один помощник на все мониторы");
  assert.deepEqual(t.children[0].args, ["watch"]);
  assert.match(t.children[0].input.at(-1), /^ignore 500\d 500\d\n$/, "свои оверлеи помощник не считает окнами");
  t.mod.dispose();
  assert.equal(live(t.wins).length, 0);
  assert.equal(t.children[0].ended, true);
});

test("рамки от помощника — каждому оверлею в его DIP; игра на весь экран — пауза и оверлеи убраны", async () => {
  const t = make();
  await enable(t);
  const child = t.children[0];
  const payload = { w: [[77, 9, 300, 150, 1200, 900, 0]], m: [], bars: [[0, 2088, 3840, 72]], autohide: 0, centered: 1, qu: 1, fg: 9, names: { 9: "Excel.exe" } };
  child.stdout.emit("data", JSON.stringify(payload) + "\n");
  const [first, second] = live(t.wins);
  const s1 = first.sentOf("winter:surfaces").at(-1);
  assert.deepEqual(s1.windows[0].frame, { x: 200, y: 100, w: 800, h: 600 });
  assert.equal(s1.taskbar.edge, "bottom");
  assert.equal(second.sentOf("winter:surfaces").at(-1).windows.length, 0);
  // строка приходит кусками — собирается целиком
  const text = JSON.stringify({ ...payload, qu: 3, fg: 9, names: { 9: "Game.exe" } }) + "\n";
  child.stdout.emit("data", text.slice(0, 20));
  assert.equal(t.mod.state.state, "running");
  child.stdout.emit("data", text.slice(20));
  assert.deepEqual(t.mod.state, { state: "paused", reason: "fullscreen" });
  assert.equal(live(t.wins).length, 0, "поверх игры зимы нет");
  child.stdout.emit("data", JSON.stringify(payload) + "\n");
  await tick(); await tick();
  assert.equal(t.mod.state.state, "running");
  assert.equal(live(t.wins).length, 2);
  t.mod.dispose();
});

test("трансляция: исключение подтверждено (0x11) — оверлей остаётся; не встало — прячется на время эфира", async () => {
  const ok = make();
  await enable(ok);
  ok.mod.setBroadcasting(true);
  assert.deepEqual(ok.mod.state, { state: "paused", reason: "broadcast" }, "по умолчанию — пауза на время трансляции");
  assert.ok(live(ok.wins).every((w) => w.visible));
  ok.mod.dispose();

  const bad = make({ affinity: "0x0" });
  await enable(bad);
  assert.ok(live(bad.wins).every((w) => w.visible), "без эфира — видно");
  assert.equal(bad.calls.filter((a) => a[0] === "protect").length, 4, "по две попытки на окно");
  bad.mod.setBroadcasting(true);
  assert.ok(live(bad.wins).every((w) => !w.visible), "в эфире — спрятано");
  bad.mod.setBroadcasting(false);
  assert.ok(live(bad.wins).every((w) => w.visible));
  bad.mod.dispose();

  const none = make({ helperExists: false });
  await enable(none);
  none.mod.setBroadcasting(true);
  assert.ok(live(none.wins).every((w) => !w.visible), "нечем проверить исключение — в эфире прячемся");
  none.mod.dispose();
});

test("блокировка экрана — оверлеи убраны; выключили — помощник остановлен, окон нет", async () => {
  const t = make();
  await enable(t);
  t.electron.powerMonitor.emit("lock-screen");
  assert.deepEqual(t.mod.state, { state: "paused", reason: "screenLocked" });
  assert.equal(live(t.wins).length, 0);
  t.electron.powerMonitor.emit("unlock-screen");
  await tick(); await tick();
  assert.equal(live(t.wins).length, 2);
  t.mod.trayItems()[0].submenu[0].click();
  assert.equal(t.mod.state.state, "off");
  assert.equal(live(t.wins).length, 0);
  assert.equal(t.children[0].ended, true);
  t.mod.dispose();
});

test("монитор выключен в настройках — на нём оверлея нет; «Расчистить» уходит всем оверлеям", async () => {
  const t = make();
  await enable(t);
  const settingsWin = { webContents: null };
  t.mod.openSettings();
  const sw = t.wins.find((w) => w.opts.focusable !== false);
  settingsWin.webContents = sw.webContents;
  const ev = { sender: sw.webContents };
  const view = await t.ipc.handle.get("winter:set")(ev, { disabledDisplays: ["2"] });
  assert.deepEqual(view.settings.disabledDisplays, ["2"]);
  assert.equal(live(t.wins).length, 1);
  await t.ipc.handle.get("winter:command")(ev, "clearSnow");
  assert.deepEqual(live(t.wins)[0].sentOf("winter:command").at(-1), { type: "clearSnow" });
  assert.equal(await t.ipc.handle.get("winter:set")({ sender: {} }, { enabled: false }), null, "чужое окно настройки не меняет");
  assert.equal(t.mod.settings.enabled, true);
  t.mod.dispose();
});

test("помощник упал — перезапуск; выключенная зима его не поднимает", async () => {
  const t = make();
  await enable(t);
  t.children[0].emit("exit", 1);
  await new Promise((r) => setTimeout(r, 1100));
  assert.equal(t.children.length, 2);
  t.mod.trayItems()[0].submenu[0].click();
  t.children[1].emit("exit", 0);
  await new Promise((r) => setTimeout(r, 1100));
  assert.equal(t.children.length, 2);
  t.mod.dispose();
});

test("снежинок не больше 1500 на все мониторы вместе: предел делится по площади", async () => {
  const t = make();
  await enable(t);
  const sw = (t.mod.openSettings(), t.wins.find((w) => w.opts.focusable !== false));
  await t.ipc.handle.get("winter:set")({ sender: sw.webContents }, { density: 5, performance: "max" });
  const caps = live(t.wins).map((w) => w.sentOf("winter:config").at(-1).flakeCap);
  assert.ok(caps.every((c) => c > 0));
  assert.ok(caps.reduce((a, b) => a + b, 0) <= 1500, `сумма ${caps}`);
  assert.ok(caps[0] > caps[1], "больший монитор — больше снега");
  t.mod.dispose();
});

test("снеговики: над фигурой окно ловит мышь, иначе насквозь (без forward); Alt — от помощника; пункты трея", async () => {
  const t = make();
  await enable(t);
  const child = t.children[0];
  assert.ok(child.input.includes("alt 1\n"), "пока зима идёт, помощник сообщает про Alt");
  const [first, second] = live(t.wins);
  assert.equal(first.ignore, true); assert.equal(first.forward, false, "win-shift: без forward — Electron не ставит глобальный хук мыши");
  const ev = { sender: first.webContents };
  t.ipc.on.get("winter:mouse")(ev, true);
  assert.equal(first.ignore, false);
  assert.equal(second.ignore, true, "чужой монитор не трогаем");
  t.ipc.on.get("winter:mouse")(ev, false);
  assert.equal(first.ignore, true);
  t.ipc.on.get("winter:mouse")({ sender: {} }, true);
  assert.equal(first.ignore, true, "не от оверлея — не слушаем");

  child.stdout.emit("data", '{"alt":1}\n');
  assert.deepEqual(first.sentOf("winter:alt").at(-1), true);
  assert.deepEqual(second.sentOf("winter:alt").at(-1), true);
  child.stdout.emit("data", '{"alt":0}\n');
  assert.deepEqual(first.sentOf("winter:alt").at(-1), false);

  const sub = () => t.mod.trayItems()[0].submenu;
  const item = (label) => sub().find((i) => i.label === label);
  const labels = sub().map((i) => i.label).filter(Boolean);
  assert.ok(labels.indexOf("Добавить ёлку") < labels.indexOf("Слепить снеговика"));
  assert.ok(labels.indexOf("Слепить снеговика") < labels.indexOf("Расчистить снег"));
  assert.ok(labels.indexOf("Расчистить снег") < labels.indexOf("Убрать декорации"));
  assert.equal(item("Слепить снеговика").enabled, true);
  assert.equal(item("Убрать декорации").enabled, false, "декораций нет");
  item("Слепить снеговика").click();
  assert.deepEqual(first.sentOf("winter:command").at(-1), { type: "addSnowman" });
  t.ipc.on.get("winter:decor")(ev, { snowmen: 10, trees: 3, total: 13 });
  assert.equal(item("Слепить снеговика").enabled, false, "уже 10");
  assert.equal(item("Добавить ёлку").enabled, false, "уже 3");
  assert.equal(item("Убрать декорации").enabled, true);
  item("Убрать декорации").click();
  for (const w of [first, second]) assert.deepEqual(w.sentOf("winter:command").at(-1), { type: "removeDecor" });

  // Декорации сохраняются вместе с землёй, только числа.
  t.mod.dispose();
});

test("пауза: помощнику — alt 0, мышь насквозь", async () => {
  const t = make();
  await enable(t);
  const child = t.children[0];
  const [first] = live(t.wins);
  t.ipc.on.get("winter:mouse")({ sender: first.webContents }, true);
  child.stdout.emit("data", '{"alt":1}\n');
  t.mod.trayItems()[0].submenu.find((i) => i.label === "Пауза").click();
  await tick();
  assert.ok(child.input.includes("alt 0\n"));
  assert.equal(child.input.at(-1), "idle 1\n", "на паузе помощник опрашивает реже");
  assert.deepEqual(first.sentOf("winter:alt").at(-1), false, "Alt отпущен для страницы");
  assert.equal(first.ignore, true, "на паузе фигуры мышь не ловят");
  t.ipc.on.get("winter:mouse")({ sender: first.webContents }, true);
  assert.equal(first.ignore, true);
  t.mod.dispose();
});

test("гости: «Позвать гостей ›» — на монитор оверлея; сами заходят раз в интервал, на паузе таймера нет", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout", "Date"], now: 1_000_000 });
  const w = make();
  await enable(w);
  const [first] = live(w.wins);
  const guestsMenu = () => w.mod.trayItems()[0].submenu.find((i) => i.label === "Позвать гостей").submenu;
  assert.equal(guestsMenu().find((i) => i.label === "Снегири").enabled, true);
  guestsMenu().find((i) => i.label === "Снегири").click();
  assert.deepEqual(first.sentOf("winter:command").at(-1), { type: "callGuest", kind: "bullfinches" });
  assert.equal(guestsMenu().find((i) => i.label === "Снегири").enabled, false, "места на пару больше нет (до ответа оверлея)");
  w.ipc.on.get("winter:decor")({ sender: first.webContents }, { snowmen: 0, trees: 0, total: 0, guests: 0 });
  const before = first.sentOf("winter:command").filter((c) => c.type === "callGuest").length;
  t.mock.timers.tick(20 * 60 * 1000 * 0.75); // первый — через 40–70 % интервала
  const calls = first.sentOf("winter:command").filter((c) => c.type === "callGuest");
  assert.equal(calls.length, before + 1, "зашёл сам");
  assert.ok(["penguin", "bullfinches", "hare"].includes(calls.at(-1).kind), "лиса по умолчанию не ходит");
  w.mod.trayItems()[0].submenu.find((i) => i.label === "Пауза").click();
  await tick();
  w.ipc.on.get("winter:decor")({ sender: first.webContents }, { snowmen: 0, trees: 0, total: 0, guests: 0 });
  t.mock.timers.tick(3 * 60 * 60 * 1000);
  assert.equal(first.sentOf("winter:command").filter((c) => c.type === "callGuest").length, before + 1, "на паузе не заходят");
  w.mod.dispose();
});

test("сияющие звери: зовём на монитор оверлея, один зверь на монитор; сами приходят раз в 30 мин ±20 %", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout", "Date"], now: 2_000_000 });
  const w = make();
  await w.mod.trayItems()[0].submenu[0].click();
  await tick(); await tick();
  const [first] = live(w.wins);
  const menu = () => w.mod.trayItems()[0].submenu.find((i) => i.label === "Сияющие звери").submenu;
  menu().find((i) => i.label === "Сова").click();
  assert.deepEqual(first.sentOf("winter:command").at(-1), { type: "callGlow", kind: "owl" });
  assert.equal(menu().find((i) => i.label === "Олень").enabled, false, "зверь уже есть");
  w.ipc.on.get("winter:decor")({ sender: first.webContents }, { snowmen: 0, trees: 0, total: 0, guests: 0, glow: 0 });
  const n = () => first.sentOf("winter:command").filter((c) => c.type === "callGlow").length;
  const before = n();
  t.mock.timers.tick(30 * 60 * 1000 * 0.82);
  assert.equal(n(), before + 1, "пришёл сам");
  w.mod.dispose();
});

test("звук: выключен по умолчанию — оверлеям ничего не шлём; включили — играет только основной монитор; молчит на паузе, на созвоне и в эфире со звуком", async () => {
  const t = make();
  await enable(t);
  const [first, second] = live(t.wins);
  const child = t.children[0];
  assert.equal(t.mod.settings.soundOn, false);
  assert.equal(first.sentOf("winter:sound").length + second.sentOf("winter:sound").length, 0, "звук не включали — плееру нечего делать");
  assert.ok(!child.input.includes("mic 1\n"), "микрофон не спрашиваем, пока звук выключен");
  // пресет «Атмосферы» меняет уровни, но звук не включает
  t.mod.trayItems()[0].submenu.find((i) => i.label === "Атмосфера").submenu.find((i) => i.label === "Метель").click();
  await tick();
  assert.equal(t.mod.settings.soundOn, false);
  assert.equal(t.mod.settings.soundWind, 5);
  assert.equal(first.sentOf("winter:sound").length, 0);

  t.mod.trayItems()[0].submenu.find((i) => i.label === "Саундскейп").submenu.find((i) => i.label === "Звук").click();
  await tick();
  assert.deepEqual(first.sentOf("winter:sound").at(-1), { on: true, wind: 5, crunch: 1, fire: 2, windStrength: 5 });
  assert.equal(second.sentOf("winter:sound").length, 0, "второй монитор молчит");
  assert.ok(child.input.includes("mic 1\n"), "звук включён — помощник следит за микрофоном");

  child.stdout.emit("data", '{"mic":1}\n');
  assert.equal(first.sentOf("winter:sound").at(-1).on, false, "созвон — звук молчит");
  child.stdout.emit("data", '{"mic":0}\n');
  assert.equal(first.sentOf("winter:sound").at(-1).on, true);

  t.mod.setBroadcasting(true, false);
  assert.equal(first.sentOf("winter:sound").at(-1).on, false, "по умолчанию в эфире зима на паузе — и звук молчит");
  t.mod.setBroadcasting(false);
  const sw = (t.mod.openSettings(), t.wins.find((w) => w.opts.focusable !== false));
  await t.ipc.handle.get("winter:set")({ sender: sw.webContents }, { pauseDuringBroadcast: false });
  t.mod.setBroadcasting(true, false);
  assert.equal(first.sentOf("winter:sound").at(-1).on, true, "эфир без звука и без паузы — звук зимы не мешает");
  t.mod.setBroadcasting(true, true);
  assert.equal(first.sentOf("winter:sound").at(-1).on, false, "эфир со звуком — молчит");
  t.mod.setBroadcasting(false);
  assert.equal(first.sentOf("winter:sound").at(-1).on, true);

  t.mod.trayItems()[0].submenu.find((i) => i.label === "Пауза").click();
  await tick();
  assert.equal(first.sentOf("winter:sound").at(-1).on, false, "пауза — молчит");
  assert.ok(child.input.includes("mic 0\n"), "на паузе микрофон не спрашиваем");
  t.mod.dispose();
});

test("начало эфира — protect каждому оверлею заново; раз в 15 с — перепроверка", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const w = make();
  await enable(w);
  const protects = () => w.calls.filter((a) => a[0] === "protect").length;
  const before = protects();
  w.mod.setBroadcasting(true);
  assert.equal(protects(), before + 2, "в начале эфира — protect каждому оверлею заново");
  const n = protects();
  t.mock.timers.tick(15000);
  assert.equal(protects(), n + 2, "перепроверка раз в 15 с");
  w.mod.dispose();
});

test("ревью #251: защита слетела — в эфире оверлей прячется и ставится заново", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const w = make();
  let affinity = "0x11";
  const execFile = (file, args, _o, cb) => { w.calls.push(args); cb(null, args[0] === "protect" ? `affinity=${affinity}\n` : "0 0 3840 2160 144\n"); };
  w.mod.dispose(); // свой экземпляр — с помощником, чей ответ меняется по ходу теста
  const mod = require("../../winter").init(w.electron, { helper: "mu-audio.exe", winterHelper: "mu-winter.exe", spawn: w.spawn, execFile, exists: () => true, log() {} });
  mod.trayItems()[0].submenu[0].click(); await tick(); await tick();
  const [first] = live(w.wins);
  mod.setBroadcasting(true);
  assert.equal(first.visible, true);
  affinity = "0x0";
  t.mock.timers.tick(15000);
  assert.equal(first.visible, false, "исключение не подтвердилось — в эфире спрятан");
  mod.dispose();
});

test("ревью #251: оверлей не переходит по ссылкам, зависший отпускает мышь, после падения — растущая пауза", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const w = make();
  await enable(w);
  const [first] = live(w.wins);
  let prevented = false;
  first.webContents.emit("will-navigate", { preventDefault: () => { prevented = true; } }, "file:///C:/x.png");
  assert.equal(prevented, true);
  w.ipc.on.get("winter:mouse")({ sender: first.webContents }, true);
  assert.equal(first.ignore, false);
  first.emit("unresponsive");
  assert.equal(first.ignore, true, "завис — клики снова насквозь");

  const count = () => live(w.wins).length;
  first.webContents.emit("render-process-gone");
  assert.equal(count(), 1);
  t.mock.timers.tick(2000); await tick(); await tick();
  assert.equal(count(), 2, "первый раз — через 2 с");
  const again = live(w.wins).find((x) => x !== first && x.opts.x === first.opts.x) || live(w.wins).at(-1);
  again.webContents.emit("render-process-gone");
  t.mock.timers.tick(2000); await tick();
  assert.equal(count(), 1, "второй раз подряд — дольше");
  t.mock.timers.tick(8000); await tick(); await tick();
  assert.equal(count(), 2);
  w.mod.dispose();
});

test("ревью #251: игра на весь экран на одном мониторе убирает зиму только с него", async () => {
  const w = make();
  await enable(w);
  const child = w.children[0];
  const mons = [[0, 0, 3840, 2160], [3840, 0, 1920, 1080]];
  const game = { w: [[90, 9, 3840, 0, 1920, 1080, 0], [77, 8, 300, 150, 1200, 900, 0]], m: mons, bars: [], autohide: 0, centered: 1, qu: 3, fg: 9, names: { 9: "Game.exe" } };
  child.stdout.emit("data", JSON.stringify(game) + "\n");
  await tick(); await tick();
  assert.equal(w.mod.state.state, "running", "второй монитор свободен — зима идёт");
  assert.equal(live(w.wins).length, 1);
  assert.equal(live(w.wins)[0].opts.x, 0, "остался оверлей первого монитора");
  child.stdout.emit("data", JSON.stringify({ ...game, w: [[90, 9, 3840, 0, 1920, 1080, 0], [91, 9, 0, 0, 3840, 2160, 0]] }) + "\n");
  await tick();
  assert.deepEqual(w.mod.state, { state: "paused", reason: "fullscreen" }, "игры на обоих — пауза");
  child.stdout.emit("data", JSON.stringify({ ...game, qu: 1 }) + "\n");
  await tick(); await tick();
  assert.equal(live(w.wins).length, 2);
  w.mod.dispose();
});

const labels = (w) => w.mod.trayItems()[0].submenu.map((i) => i.label).filter(Boolean);
const setShow = async (w, v) => {
  w.mod.openSettings();
  const sw = w.wins.find((x) => x.opts.focusable !== false && !x.destroyed);
  await w.ipc.handle.get("winter:set")({ sender: sw.webContents }, { showInCapture: v });
};

// Sunshine × трансляция Share × «Показывать на снимках…», в обоих порядках событий.
for (const sun of [false, true]) for (const share of [false, true]) for (const show of [false, true]) for (const shareFirst of [false, true]) {
  if (shareFirst && !(sun && share)) continue; // порядок важен, только когда идут оба
  const want = !show && (share || !sun);
  test(`fix2: Sunshine ${sun ? "да" : "нет"} × трансляция ${share ? "да" : "нет"} × «Показывать…» ${show ? "вкл" : "выкл"}${shareFirst ? " (трансляция раньше)" : ""} → защита ${want ? "вкл" : "снята"}`, async (t) => {
    t.mock.timers.enable({ apis: ["setTimeout"] });
    const w = make();
    await enable(w);
    if (show) await setShow(w, true);
    const child = w.children[0];
    const steps = [() => sun && child.stdout.emit("data", '{"sun":1}\n'), () => share && w.mod.setBroadcasting(true)];
    if (shareFirst) steps.reverse();
    for (const f of steps) f();
    const ov = live(w.wins);
    assert.equal(ov.length, 2);
    assert.ok(ov.every((x) => x.protection === want), `setContentProtection(${want})`);
    assert.ok(ov.every((x) => x.visible), "зима на экране (и в Moonlight, если защита снята)");
    assert.equal(w.mod.state.state, share ? "paused" : "running", "трансляция по умолчанию ставит паузу, оверлеи остаются");
    const l = labels(w);
    const status = share && !show ? (sun ? "Скрыта от трансляции (и в Moonlight, пока идёт трансляция)" : "Скрыта от трансляции") : sun ? "Видна в Moonlight" : null;
    for (const x of ["Видна в Moonlight", "Скрыта от трансляции", "Скрыта от трансляции (и в Moonlight, пока идёт трансляция)"]) {
      assert.equal(l.includes(x), x === status, `${x}: ${l.join(" | ")}`);
    }
    // Без защиты перепроверять нечего; с защитой — раз в 15 с.
    const n = w.calls.filter((a) => a[0] === "protect").length;
    t.mock.timers.tick(15000);
    assert.equal(w.calls.filter((a) => a[0] === "protect").length, n + (want ? 2 : 0));
    w.mod.dispose();
  });
}

test("fix2: смотрят через Moonlight, начали трансляцию Share — сначала спрятать, поставить защиту, проверить, потом показать; кончилась — снова видна в Moonlight", async () => {
  const w = make();
  w.mod.dispose(); // свой экземпляр: помощник отвечает на protect, когда тест скажет
  const pending = [];
  const execFile = (file, args, _o, cb) => { w.calls.push(args); if (args[0] === "protect") pending.push(cb); else cb(null, "0 0 3840 2160 144\n"); };
  const flush = () => { while (pending.length) pending.shift()(null, "affinity=0x11\n"); };
  const mod = require("../../winter").init(w.electron, { helper: "mu-audio.exe", winterHelper: "mu-winter.exe", spawn: w.spawn, execFile, exists: () => true, log() {} });
  mod.trayItems()[0].submenu[0].click(); await tick(); await tick(); flush();
  const child = w.children.at(-1);
  const ov = live(w.wins);
  child.stdout.emit("data", '{"sun":1}\n');
  assert.ok(ov.every((x) => !x.protection && x.visible), "Moonlight: защита снята, зима видна");
  mod.setBroadcasting(true);
  assert.ok(ov.every((x) => !x.visible && x.protection), "трансляция: спрятана, защита поставлена — ждём помощника");
  assert.equal(pending.length, 2);
  flush();
  assert.ok(ov.every((x) => x.visible && x.protection), "0x11 подтверждён — показана");
  mod.setBroadcasting(false);
  assert.ok(ov.every((x) => !x.protection && x.visible), "трансляция кончилась, Moonlight идёт — защита снова снята");
  // Стрим Sunshine начался, пока помощник ещё не ответил на protect, — поздний ответ защиту не возвращает.
  child.stdout.emit("data", '{"sun":0}\n');
  assert.ok(ov.every((x) => x.protection));
  child.stdout.emit("data", '{"sun":1}\n');
  flush();
  assert.ok(ov.every((x) => !x.protection && x.visible), "поздний ответ помощника не включает защиту обратно");
  mod.dispose();
});

test("fix2: трансляция, а исключение не встаёт — зима спрятана и в Moonlight; кончилась — видна в Moonlight", async () => {
  const w = make({ affinity: "0x0" });
  await enable(w);
  const child = w.children[0];
  child.stdout.emit("data", '{"sun":1}\n');
  assert.ok(live(w.wins).every((x) => x.visible && !x.protection));
  w.mod.setBroadcasting(true);
  assert.ok(live(w.wins).every((x) => !x.visible), "в трансляцию не попадает");
  assert.ok(labels(w).includes("Трансляция: исключение из захвата не подтвердилось — зима спрятана"), labels(w).join(" | "));
  w.mod.setBroadcasting(false);
  assert.ok(live(w.wins).every((x) => x.visible && !x.protection));
  assert.ok(labels(w).includes("Видна в Moonlight"));
  w.mod.dispose();
});

test("fix1: нет mu-winter.exe — строка в меню и в окне настроек", async () => {
  const w = make({ helperExists: false });
  await enable(w);
  const labels = w.mod.trayItems()[0].submenu.map((i) => i.label).filter(Boolean);
  assert.ok(labels.some((l) => l.startsWith("Помощник mu-winter.exe не найден")), labels.join(" | "));
  w.mod.dispose();
});

// win-shift: у пользователя (ПК через Moonlight) залипал Shift. setIgnoreMouseEvents(…, {forward:true}) ставит в главном
// потоке Share глобальный хук WH_MOUSE_LL — весь ввод системы, в том числе ввод Sunshine, ждал этот поток.
test("win-shift: оверлеи никогда не ставят forward (нет глобального хука мыши); курсор — от помощника", async () => {
  const w = make();
  await enable(w);
  const calls = [];
  for (const x of live(w.wins)) {
    const orig = x.setIgnoreMouseEvents.bind(x);
    x.setIgnoreMouseEvents = (v, o) => { calls.push(o); orig(v, o); };
  }
  const child = w.children[0];
  assert.ok(child.input.includes("cur 1\n"), "пока зима идёт, помощник шлёт курсор");
  const [first, second] = live(w.wins);
  w.ipc.on.get("winter:mouse")({ sender: first.webContents }, true);
  w.ipc.on.get("winter:mouse")({ sender: first.webContents }, false);
  first.emit("unresponsive");
  assert.ok(calls.length >= 2);
  assert.ok(calls.every((o) => !(o && o.forward)), "forward не ставится никогда");
  assert.ok(live(w.wins).every((x) => !x.forward));

  // Первый монитор: физически 0..3840 × 0..2160 при масштабе 1,5 → DIP 2560×1440; второй — с 3840, масштаб 1.
  child.stdout.emit("data", '{"cur":[1500,750]}\n');
  assert.deepEqual(first.sentOf("winter:pointer").at(-1), { x: 1000, y: 500 });
  assert.equal(second.sentOf("winter:pointer").length, 0, "курсор не на втором мониторе — ему ничего");
  child.stdout.emit("data", '{"cur":[4000,100]}\n');
  assert.equal(first.sentOf("winter:pointer").at(-1), null, "курсор ушёл с первого монитора");
  assert.deepEqual(second.sentOf("winter:pointer").at(-1), { x: 160, y: 100 });

  // Пауза — курсор помощнику не нужен.
  w.mod.trayItems()[0].submenu.find((i) => i.label === "Пауза").click();
  assert.ok(child.input.includes("cur 0\n"));
  assert.equal(second.sentOf("winter:pointer").at(-1), null);
  w.mod.dispose();
});

// Этап «Сервер» (server/rules.js → setSession): RDP — эко (30 к/с, без звука и зверей), пауза по выбору; отключённый сеанс — спрятана.
test("сеанс RDP: эко — performance eco в конфиге, звук молчит; пауза — пауза; отключён — оверлеи спрятаны; обратно — как было", async () => {
  const t = make();
  await enable(t);
  t.mod.trayItems()[0].submenu.find((i) => i.label === "Саундскейп").submenu.find((i) => i.label === "Звук").click();
  await tick();
  const [first] = live(t.wins);
  assert.equal(first.sentOf("winter:sound").at(-1).on, true);
  t.mod.setSession("eco");
  assert.equal(t.mod.state.state, "running");
  assert.equal(t.mod.state.performance, "eco");
  assert.equal(first.sentOf("winter:config").at(-1).state.performance, "eco", "оверлей получил эко — 30 к/с");
  assert.equal(first.sentOf("winter:sound").at(-1).on, false, "в RDP звук молчит");
  t.mod.setSession("pause");
  assert.deepEqual(t.mod.state, { state: "paused", reason: "rdp" });
  assert.ok(t.mod.trayItems()[0].submenu.some((i) => i.label === "Пауза в сеансе RDP"));
  t.mod.setSession("hide");
  assert.deepEqual(t.mod.state, { state: "paused", reason: "rdpDisconnected" });
  assert.equal(live(t.wins).length, 0, "смотреть некому — оверлеев нет");
  t.mod.setSession("normal");
  await tick(); await tick();
  assert.equal(t.mod.state.state, "running");
  assert.notEqual(t.mod.state.performance, "eco");
  assert.equal(live(t.wins).length, 2);
  t.mod.dispose();
});
