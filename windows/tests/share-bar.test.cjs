"use strict";
// Плашка транслирующего в MU Station (share-bar.js): скрыть и вернуть, что видно при скрытой, рисование, проверка
// состояния от страницы, права кнопок.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { EventEmitter } = require("node:events");
const { createShareBar, cleanState, isShown, placed, cleanSpot } = require("../share-bar");
const { createShield, parseAffinity } = require("../capture-shield");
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
    showInactive() { this.visible = true; this.shows = (this.shows || 0) + 1; } show() { this.visible = true; } hide() { this.visible = false; } isVisible() { return this.visible; }
    getBounds() { return this.bounds; } setBounds(b) { this.bounds = b; } isDestroyed() { return this.destroyed; }
    close() { if (!this.destroyed) { this.emit("close", { preventDefault() {} }); this.destroyed = true;
      for (const w of windows) if (w.parent === this) w.close(); this.emit("closed"); } } // Windows закрывает и дочерние
    get safe() { return this.sent.filter(([c]) => c === "bar:safe").at(-1)?.[1] === true; }
  }
  const electron = { BrowserWindow, ipcMain: { on: (n, f) => ipc.set(n, f) }, screen: { getPrimaryDisplay: () => world.displays[0], getAllDisplays: () => world.displays, getCursorScreenPoint: () => world.cursor,
      getDisplayNearestPoint: (p) => world.displays.find(({ bounds: b }) => p.x >= b.x && p.x < b.x + b.width && p.y >= b.y && p.y < b.y + b.height) || world.displays[0] }, nativeImage: { createFromPath: (p) => p },
    Menu: { buildFromTemplate: (m) => m },
    Tray: class { constructor() { trays.push(this); this.events = {}; } setToolTip() {} on(n, f) { this.events[n] = f; } setContextMenu(m) { this.menu = m; } destroy() { this.destroyed = true; } },
    globalShortcut: { register: (k, f) => { if (over.keyTaken) return false; keys.set(k, f); return true; }, unregister: (k) => keys.delete(k) } };
  const file = over.file || path.join(fs.mkdtempSync(path.join(os.tmpdir(), "mu-bar-")), "share-bar.json");
  // Что помощник видит на окне: по умолчанию защита встаёт, как просили.
  const world = { display: DISPLAY, displays: over.displays || [DISPLAY], cursor: { x: 0, y: 0 }, affinity: (win) => (win.protect ? 0x11 : 0), notes: [], copied: [], open: [{ id: "window:7:0", name: "Отчёт — Word" }, { id: "window:8:0", name: "Чат", on: true }] };
  const bar = createShareBar(electron, { t: i18n.translator("ru"), file, icon: "tray-live.png", command: (c) => commands.push(c), display: () => world.display, windowMonitor: () => 1,
    monitors: () => ({ list: [{ n: 1 }, { n: 2 }], current: world.display ? 1 : 0 }), allowMonitor: (n, id) => allowed.push(id ? [n, id] : n), windows: async () => world.open, audioApps: async () => ["discord.exe"], shield: createShield((win, done) => done(world.affinity(win)), over.verifyMs), notify: (n) => world.notes.push(n), copyText: (x) => world.copied.push(x), openWindow: () => commands.push("window") });
  const find = (name) => windows.filter((w) => !w.destroyed && w.file === name);
  return { bar, world, windows, ipc, keys, trays, commands, allowed, file,
    win: () => find("share-bar.html")[0], tools: () => find("share-bar.html")[1], canvas: () => find("share-draw.html")[0],
    begin() { bar.begin(); this.win().loaded(); },
    /** Мышью: взять в точке from, провести через points, отпустить. */
    drag(win, from, ...points) {
      const send = (phase) => ipc.get("bar:drag")({ sender: win.webContents }, phase);
      world.cursor = from; send("start");
      for (const p of points) { world.cursor = p; send("move"); }
      send("end");
    },
    press(act, arg, from = this.win()) { ipc.get("bar:act")({ sender: from.webContents }, act, arg); } };
}
const labels = (w) => w.bar.view().buttons.map((b) => b.label);

test("эфир начался: плашка на экране, исключена из захвата, значок «Эфир» и Win+Shift+E; кончился — ничего не остаётся", () => {
  const w = setup();
  w.begin(); w.bar.update(STATE);
  assert.ok(w.win().visible && w.win().protect && w.win().safe && w.win().opts.focusable === false);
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
  assert.equal(w.bar.view().details.title, "Не получилось переключить");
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
    { id: "", viewers: ["a b", ""], requests: 0, attempt: 0, attempts: 0, sound: false, monitors: false, muted: ["ok.exe"], switched: null });
});

test("размер плашки меняется вокруг середины и не выходит за экран", () => {
  assert.deepEqual(placed({ x: 0.5, y: 8 / 1040 }, { w: 600, h: 200 }, DISPLAY.workArea), { x: 660, y: 8, width: 600, height: 200 });
  assert.deepEqual(placed({ x: 0, y: 1 }, { w: 600, h: 48 }, DISPLAY.workArea), { x: 0, y: 992, width: 600, height: 48 });
});

test("фигуры холста и «Исчезает»", () => {
  assert.deepEqual(shape("rect", [0, 0], [10, 5]), [[0, 0], [10, 0], [10, 5], [0, 5], [0, 0]]);
  assert.deepEqual(shape("arrow", [0, 0], [100, 0]).slice(0, 2), [[0, 0], [100, 0]]);
  assert.equal(alphaAt({ fade: false, end: 0 }, 1e9), 1);
  assert.equal(alphaAt({ fade: true, end: 0 }, 2900), 1);
  assert.equal(alphaAt({ fade: true, end: 0 }, 3600), 0);
});

test("защита от захвата не встала: плашка спрятана, ведущему сказано; значок и сочетание пробуют снова", () => {
  for (const affinity of [0, 0x1, null]) {
    const w = setup(); w.world.affinity = () => affinity;
    w.begin(); w.bar.update(STATE);
    assert.ok(!w.win().visible && !w.win().safe, "содержимое не показано ни разу");
    assert.ok(!w.win().sent.some(([c, on]) => c === "bar:safe" && on));
    assert.deepEqual(w.world.notes, ["barUnsafe"], "один раз, а не на каждое обновление");
    assert.equal(w.win().shows, affinity === 0x1 ? 1 : 2, "старая Windows — без повторов");
    assert.match(w.trays[0].menu[0].label, /^Показать плашку/);
    w.world.affinity = () => 0x11;
    w.keys.get("Super+Shift+E")();
    assert.ok(w.win().visible && w.win().safe);
  }
});

test("защита слетела посреди эфира: содержимое убрано сразу; встала снова — вернулось, не встала — плашка спрятана", async () => {
  const w = setup({ verifyMs: 5 });
  w.begin(); w.bar.update(STATE);
  const answers = [0, 0x11];
  w.world.affinity = () => (answers.length ? answers.shift() : 0x11);
  await new Promise((r) => setTimeout(r, 30));
  assert.deepEqual(w.win().sent.filter(([c]) => c === "bar:safe").map(([, on]) => on), [false, true, false, true]);
  w.world.affinity = () => 0;
  await new Promise((r) => setTimeout(r, 30));
  assert.ok(!w.win().visible && !w.win().safe);
  assert.deepEqual(w.world.notes, ["barUnsafe"]);
  w.bar.end();
});

test("защита инструментов не встала: рисование не начинается, холст закрыт, плашка остаётся", () => {
  const w = setup();
  w.begin(); w.bar.update(STATE); w.world.affinity = (win) => (win === w.win() ? 0x11 : 0);
  w.press("draw"); w.tools().loaded();
  assert.equal(w.bar.state.drawing, false);
  assert.ok(!w.canvas() && !w.tools() && w.win().visible);
  assert.deepEqual(w.world.notes, ["toolsUnsafe"]);
});

test("ведущий сам сменил экран во время рисования: «Рисунок убран» остаётся и после ответа страницы", () => {
  const w = setup();
  w.begin(); w.bar.update(STATE); w.press("draw"); w.press("monitor", 2);
  w.bar.begin(); w.bar.update({ ...STATE, switched: 2 });
  assert.equal(w.bar.view().details.title, "Рисунок убран");
});

test("окно закрылось само: про него помощника больше не спрашивают", async () => {
  let asked = 0;
  const shield = createShield((win, done) => { assert.ok(!win.destroyed, "у закрытого окна нет номера"); asked++; done(0x11); }, 5);
  const win = { destroyed: false, isDestroyed() { return this.destroyed; } };
  shield.start(win, () => {});
  win.destroyed = true;
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(asked, 1);
});

test("ответ помощника о защите", () => {
  assert.equal(parseAffinity("affinity=0x11 err=5 exstyle=0x80088\n"), 0x11);
  assert.equal(parseAffinity("affinity=0x0 err=5"), 0);
  assert.equal(parseAffinity(""), null);
});

test("Alt+F4 на холсте не уносит плашку", () => {
  const w = setup();
  w.begin(); w.bar.update(STATE); w.press("draw"); w.tools().loaded();
  w.canvas().close();
  assert.ok(w.win() && !w.win().destroyed && w.win().visible);
  assert.equal(w.bar.state.drawing, false);
  w.win().close(); // окно всё-таки пропало — сочетание создаёт его заново
  w.keys.get("Super+Shift+E")(); w.win().loaded();
  assert.ok(w.win().visible);
});

test("запросы во время рисования: клики проходят сквозь холст к окну MU Station, рисунок остаётся", () => {
  const w = setup();
  w.begin(); w.bar.update({ ...STATE, requests: 1 }); w.press("draw");
  w.press("requests");
  assert.ok(w.canvas().ignoring && w.bar.state.drawing);
  assert.deepEqual(w.commands, ["window"]);
  w.press("tool", "pen", w.tools());
  w.trays[0].menu[1].click();
  assert.equal(w.canvas().ignoring, true);
});

test("экран сменили во время рисования: рисунок убран и сказано почему", () => {
  const w = setup();
  w.begin(); w.bar.update(STATE); w.press("draw"); w.bar.begin();
  assert.equal(w.bar.state.drawing, false);
  assert.equal(w.bar.view().details.title, "Рисунок убран");
  w.press("closeSection"); w.bar.begin();
  assert.equal(w.bar.view().details, null, "не рисовали — и говорить не о чем");
});

test("«Зрители»: ваш ID и «Скопировать ID»; старая страница ID не присылает — строки нет", () => {
  const w = setup();
  w.begin(); w.bar.update({ ...STATE, id: "4829173056" }); w.press("viewers");
  assert.equal(w.bar.view().details.rows[0].text, "Ваш ID: 482 917 3056");
  w.press("copyId"); assert.deepEqual(w.world.copied, ["4829173056"]);
  w.bar.update(STATE);
  assert.deepEqual(w.bar.view().details.rows.map((r) => r.text), ["Саша", "Марко"]);
});

test("подсказок в отдельных окнах нет: их увидели бы зрители", () => {
  assert.doesNotMatch(fs.readFileSync(path.join(__dirname, "../share-bar-page.js"), "utf8"), /\.title\s*=/);
});

test("«Сменить экран»: мониторы и чужие окна; выбранное окно — странице номером 60, только из показанного списка", async () => {
  const w = setup();
  w.begin(); w.bar.update(STATE);
  w.press("window", "window:7:0"); assert.deepEqual(w.commands, [], "список ещё не показан");
  w.press("screens");
  assert.equal(w.bar.view().details.rows[0].text, "Ищу открытые окна…");
  await new Promise(setImmediate);
  const { top, rows } = w.bar.view().details;
  assert.deepEqual(top.map((b) => b.label), ["Экран 1", "Экран 2"]);
  assert.deepEqual(rows.map((r) => r.label || r.text), ["Окна", "Отчёт — Word", "Чат"]);
  w.press("window", "window:99:0"); w.press("window", "window:8:0");
  assert.deepEqual(w.commands, [], "не из списка и уже показываемое — ничего не переключаем");
  w.press("screens"); await new Promise(setImmediate);
  w.press("window", "window:7:0");
  assert.deepEqual([w.allowed, w.commands], [[[60, "window:7:0"]], [{ type: "monitor", n: 60 }]]);
  w.world.display = null; w.bar.begin(); w.bar.update({ ...STATE, id: "4829173056", switched: 60 });
  assert.equal(w.bar.view().details, null, "переключилось");
  assert.ok(w.win().visible && w.win().safe, "плашка на месте и защищена");
  w.press("viewers"); assert.equal(w.bar.view().details.rows[0].text, "Ваш ID: 482 917 3056");
  w.press("draw"); assert.equal(w.bar.view().details.title, "Зрители не увидят рисунок");
});

test("окно выбрали во время рисования: рисунок убран, сказано, что в окне рисовать нельзя; обратно на экран — без подсказки", async () => {
  const w = setup();
  w.begin(); w.bar.update(STATE); w.press("draw"); w.press("screens"); await new Promise(setImmediate);
  w.press("window", "window:7:0");
  w.world.display = null; w.bar.begin(); w.bar.update({ ...STATE, switched: 60 });
  assert.equal(w.bar.state.drawing, false);
  assert.equal(w.bar.view().details.title, "Зрители не увидят рисунок");
  w.press("monitor", 2); w.world.display = DISPLAY; w.bar.begin(); w.bar.update({ ...STATE, switched: 2 });
  assert.equal(w.bar.view().details, null);
});

test("окно закрылось до переключения: сказано, что показываем прежнее; смена источника сразу перепроверяет защиту", async () => {
  const w = setup();
  w.begin(); w.bar.update(STATE); w.press("screens"); await new Promise(setImmediate);
  w.press("window", "window:7:0"); w.bar.update({ ...STATE, switched: 0 });
  assert.equal(w.bar.view().details.title, "Не получилось переключить");
  w.world.affinity = () => 0; w.bar.begin();
  assert.ok(!w.win().visible);
});

const SECOND = { id: 2, bounds: { x: 1920, y: 0, width: 2560, height: 1440 }, workArea: { x: 1920, y: 0, width: 2560, height: 1400 } };
const inside = (b, { workArea: a }) => b.x >= a.x && b.y >= a.y && b.x + b.width <= a.x + a.width && b.y + b.height <= a.y + a.height;

test("перетаскивание: плашка идёт за курсором, за край не выходит, место помнится до следующего эфира и после перезапуска", () => {
  const w = setup();
  w.begin();
  assert.deepEqual(w.win().bounds, { x: 710, y: 8, width: 500, height: 50 });
  w.drag(w.win(), { x: 730, y: 20 }, { x: 600, y: 200 }, { x: 530, y: 320 });
  assert.deepEqual(w.win().bounds, { x: 510, y: 308, width: 500, height: 50 });
  // Раскрылся раздел — растёт от того же места; закрылся — место прежнее.
  const size = (win, s) => w.ipc.get("bar:size")({ sender: win.webContents }, s);
  size(w.win(), { w: 560, h: 260 }); assert.deepEqual(w.win().bounds, { x: 480, y: 308, width: 560, height: 260 });
  size(w.win(), { w: 500, h: 50 }); assert.deepEqual(w.win().bounds, { x: 510, y: 308, width: 500, height: 50 });
  w.bar.end(); w.begin();
  assert.deepEqual(w.win().bounds, { x: 510, y: 308, width: 500, height: 50 }, "следующий эфир");
  const again = setup({ file: w.file }); again.begin();
  assert.deepEqual(again.win().bounds, { x: 510, y: 308, width: 500, height: 50 }, "после перезапуска");
  for (const far of [{ x: -900, y: -900 }, { x: 5000, y: 5000 }]) { again.drag(again.win(), { x: 520, y: 320 }, far); assert.ok(inside(again.win().bounds, DISPLAY), JSON.stringify(far)); }
  // У нижнего края раздел сдвигает плашку вверх, закрытый — возвращает вниз.
  const low = { ...again.win().bounds };
  const grow = (s) => again.ipc.get("bar:size")({ sender: again.win().webContents }, s);
  grow({ w: 500, h: 300 }); assert.ok(inside(again.win().bounds, DISPLAY));
  grow({ w: 500, h: 50 }); assert.deepEqual(again.win().bounds, low);
});

test("клик по плашке без движения места не запоминает; подсказка «Скрыть» и место хранятся вместе; кнопки работают", () => {
  const w = setup();
  w.begin();
  w.drag(w.win(), { x: 730, y: 20 }, { x: 730, y: 20 });
  assert.equal(fs.existsSync(w.file), false);
  w.drag(w.win(), { x: 730, y: 20 }, { x: 740, y: 40 });
  w.press("hide"); w.press("confirmHide");
  const saved = JSON.parse(fs.readFileSync(w.file, "utf8"));
  assert.ok(saved.explained === true && saved.bar.display === 1);
  w.press("stop"); assert.deepEqual(w.commands, [{ type: "stop" }]);
  // Чужое окно и движение без начала ничего не двигают.
  const before = { ...w.win().bounds }; w.world.cursor = { x: 5, y: 500 };
  w.ipc.get("bar:drag")({ sender: {} }, "start"); w.ipc.get("bar:drag")({ sender: w.win().webContents }, "move");
  assert.deepEqual(w.win().bounds, before);
});

test("мониторы: перетащили на второй; его отключили — на оставшемся; вернули — обратно; сменили масштаб — та же доля", async () => {
  const w = setup({ displays: [DISPLAY, SECOND] });
  w.begin();
  w.drag(w.win(), { x: 730, y: 20 }, { x: 3200, y: 700 });
  const there = { ...w.win().bounds };
  assert.ok(inside(there, SECOND));
  w.world.displays = [DISPLAY]; w.bar.displaysChanged();
  assert.ok(inside(w.win().bounds, DISPLAY));
  // Windows сама переставила окно позже — возвращаем.
  w.win().bounds = { x: 4000, y: 9, width: 500, height: 50 };
  await new Promise((r) => setTimeout(r, 750));
  assert.ok(inside(w.win().bounds, DISPLAY));
  w.world.displays = [DISPLAY, SECOND]; w.bar.displaysChanged();
  assert.deepEqual(w.win().bounds, there);
  // Масштаб 200 %: рабочая область в DIP вдвое меньше.
  const half = { ...SECOND, bounds: { x: 1920, y: 0, width: 1280, height: 720 }, workArea: { x: 1920, y: 0, width: 1280, height: 680 } };
  w.world.displays = [DISPLAY, half]; w.bar.displaysChanged();
  const b = w.win().bounds;
  assert.ok(inside(b, half) && Math.abs((b.x + b.width / 2 - 1920) / 1280 - (there.x + there.width / 2 - 1920) / 2560) < 0.001);
  w.bar.end();
});

test("«Сменить экран» неперетащенную плашку не двигает; инструменты рисования тоже тянутся; испорченное место — обычное", () => {
  const w = setup({ displays: [DISPLAY, SECOND] });
  w.begin(); w.world.display = SECOND; w.bar.begin();
  w.ipc.get("bar:size")({ sender: w.win().webContents }, { w: 520, h: 50 });
  assert.ok(inside(w.win().bounds, DISPLAY));
  w.world.display = DISPLAY; w.press("draw"); w.tools().loaded();
  assert.deepEqual(w.tools().bounds, { x: 710, y: 976, width: 500, height: 50 });
  w.drag(w.tools(), { x: 720, y: 980 }, { x: 420, y: 480 });
  assert.deepEqual(w.tools().bounds, { x: 410, y: 476, width: 500, height: 50 });
  for (const bad of [null, 1, {}, { display: 1, x: 2, y: 0 }, { display: "1", x: 0, y: 0 }, { display: 1, x: NaN, y: 0 }]) assert.equal(cleanSpot(bad), null);
  assert.deepEqual(cleanSpot({ display: 1, x: 0.2, y: 0, z: 9 }), { display: 1, x: 0.2, y: 0 });
});
