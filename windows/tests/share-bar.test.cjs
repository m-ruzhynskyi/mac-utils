"use strict";
// Плашка транслирующего в MU Station (share-bar.js): скрыть и вернуть, что видно при скрытой, рисование, проверка
// состояния от страницы, права кнопок.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { EventEmitter } = require("node:events");
const { createShareBar, cleanState, isShown, resized } = require("../share-bar");
const { shape, alphaAt } = require("../share-draw-page");
const i18n = require("../i18n");

const DISPLAY = { id: 1, bounds: { x: 0, y: 0, width: 1920, height: 1080 }, workArea: { x: 0, y: 0, width: 1920, height: 1040 } };
const STATE = { viewers: ["Саша", "Марко"], requests: 0, attempt: 0, attempts: 7, sound: true, monitors: true, muted: [], switched: null };

function setup(over = {}) {
  const windows = [], ipc = new Map(), keys = new Map(), trays = [], commands = [], allowed = [];
  class BrowserWindow extends EventEmitter {
    constructor(opts) {
      super();
      Object.assign(this, { opts, visible: false, destroyed: false, sent: [], protect: false, bounds: { x: opts.x, y: opts.y, width: opts.width, height: opts.height } });
      this.webContents = Object.assign(new EventEmitter(), { send: (...a) => this.sent.push(a) });
      windows.push(this);
    }
    loadFile(file) { this.file = path.basename(file); return Promise.resolve(); }
    loaded() { this.webContents.emit("did-finish-load"); ipc.get("bar:size")({ sender: this.webContents }, { w: 500, h: 50 }); }
    setAlwaysOnTop() {} setContentProtection(on) { this.protect = on; } setIgnoreMouseEvents(on) { this.ignoring = on; } setParentWindow(w) { this.parent = w; }
    showInactive() { this.visible = true; } show() { this.visible = true; } hide() { this.visible = false; } isVisible() { return this.visible; }
    getBounds() { return this.bounds; } setBounds(b) { this.bounds = b; } isDestroyed() { return this.destroyed; }
    close() { if (!this.destroyed) { this.destroyed = true; this.emit("closed"); } }
  }
  const electron = { BrowserWindow, ipcMain: { on: (n, f) => ipc.set(n, f) }, screen: { getPrimaryDisplay: () => DISPLAY }, nativeImage: { createFromPath: (p) => p },
    Menu: { buildFromTemplate: (m) => m },
    Tray: class { constructor() { trays.push(this); this.events = {}; } setToolTip() {} on(n, f) { this.events[n] = f; } setContextMenu(m) { this.menu = m; } destroy() { this.destroyed = true; } },
    globalShortcut: { register: (k, f) => { if (over.keyTaken) return false; keys.set(k, f); return true; }, unregister: (k) => keys.delete(k) } };
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "mu-bar-")), "share-bar.json");
  const world = { display: DISPLAY };
  const bar = createShareBar(electron, { t: i18n.translator("ru"), file, icon: "tray-live.png", command: (c) => commands.push(c), display: () => world.display, windowMonitor: () => 1,
    monitors: () => ({ list: [{ n: 1 }, { n: 2 }], current: world.display ? 1 : 0 }), allowMonitor: (n) => allowed.push(n), audioApps: async () => ["discord.exe"], openWindow: () => commands.push("window") });
  const find = (name) => windows.filter((w) => !w.destroyed && w.file === name);
  return { bar, world, windows, ipc, keys, trays, commands, allowed, file,
    win: () => find("share-bar.html")[0], tools: () => find("share-bar.html")[1], canvas: () => find("share-draw.html")[0],
    begin() { bar.begin(); this.win().loaded(); },
    press(act, arg, from = this.win()) { ipc.get("bar:act")({ sender: from.webContents }, act, arg); } };
}
const labels = (w) => w.bar.view().buttons.map((b) => b.label);

test("эфир начался: плашка на экране, исключена из захвата, значок «Эфир» и Win+Shift+E; кончился — ничего не остаётся", () => {
  const w = setup();
  w.begin(); w.bar.update(STATE);
  assert.ok(w.win().visible && w.win().protect && w.win().opts.focusable === false);
  assert.equal(w.bar.view().title, "Вас видят: 2");
  assert.deepEqual(labels(w), ["Рисовать", "Зрители", "Сменить экран", "Звук", "Скрыть", "Завершить"]);
  assert.deepEqual([...w.keys.keys()], ["Super+Shift+E"]);
  w.press("stop");
  assert.deepEqual(w.commands, [{ type: "stop" }]);
  w.bar.end();
  assert.ok(w.windows.every((x) => x.destroyed) && w.trays[0].destroyed && w.keys.size === 0);
});

test("«Скрыть»: первый раз — подсказка с сочетанием, потом сразу; значок остаётся; вернуть — клавишей, кликом, из меню", () => {
  const w = setup();
  w.begin(); w.bar.update(STATE);
  w.press("hide");
  assert.ok(w.win().visible, "сначала подсказка");
  assert.match(w.bar.view().details.text, /значок «Эфир» в трее или Win\+Shift\+E/);
  w.press("confirmHide");
  assert.equal(w.win().visible, false);
  assert.ok(!w.trays[0].destroyed);
  assert.match(w.trays[0].menu[0].label, /^Показать плашку/);
  w.keys.get("Super+Shift+E")(); assert.ok(w.win().visible);
  w.keys.get("Super+Shift+E")(); assert.equal(w.win().visible, false, "второй раз — без вопроса");
  w.trays[0].events.click(); assert.ok(w.win().visible);
  w.press("hide"); w.trays[0].menu[0].click(); assert.ok(w.win().visible);
  assert.deepEqual(JSON.parse(fs.readFileSync(w.file, "utf8")), { explained: true });
});

test("сочетание занято другой программой — подсказка называет только значок", () => {
  const w = setup({ keyTaken: true });
  w.begin(); w.press("hide");
  assert.equal(w.bar.view().details.text, "Трансляция продолжится. Вернуть плашку: значок «Эфир» в трее.");
});

test("скрыта до конца этой трансляции; обрыв связи виден и при скрытой, потом плашка снова пропадает", () => {
  const w = setup();
  w.begin(); w.press("hide"); w.press("confirmHide");
  w.bar.update({ ...STATE, attempt: 3 });
  assert.ok(w.win().visible);
  assert.equal(w.bar.view().title, "Нет связи. Пробую снова, 3 из 7");
  assert.deepEqual(labels(w), ["Завершить"]);
  w.bar.update(STATE);
  assert.equal(w.win().visible, false);
  w.bar.end(); w.begin();
  assert.ok(w.win().visible, "новая трансляция — плашка на месте");
  assert.equal(isShown({ live: false, hidden: false, attempt: 1 }), false);
});

test("старая страница ретранслятора (состояния нет): рисовать, скрыть и завершить работают", () => {
  const w = setup();
  w.begin();
  assert.equal(w.bar.view().title, "Эфир");
  assert.deepEqual(labels(w), ["Рисовать", "Скрыть", "Завершить"]);
});

test("рисование: холст виден зрителям, панель инструментов — нет; «Мышь» пропускает клики; конец эфира закрывает всё", () => {
  const w = setup();
  w.begin(); w.bar.update(STATE); w.press("draw");
  const canvas = w.canvas(), tools = w.tools();
  canvas.webContents.emit("did-finish-load"); tools.loaded();
  assert.ok(canvas.visible && !canvas.protect, "холст — часть картинки");
  assert.ok(tools.visible && tools.protect);
  assert.ok(tools.parent === canvas && w.win().parent === canvas, "всегда над холстом");
  assert.deepEqual(w.bar.toolsView().tools.map((t) => t.label), ["Мышь", "Перо", "Маркер", "Стрелка", "Рамка"]);
  w.press("tool", "mouse", tools); assert.equal(canvas.ignoring, true);
  w.press("tool", "arrow", tools); assert.equal(canvas.ignoring, false);
  w.press("tool", "лазер", tools); assert.equal(w.bar.state.pen.tool, "arrow");
  w.press("undo", undefined, tools); assert.equal(canvas.sent.at(-1)[0], "draw:undo");
  w.press("done", undefined, tools);
  assert.ok(canvas.destroyed && tools.destroyed && !w.win().destroyed && w.win().parent === null, "плашка остаётся");
  w.press("draw");
  w.canvas().webContents.emit("before-input-event", { preventDefault() {} }, { type: "keyDown", key: "Escape" });
  assert.equal(w.bar.state.drawing, false);
  w.press("draw"); w.bar.end();
  assert.ok(w.windows.every((x) => x.destroyed));
});

test("показывают окно: «Рисовать» объясняет и предлагает весь экран; рисовать начинаем после переключения", () => {
  const w = setup();
  w.world.display = null;
  w.begin(); w.bar.update(STATE); w.press("draw");
  assert.equal(w.bar.state.drawing, false);
  assert.equal(w.bar.view().details.title, "Зрители не увидят рисунок");
  w.press("wholeScreen");
  assert.deepEqual(w.allowed, [1]);
  assert.deepEqual(w.commands, [{ type: "monitor", n: 1 }]);
  w.world.display = DISPLAY; w.bar.begin(); // захват перешёл на экран
  w.bar.update({ ...STATE, switched: 1 });
  assert.equal(w.bar.state.drawing, true);
  w.bar.update({ ...STATE, switched: 0 });
  assert.equal(w.bar.view().details.title, "Не получилось переключить экран");
});

test("звук и экран: только известные программы и мониторы; команда — странице", async () => {
  const w = setup();
  w.begin(); w.bar.update(STATE);
  w.press("sound"); await new Promise(setImmediate);
  assert.deepEqual(w.bar.view().details.rows.map((r) => [r.label, r.checked]), [["discord", true]]);
  w.press("mute", "чужая.exe"); w.press("mute", "discord.exe");
  assert.deepEqual(w.commands, [{ type: "mute", muted: ["discord.exe"] }]);
  w.press("monitor", 7); w.press("monitor", 2);
  assert.deepEqual(w.commands.slice(1), [{ type: "monitor", n: 2 }]);
});

test("кнопки — только из своих окон; состояние от страницы пересобирается", () => {
  const w = setup();
  w.begin();
  w.ipc.get("bar:act")({ sender: {} }, "stop"); w.press("constructor"); w.press("нет");
  assert.deepEqual(w.commands, []);
  assert.equal(cleanState("x"), null);
  assert.deepEqual(cleanState({ viewers: ["a\nb", 5], requests: -1, attempt: "3", muted: ["a/b", "ok.exe"], switched: 999, extra: 1 }),
    { viewers: ["a b", ""], requests: 0, attempt: 0, attempts: 0, sound: false, monitors: false, muted: ["ok.exe"], switched: null });
});

test("размер плашки меняется вокруг середины и не выходит за экран", () => {
  assert.deepEqual(resized({ x: 760, y: 8, width: 400, height: 48 }, { w: 600, h: 200 }, DISPLAY.workArea), { x: 660, y: 8, width: 600, height: 200 });
  assert.equal(resized({ x: -300, y: 8, width: 400, height: 48 }, { w: 600, h: 48 }, DISPLAY.workArea).x, 0);
});

test("фигуры холста и «Исчезает»", () => {
  assert.deepEqual(shape("rect", [0, 0], [10, 5]), [[0, 0], [10, 0], [10, 5], [0, 5], [0, 0]]);
  assert.deepEqual(shape("arrow", [0, 0], [100, 0]).slice(0, 2), [[0, 0], [100, 0]]);
  assert.equal(alphaAt({ fade: false, end: 0 }, 1e9), 1);
  assert.equal(alphaAt({ fade: true, end: 0 }, 2900), 1);
  assert.equal(alphaAt({ fade: true, end: 0 }, 3600), 0);
});
