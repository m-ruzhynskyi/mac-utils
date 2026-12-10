// Переводы «Удалённых подключений» (windows/i18n/remote): одинаковые ключи у uk/en/ru, нет пустых значений, формы мн. числа полные,
// подстановки {имя} совпадают; в разметке и коде окна нет русского текста мимо словаря; ключи из кода есть в словаре; трей и тосты
// main собираются на текущем языке, окна перезагружаются при смене языка. Двойники Electron: ничего не запускается.
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const i18n = require("../../i18n");

const ROOT = path.join(__dirname, "..", "..");
const REMOTE = path.join(ROOT, "remote");
const UI = path.join(REMOTE, "ui");
const D = Object.fromEntries(["ru", "uk", "en"].map((l) => [l, require(`../../i18n/remote/${l}.js`)]));
const CYR = /[А-Яа-яЁёІіЇїЄєҐґ]/;
const placeholders = (v) => [...new Set(JSON.stringify(v).match(/\{\w+\}/g) || [])].sort();

test("словари: один и тот же набор ключей remote.* у ru, uk и en; значения не пустые; формы мн. числа полные", () => {
  const keys = Object.keys(D.ru).sort();
  assert.ok(keys.length > 250, `ключей: ${keys.length}`);
  for (const lang of ["uk", "en"]) assert.deepEqual(Object.keys(D[lang]).sort(), keys, `ключи ${lang} = ru`);
  for (const [lang, dict] of Object.entries(D)) {
    for (const [key, value] of Object.entries(dict)) {
      assert.ok(key.startsWith("remote."), `${lang}: ${key} вне области`);
      if (value && typeof value === "object") {
        const forms = lang === "en" ? ["one", "other"] : ["one", "few", "many", "other"];
        assert.deepEqual(Object.keys(value).sort(), forms.sort(), `${lang}: ${key} — формы`);
        for (const f of forms) assert.ok(String(value[f]).trim(), `${lang}: ${key}.${f} пусто`);
      } else {
        assert.equal(typeof value, "string", `${lang}: ${key}`);
        assert.ok(value.trim(), `${lang}: ${key} пусто`);
      }
    }
  }
});

test("словари: подстановки {имя} те же, что в русском; украинский — с апострофом ’, английский — без кириллицы", () => {
  for (const key of Object.keys(D.ru)) {
    for (const lang of ["uk", "en"]) assert.deepEqual(placeholders(D[lang][key]), placeholders(D.ru[key]), `${lang}: ${key}`);
    assert.ok(!/['ʼ]/.test(JSON.stringify(D.uk[key]).replace(/\\"/g, "")), `uk: ${key} — апостроф только ’`);
    assert.ok(!CYR.test(JSON.stringify(D.en[key])), `en: ${key} — кириллица`);
  }
});

test("формы мн. числа и подстановки через i18n.translator", () => {
  assert.equal(i18n.translator("ru")("remote.steps.title", { n: 1 }), "КАК ПОДКЛЮЧИТЬСЯ · 1 ШАГ");
  assert.equal(i18n.translator("ru")("remote.steps.title", { n: 2 }), "КАК ПОДКЛЮЧИТЬСЯ · 2 ШАГА");
  assert.equal(i18n.translator("uk")("remote.steps.title", { n: 5 }), "ЯК ПІДКЛЮЧИТИСЯ · 5 КРОКІВ");
  assert.equal(i18n.translator("en")("remote.steps.title", { n: 2 }), "HOW TO CONNECT · 2 STEPS");
  assert.equal(i18n.translator("en")("remote.connect.passwordSentDetail", { program: "AnyDesk", name: "PC-1" }),
    "AnyDesk is connecting to PC-1 — continue in the AnyDesk window");
  const page = i18n.pageDict("remote", "uk");
  assert.equal(page.lang, "uk");
  assert.ok(Object.keys(page.strings).every((k) => k.startsWith("remote.")));
  assert.equal(page.strings["remote.title"], "Віддалені підключення");
});

// Комментарии убираются: /* … */ и «// …» (в этом коде комментарий всегда после пробела или с начала строки).
const code = (file) => fs.readFileSync(file, "utf8").replace(/\r\n/g, "\n").replace(/\/\*[\s\S]*?\*\//g, "")
  .split(/\r?\n/).map((line) => line.replace(/(^|\s)\/\/\s.*$/, "")).join("\n");
// Единственная кириллица в коде окна — значение для файла: «Другое» пишется в колонку «Программа» как есть (формат файла, не текст).
const DATA_VALUES = [/\[tr\("remote\.filter\.other"\), "Другое"\]/g];

test("окно: в разметке и коде нет русского текста мимо словаря; preload отдаёт window.i18n; <html lang> — язык окна", () => {
  for (const f of ["remote.html", "hud.html"]) {
    const html = fs.readFileSync(path.join(UI, f), "utf8").replace(/<!--[\s\S]*?-->/g, "");
    const bad = html.split("\n").filter((l) => CYR.test(l));
    assert.deepEqual(bad, [], `${f}: кириллица в разметке`);
  }
  for (const f of ["remote.js", "hud.js", "preload.js", "hud-preload.js"]) {
    let src = code(path.join(UI, f));
    for (const re of DATA_VALUES) src = src.replace(re, "");
    const bad = src.split("\n").filter((l) => CYR.test(l));
    assert.deepEqual(bad, [], `${f}: кириллица вне комментариев`);
  }
  const js = fs.readFileSync(path.join(UI, "remote.js"), "utf8");
  assert.match(js, /const I18N = window\.i18n \|\| \{ lang: "ru", t: \(key\) => key \};/, "нет window.i18n — окно не падает");
  assert.match(js, /document\.documentElement\.lang = I18N\.lang;/);
  const preload = fs.readFileSync(path.join(UI, "preload.js"), "utf8");
  assert.match(preload, /ipcRenderer\.sendSync\("i18n:dict", "remote"\)/);
  assert.match(preload, /exposeInMainWorld\("i18n"/);
});

test("ключи из кода есть в словаре (окно, разметка, main)", () => {
  const used = new Set();
  const html = fs.readFileSync(path.join(UI, "remote.html"), "utf8");
  for (const m of html.matchAll(/data-i18n="([^"]+)"/g)) used.add(m[1]);
  for (const m of html.matchAll(/data-i18n-attr="([^"]+)"/g)) for (const pair of m[1].split(";")) used.add(pair.split(":")[1].trim());
  const files = [path.join(UI, "remote.js"), ...fs.readdirSync(REMOTE).filter((f) => f.endsWith(".js")).map((f) => path.join(REMOTE, f))];
  for (const f of files) for (const m of fs.readFileSync(f, "utf8").matchAll(/"(remote\.[A-Za-z0-9_.]+[A-Za-z0-9])"/g)) if (!/\.(html|js|css)$/.test(m[1])) used.add(m[1]);   // не имена файлов
  // Ключи, собранные из кода по шаблону `remote.<группа>.${код}`.
  const expand = { "remote.empty.%.title": ["noFile", "unavailable", "locked", "type", "tooLarge", "noSheet", "missingColumns", "corrupt"],
    "remote.empty.%.body": ["noFile", "unavailable", "locked", "type", "tooLarge", "noSheet", "missingColumns", "corrupt"],
    "remote.skip.%": ["missingName", "missingID", "invalidID", "unknownProgram", "aliasNotSupported"],
    "remote.field.%": ["name", "id", "password", "group", "tags", "note", "program", "account", "accountPassword", "access", "contacts"],
    "remote.section.%": ["favorites", "recents", "results", "ungrouped"],
    "remote.accounts.hint.%": ["windows", "server", "router", "vpn"],
    "remote.editError.%": ["missingName", "missingID", "invalidID", "unknownProgram", "aliasNotSupported", "gone", "writeFailed", "corrupt", "xlsxReadOnly"] };
  for (const [tpl, codes] of Object.entries(expand)) for (const c of codes) used.add(tpl.replace("%", c));
  const missing = [...used].filter((k) => !Object.hasOwn(D.ru, k));
  assert.deepEqual(missing, [], "ключи без перевода");
  assert.ok(used.size > 250, `использовано ключей: ${used.size}`);
});

// ---------- main: трей, тосты, перезагрузка окон на смене языка ----------
function fakeElectron() {
  const windows = [], trays = [];
  class BrowserWindow {
    constructor(opts) { this.opts = opts; windows.push(this); this.reloads = 0; this.handlers = {};
      this.webContents = { send() {}, on() {}, setWindowOpenHandler() {}, reload: () => { this.reloads++; }, isDestroyed: () => false }; }
    loadFile(file, o) { this.file = path.basename(file); this.hash = o?.hash; }
    on(e, fn) { this.handlers[e] = fn; } once(e, fn) { this.handlers[`once:${e}`] = fn; }
    isDestroyed() { return false; } isMinimized() { return false; }
    show() {} hide() {} focus() {} restore() {} setBounds() {} setAlwaysOnTop() {} showInactive() {}
  }
  class Tray { constructor() { this.balloons = []; trays.push(this); } setToolTip(t) { this.tip = t; } on() {} setContextMenu(m) { this.menu = m; } destroy() {}
    displayBalloon(o) { this.balloons.push(o); } }
  return { windows, trays, electron: {
    app: { getPath: () => os.tmpdir() }, BrowserWindow, Tray,
    Menu: { buildFromTemplate: (t) => t, getApplicationMenu: () => null, setApplicationMenu() {} },
    MenuItem: class { constructor(o) { Object.assign(this, o); } },
    globalShortcut: { register: () => true, unregister() {}, unregisterAll() {} },
    ipcMain: { handle() {}, on() {} },
    shell: { openPath() {}, openExternal() {} },
    dialog: { showOpenDialog: async () => ({ canceled: true, filePaths: [] }) },
    nativeImage: { createFromPath: () => ({ resize: () => ({}) }), createEmpty: () => ({}) },
    screen: { getPrimaryDisplay: () => ({ workArea: { x: 0, y: 0, width: 1920, height: 1040 } }), getCursorScreenPoint: () => ({ x: 0, y: 0 }),
      getDisplayNearestPoint: () => ({ workArea: { x: 0, y: 0, width: 1920, height: 1040 } }) },
  } };
}

test("main: трей, подсказка и тосты — на текущем языке; окно списка перезагружается при смене языка", async (t) => {
  const { init } = require("../../remote");
  const { MESSAGES } = require("../../remote/connect");
  t.after(() => i18n.setLang("ru"));
  i18n.setLang("en");
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "rc-i18n-"));
  const fake = fakeElectron();
  const rc = init(fake.electron, { userData: dir, icon: "icon.png", locator: { candidates: () => [], refresh: async () => false, trusted: () => false, verify: async () => false } });
  try {
    assert.deepEqual(fake.trays[0].menu.filter((i) => i.label).map((i) => i.label), ["Choose file…", "Create .xlsx template…", "Create .xml template…", "Open list…"]);
    assert.equal(fake.trays[0].tip, "MU Station · Remote connections");
    assert.deepEqual(fake.trays[0].balloons.map((b) => b.title), ["Remote connections"]);
    assert.match(fake.trays[0].balloons[0].content, /^Connections: .+ or the tray icon$/);
    assert.equal(MESSAGES.notInstalled("anyDesk").title, "AnyDesk not found");
    assert.equal(MESSAGES.gone().actions[0].label, "Close");
    rc.openWindow();
    const win = fake.windows.find((w) => w.file === "remote.html" && !w.hash);
    assert.equal(win.opts.title, "MU Station · Remote connections");
    i18n.setLang("uk");
    assert.equal(win.reloads, 1, "окно списка перезагружено — preload возьмёт украинский словарь");
    assert.equal(MESSAGES.gone().title, "Цього запису у файлі вже немає");
  } finally {
    await rc.dispose?.();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
