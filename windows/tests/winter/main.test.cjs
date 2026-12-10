"use strict";
// «Зима», main-сторона без Electron: разбор строки mu-winter.exe, перевод рамок в DIP монитора, меню трея, файлы.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const os = require("os");
const path = require("path");
const G = require("../../winter/geometry");
const { winterMenu } = require("../../winter/menu");
const { JsonFile, normalizeScene } = require("../../winter/store");
const { defaultWinterSettings, normalizeWinterSettings } = require("../../winter/core/settings");
const { WinterScene } = require("../../winter/core/scene");

const line = (o) => JSON.stringify({ w: [], m: [], bars: [], autohide: 0, centered: 1, qu: 1, fg: 0, names: {}, ...o });

test("строка помощника: окна, панели, полный экран, программа впереди; мусор — null", () => {
  const p = G.parseHelperLine(line({ w: [[11, 40, 100, 50, 800, 600, 0], [12, 41, 0, 0, 0, 10, 0], "x"], bars: [[0, 1040, 1920, 40]], qu: 3, fg: 40, names: { 40: "Game.exe" } }));
  assert.equal(p.windows.length, 1, "окно нулевой ширины и мусор отброшены");
  assert.deepEqual(p.windows[0], { hwnd: 11, pid: 40, x: 100, y: 50, w: 800, h: 600, flags: 0 });
  assert.equal(G.fullscreenApp(p), true);
  assert.equal(G.frontmostExe(p), "Game.exe");
  assert.equal(G.fullscreenApp(G.parseHelperLine(line({ qu: 5 }))), false, "тихие часы — не полный экран");
  assert.equal(G.parseHelperLine("{oops"), null);
  assert.equal(G.parseHelperLine(JSON.stringify({ x: 1 })), null);
});

test("рамки → локальные DIP монитора 150 %; окно другого монитора не попадает; панель снизу", () => {
  const p = G.parseHelperLine(line({
    w: [[1, 7, 300, 150, 1200, 900, 1 | 2], [2, 8, 3000, 100, 500, 500, 0]],
    bars: [[0, 2088, 3840, 72], [3840, 1040, 1920, 40]], autohide: 0, centered: 1, names: { 7: "Excel.exe" },
  }));
  const display = { id: 5, bounds: { x: 0, y: 0, width: 2560, height: 1440 } };
  const phys = { x: 0, y: 0, width: 3840, height: 2160 };
  const r = G.forDisplay(p, display, phys);
  assert.equal(r.windows.length, 2, "второе окно задевает монитор (x 3000…3500)");
  assert.deepEqual(r.windows[0].frame, { x: 200, y: 100, w: 800, h: 600 });
  assert.equal(r.windows[0].exe, "Excel.exe");
  assert.equal(r.windows[0].topmost, true);
  assert.equal(r.windows[0].maximized, true);
  assert.deepEqual(r.taskbar, { frame: { x: 0, y: 1392, w: 2560, h: 48 }, edge: "bottom", autohide: false, centered: true });
  // второй монитор справа, 100 %
  const r2 = G.forDisplay(p, { id: 6, bounds: { x: 2560, y: 0, width: 1920, height: 1080 } }, { x: 3840, y: 0, width: 1920, height: 1080 });
  assert.equal(r2.windows.length, 0);
  assert.equal(r2.taskbar.edge, "bottom");
  assert.deepEqual(r2.taskbar.frame, { x: 0, y: 1040, w: 1920, h: 40 });
});

test("край панели задач: сверху, слева, справа", () => {
  const mon = { x: 0, y: 0, w: 1920, h: 1080 };
  assert.equal(G.barEdge({ x: 0, y: 0, w: 1920, h: 40 }, mon), "top");
  assert.equal(G.barEdge({ x: 0, y: 0, w: 60, h: 1080 }, mon), "left");
  assert.equal(G.barEdge({ x: 1860, y: 0, w: 60, h: 1080 }, mon), "right");
  assert.equal(G.barEdge({ x: 0, y: 1040, w: 1920, h: 40 }, mon), "bottom");
});

test("подпись монитора — номер, основной, физические пиксели; без имён устройств", () => {
  assert.equal(G.displayTitle({ id: 3, size: { width: 2560, height: 1440 }, scaleFactor: 1.5 }, 0, 3), "Монитор 1 · основной · 3840×2160");
  assert.equal(G.displayTitle({ id: 4, size: { width: 1920, height: 1080 }, scaleFactor: 1 }, 1, 3), "Монитор 2 · 1920×1080");
});

const labels = (items) => items.map((i) => i.type === "separator" ? "—" : i.label);

test("меню «Зима ›»: выключена — два пункта; включена — как в макете; причина паузы строкой", () => {
  const act = { toggle() {}, pause() {}, atmosphere() {}, set() {}, clearSnow() {}, openSettings() {} };
  const off = winterMenu({ state: "off" }, defaultWinterSettings(), act);
  assert.equal(off[0].label, "Зима");
  assert.deepEqual(labels(off[0].submenu), ["Включить зиму", "—", "Настройки зимы…"]);
  const s = { ...defaultWinterSettings(), enabled: true };
  const on = winterMenu({ state: "running", performance: "balance", calm: false }, s, act)[0].submenu;
  assert.deepEqual(labels(on), ["Включить зиму", "Пауза", "—", "Атмосфера", "Саундскейп", "Огни", "—", "Расчистить снег", "Обои…", "—", "Производительность", "Настройки зимы…"]);
  const paused = winterMenu({ state: "paused", reason: "fullscreen" }, s, act)[0].submenu;
  assert.equal(paused[2].label, "Пауза: игра или полноэкранная программа");
  assert.equal(paused[2].enabled, false);
  const perf = on.find((i) => i.label === "Производительность").submenu;
  assert.deepEqual(perf.map((i) => [i.label, i.checked]), [["Эко", false], ["Баланс", true], ["Максимум", false]]);
});

test("меню: клики зовут действия; пункты следующих этапов — после «Огни ›»; их сбой меню не ломает", () => {
  const calls = [];
  const act = { toggle: (v) => calls.push(["toggle", v]), pause: (v) => calls.push(["pause", v]), atmosphere: (n) => calls.push(["atm", n]),
    set: (p) => calls.push(["set", p]), clearSnow: () => calls.push(["clear"]), openSettings: () => calls.push(["open"]), extras: () => [{ label: "Добавить ёлку" }] };
  const s = { ...defaultWinterSettings(), enabled: true };
  const m = winterMenu({ state: "running" }, s, act)[0].submenu;
  assert.ok(labels(m).indexOf("Добавить ёлку") > labels(m).indexOf("Огни"));
  m.find((i) => i.label === "Пауза").click();
  m.find((i) => i.label === "Расчистить снег").click();
  m.find((i) => i.label === "Атмосфера").submenu.find((i) => i.label === "Метель").click();
  m.find((i) => i.label === "Огни").submenu.find((i) => i.label === "Холодные").click();
  assert.deepEqual(calls, [["pause", true], ["clear"], ["atm", "blizzard"], ["set", { palette: "cold" }]]);
  const broken = winterMenu({ state: "running" }, s, { ...act, extras: () => { throw new Error("x"); } })[0].submenu;
  assert.ok(labels(broken).includes("Расчистить снег"));
});

test("файл настроек: по умолчанию выключено; битый файл — значения по умолчанию; запись через rename", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "winter-"));
  const file = path.join(dir, "winter-settings.json");
  fs.writeFileSync(file, "{битый");
  const s = new JsonFile(file, normalizeWinterSettings);
  assert.equal(s.data.enabled, false);
  assert.equal(s.data.hideGarlandOverMaximized, true);
  s.set({ ...s.data, enabled: true, density: 9, palette: "neon", pauseApps: ["Moonlight.exe", 5] });
  const again = new JsonFile(file, normalizeWinterSettings);
  assert.equal(again.data.enabled, true);
  assert.equal(again.data.density, 5, "уровни — 1…5");
  assert.equal(again.data.palette, "warm", "неизвестное значение — по умолчанию");
  assert.deepEqual(again.data.pauseApps, ["Moonlight.exe"]);
  assert.equal(fs.existsSync(file + ".tmp"), false);
});

test("сцена: только числа по ключу дисплея; чужие ключи и мусор отбрасываются", () => {
  assert.deepEqual(normalizeScene({ displays: { 2779098405: { ground: 0.4, name: "x" }, "../evil": { ground: 1 }, 7: { ground: 9 } } }),
    { displays: { 2779098405: { ground: 0.4 }, 7: { ground: 1 } } });
  assert.deepEqual(normalizeScene(null), { displays: {} });
});

test("сугроб на панели задач: под развёрнутым окном — низкий, как над окном; без него — высокий", () => {
  const s = { ...defaultWinterSettings(), enabled: true };
  const sc = new WinterScene({ key: "1", w: 1280, h: 800 }, 9);
  const taskbar = { frame: { x: 0, y: 752, w: 1280, h: 48 }, edge: "bottom", autohide: false, centered: true };
  const rules = { noDriftApps: new Set(), showInCapture: false };
  sc.updateSurfaces({ windows: [], taskbar, settings: s, rules, now: 0 });
  assert.equal(sc.floor.kind, "bar");
  assert.equal(sc.floor.maxHeight, 30);
  sc.updateSurfaces({ windows: [{ id: 1, frame: { x: 0, y: 0, w: 1280, h: 752 }, maximized: true }], taskbar, settings: s, rules, now: 1 });
  assert.equal(sc.floor.maxHeight, 12);
  assert.equal(sc.windowDrifts.size, 0, "на развёрнутом окне сугроба нет");
  sc.updateSurfaces({ windows: [], taskbar, settings: s, rules, now: 2 });
  assert.equal(sc.floor.maxHeight, 30);
});

test("ревью #251: строки помощника {sun}/{mic}; полный экран — по мониторам; Sunshine — пауза с причиной", () => {
  assert.equal(G.parseSunLine('{"sun":1}'), true);
  assert.equal(G.parseSunLine('{"sun":0}'), false);
  assert.equal(G.parseSunLine('{"mic":1}'), null);
  const mons = [[0, 0, 1920, 1080], [1920, 0, 1920, 1080]];
  const p = (w, qu = 3) => G.parseHelperLine(line({ w, m: mons, qu }));
  assert.equal(G.fullscreenMonitors(p([[1, 1, 1920, 0, 1920, 1080, 0]], 1)), null, "не полный экран");
  assert.deepEqual(G.fullscreenMonitors(p([[1, 1, 1920, 0, 1920, 1080, 0], [2, 2, 100, 100, 800, 600, 0]])), [{ x: 1920, y: 0, w: 1920, h: 1080 }]);
  assert.equal(G.fullscreenMonitors(p([[2, 2, 100, 100, 800, 600, 0]])), "all", "игра D3D без окна на весь монитор — везде");
  assert.equal(G.fullscreenMonitors(p([[2, 2, 100, 100, 800, 600, 0]], 2)), null, "fix1: «занят» без окна на весь экран — не полный экран");
  assert.deepEqual(G.fullscreenMonitors(p([[1, 1, 1920, 0, 1920, 1080, 0]], 2)), [{ x: 1920, y: 0, w: 1920, h: 1080 }], "«занят» с окном на весь монитор — этот монитор");
  assert.equal(G.coveredBy([{ x: 1920, y: 0, w: 1920, h: 1080 }], { x: 1920, y: 0, width: 1920, height: 1080 }), true);
  assert.equal(G.coveredBy([{ x: 1920, y: 0, w: 1920, h: 1080 }], { x: 0, y: 0, width: 1920, height: 1080 }), false);
  const { winterState } = require("../../winter/core/policy");
  const s = { ...defaultWinterSettings(), enabled: true };
  assert.equal(winterState(s, { sunshine: true }).state, "running", "fix1: стрим Sunshine — не пауза");
});

test("win-shift: строка помощника {cur:[x,y]}", () => {
  assert.deepEqual(G.parseCurLine('{"cur":[-1920,40]}'), { x: -1920, y: 40 });
  assert.equal(G.parseCurLine('{"alt":1}'), null);
  assert.equal(G.parseCurLine('{"cur":[1]}'), null);
  assert.equal(G.parseCurLine('{"cur":"x"}'), null);
});

test("win-shift: в Share нет глобального хука мыши и нет отправки клавиш", () => {
  const fs = require("fs"), path = require("path");
  const root = path.join(__dirname, "..", "..");
  const files = [];
  const walk = (d) => { for (const e of fs.readdirSync(d, { withFileTypes: true })) {
    if (["node_modules", "dist", "tests", "bin", ".git"].includes(e.name)) continue;
    const p = path.join(d, e.name);
    if (e.isDirectory()) walk(p); else if (/\.(js|cjs|cpp|ps1)$/.test(e.name)) files.push(p);
  } };
  walk(root);
  const bad = [];
  for (const f of files) {
    const s = fs.readFileSync(f, "utf8");
    if (/forward\s*:\s*true/.test(s)) bad.push(`${path.relative(root, f)}: forward:true (глобальный хук WH_MOUSE_LL)`);
    if (/\b(SendInput|keybd_event|SetWindowsHookEx\s*\(\s*WH_KEYBOARD)/.test(s)) bad.push(`${path.relative(root, f)}: клавиатура`);
  }
  assert.deepEqual(bad, []);
});

test("политика: сеанс RDP (server/rules.js) — hide/pause после блокировки экрана, eco — только производительность; без поля — как раньше", () => {
  const { winterState, effectivePerformance, PAUSE_TITLES } = require("../../winter/core/policy");
  const s = { enabled: true, paused: false, pauseApps: [], pauseDuringBroadcast: true, overFullscreen: false, performance: "max" };
  assert.deepEqual(winterState(s, { session: "hide" }), { state: "paused", reason: "rdpDisconnected" });
  assert.deepEqual(winterState(s, { session: "pause" }), { state: "paused", reason: "rdp" });
  assert.deepEqual(winterState(s, { session: "hide", screenLocked: true }), { state: "paused", reason: "screenLocked" });
  assert.equal(winterState(s, { session: "eco" }).performance, "eco");
  assert.equal(winterState(s, {}).performance, "max");
  assert.equal(effectivePerformance(s, { session: "normal" }), "max");
  assert.ok(PAUSE_TITLES.rdp && PAUSE_TITLES.rdpDisconnected);
});
