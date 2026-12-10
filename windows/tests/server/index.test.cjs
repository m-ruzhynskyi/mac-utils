"use strict";
// «Сервер» целиком (server/index.js): настройки, автозапуск, правила по сеансу, тихое обновление, трей, выход.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs"), os = require("os"), path = require("path");
const { EventEmitter } = require("events");
const Server = require("../../server");

function world(extra = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "server-"));
  if (extra.prefs) fs.writeFileSync(path.join(dir, "server.json"), JSON.stringify(extra.prefs));
  const w = { now: Date.now(), dir, logs: [], rules: [], pushes: 0, trays: 0, installs: [], quits: [], kids: [], windows: [], ipc: new Map(), logins: [], linked: false, peers: [], broadcasting: false, idle: 0 };
  class BrowserWindow extends EventEmitter {
    constructor(opts) { super(); this.opts = opts; this.webContents = Object.assign(new EventEmitter(), { setWindowOpenHandler() {} }); w.windows.push(this); }
    loadFile(f) { this.file = f; } isDestroyed() { return !!this.destroyed; } close() { if (!this.destroyed) { this.destroyed = true; this.emit("closed"); } }
    show() {} focus() {} isMinimized() { return false; }
  }
  const electron = { app: { getPath: () => dir, isPackaged: !!extra.packaged, setLoginItemSettings: (o) => w.logins.push(o) }, BrowserWindow,
    ipcMain: { on: (name, fn) => w.ipc.set(name, fn) }, powerMonitor: { getSystemIdleTime: () => w.idle } };
  const spawn = (file, args) => { const c = Object.assign(new EventEmitter(), { stdout: new EventEmitter(), stdin: { end() {} }, kill() {}, args }); w.kids.push(c); return c; };
  w.session = (d) => w.kids[0].stdout.emit("data", Buffer.from(JSON.stringify({ sid: 2, proto: 2, state: 0, locked: 0, w: 1920, h: 1080, rdpclip: 1, client: "MACBOOKAIR", addr: "100.64.0.7", ...d }) + "\n"));
  w.mod = Server.init(electron, { userData: dir, log: (l) => w.logs.push(l), helper: "mu-audio.exe", spawn, exists: () => true,
    peers: () => w.peers, broadcasting: () => w.broadcasting, linked: () => w.linked,
    onRules: (r) => w.rules.push(r), onStatusChange: () => w.pushes++, onTrayChange: () => w.trays++,
    install: (v) => w.installs.push(v), quitNow: (why) => w.quits.push(why), now: () => w.now,
    loadDeps: { cpus: () => [], totalmem: () => 8e9, freemem: () => 2e9, uptime: () => 10, statfs: () => ({ bavail: 1e6, bsize: 1000 }) } });
  return w;
}
const find = (items, label) => items.flatMap((i) => [i, ...(i.submenu || [])]).find((i) => i.label === label);

test("настройки по умолчанию: автозапуск вкл, обновления ночью, зима в RDP — эко; битый файл — по умолчанию", (t) => {
  const w = world();
  t.after(() => w.mod.dispose());
  assert.deepEqual(w.mod.prefs.data, Server.DEFAULTS);
  fs.writeFileSync(path.join(w.dir, "server.json"), "не json");
  assert.deepEqual(new Server.ServerPrefs(path.join(w.dir, "server.json")).data, Server.DEFAULTS);
  fs.writeFileSync(path.join(w.dir, "server.json"), JSON.stringify({ autostart: false, updates: "idle", winterRdp: "что-то" }));
  assert.deepEqual(new Server.ServerPrefs(path.join(w.dir, "server.json")).data, { autostart: false, updates: "idle", winterRdp: "eco" });
  assert.deepEqual(w.logins, [], "electron.exe в разработке в автозапуск не ставится");
});

test("автозапуск: только у установленного Share на Windows, с --autostart; запуск с ним — без главного окна", () => {
  const calls = [];
  const app = { isPackaged: true, setLoginItemSettings: (o) => calls.push(o) };
  assert.equal(Server.applyAutostart(app, true, { platform: "win32" }), true);
  assert.deepEqual(calls, [{ openAtLogin: true, enabled: true, name: "Mac Utils Share", path: process.execPath, args: ["--autostart"] }],
    "enabled — галочка в трее включает и в «Диспетчере задач»; name — тот, что убирает installer/autostart.nsh");
  assert.match(fs.readFileSync(path.join(__dirname, "../../installer/autostart.nsh"), "utf8"), new RegExp(`\\$\\{ifNot\\} \\$\\{isUpdated\\}[\\s\\S]*"${Server.LOGIN_NAME}"`));
  assert.equal(Server.applyAutostart(app, true, { platform: "darwin" }), false);
  assert.equal(Server.applyAutostart({ ...app, isPackaged: false }, true, { platform: "win32" }), false);
  assert.equal(Server.launchedAtLogin(["Share.exe", "--autostart"]), true);
  assert.equal(Server.launchedAtLogin(["Share.exe"]), false);
});

test("сеанс → правила: RDP с этого Mac — эко и буфер через RDP; отключили — спрятать; Mac сразу получает status", (t) => {
  const w = world();
  t.after(() => w.mod.dispose());
  w.peers = [{ name: "MacBook Air", address: "100.64.0.7" }];
  const before = w.pushes;
  w.session({});
  assert.deepEqual(w.rules.at(-1), { winter: "eco", clipboardViaRdp: true, broadcastBlocked: false, fromLinkedMac: true, remote: true });
  assert.ok(w.pushes > before, "status — сразу");
  const st = w.mod.extraStatus();
  assert.deepEqual(st.session, { kind: "rdp", state: "active", client: "MACBOOKAIR", fromLinkedMac: true, clipboardViaRdp: true, idleSec: 0 });
  assert.deepEqual(st.update, { pending: null, when: "night" });
  assert.deepEqual(Object.keys(st.load), ["cpu", "mem", "diskFreeGB", "uptime"]);
  w.session({ state: 4 });
  assert.deepEqual([w.rules.at(-1).winter, w.rules.at(-1).broadcastBlocked], ["hide", true]);
  assert.ok(find(w.mod.trayItems(), "Трансляция: подключите RDP"));
  // Mac ушёл со связи — «с этого Mac» больше не знаем.
  w.session({ state: 0 });
  w.peers = [];
  w.mod.refresh();
  assert.equal(w.rules.at(-1).clipboardViaRdp, false);
});

test("трей: строка сеанса, автозапуск, обновления и зима в RDP — выбор сохраняется и применяется", (t) => {
  const w = world();
  t.after(() => w.mod.dispose());
  w.session({});
  const items = w.mod.trayItems();
  assert.equal(items[0].label, "Сеанс RDP · 1920×1080");
  find(items, "Запускать при входе в Windows").click();
  assert.equal(w.mod.prefs.data.autostart, false);
  find(w.mod.trayItems(), "Только вручную").click();
  assert.equal(w.mod.planner.mode, "manual");
  find(w.mod.trayItems(), "Пауза").click();
  assert.equal(w.rules.at(-1).winter, "pause", "правило пересчитано сразу");
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(w.dir, "server.json"), "utf8")), { autostart: false, updates: "manual", winterRdp: "pause" });
});

test("скачанное обновление: строка и «Обновить сейчас» в трее, status.update — сразу; ставит install", (t) => {
  const w = world();
  t.after(() => w.mod.dispose());
  const before = w.pushes;
  w.mod.setUpdate({ version: "1.3.40" });
  assert.ok(w.pushes > before);
  assert.deepEqual(w.mod.extraStatus().update, { pending: "1.3.40", when: "night" });
  find(w.mod.trayItems(), "Обновить сейчас").click();
  assert.deepEqual(w.installs, ["1.3.40"]);
});

test("«Выйти»: без связанного Mac — сразу; со связанным — своё окно, ответ только из него", (t) => {
  const w = world();
  t.after(() => w.mod.dispose());
  w.mod.requestQuit("«Выйти» в трее");
  assert.deepEqual(w.quits, ["«Выйти» в трее"]);
  assert.equal(w.windows.length, 0);
  w.linked = true;
  w.mod.requestQuit("«Выйти» в трее");
  assert.equal(w.windows.length, 1);
  const win = w.windows[0];
  assert.match(win.file, /quit\.html$/);
  assert.equal(win.opts.webPreferences.contextIsolation, true);
  assert.equal(win.opts.webPreferences.sandbox, true);
  w.mod.requestQuit("«Выйти» в трее");
  assert.equal(w.windows.length, 1, "повторный «Выйти» — то же окно");
  w.ipc.get("server:quit")({ sender: {} }, true);
  assert.equal(w.quits.length, 1, "чужой отправитель не считается");
  w.ipc.get("server:quit")({ sender: win.webContents }, true);
  assert.deepEqual(w.quits, ["«Выйти» в трее", "«Выйти» в трее"]);
  assert.ok(win.destroyed);
});

test("страница окна выхода: CSP без инлайна, «Остаться» — по умолчанию", () => {
  const html = fs.readFileSync(path.join(__dirname, "../../server/quit.html"), "utf8");
  assert.match(html, /Content-Security-Policy" content="default-src 'none'; script-src 'self'; style-src 'self'"/);
  assert.match(html, /id="stay" autofocus/);
  assert.ok(!/onclick=|<script>/.test(html));
});

test("в коде сервера нет городов и личных названий", () => {
  const dir = path.join(__dirname, "../../server");
  for (const f of fs.readdirSync(dir)) assert.ok(!/ки[еї]в|kyiv|kiev/i.test(fs.readFileSync(path.join(dir, f), "utf8")), f);
});

test("автозапуск ставится только при первом запуске (нет server.json) — потом выбор «Диспетчера задач» не переписывается", (t) => {
  const first = world();
  t.after(() => first.mod.dispose());
  assert.ok(first.logs.some((l) => /первый запуск — автозапуск вкл/.test(l)));
  assert.ok(fs.existsSync(path.join(first.dir, "server.json")), "файл записан — второй запуск уже не первый");
  const second = world({ prefs: Server.DEFAULTS });
  t.after(() => second.mod.dispose());
  assert.ok(!second.logs.some((l) => /первый запуск/.test(l)));
});

test("тихая установка: не чаще раза в 30 мин для той же версии; после неё — перезапуск без окна (флаг одноразовый)", (t) => {
  const w = world({ prefs: { ...Server.DEFAULTS, updates: "idle" } });
  t.after(() => w.mod.dispose());
  w.session({ state: 4 });
  w.mod.setUpdate({ version: "1.3.40" });
  w.mod.tick();
  w.now += 6 * 60_000;
  w.mod.tick();
  assert.deepEqual(w.installs, ["1.3.40"]);
  const until = JSON.parse(fs.readFileSync(path.join(w.dir, "server.json"), "utf8")).quietStartUntil;
  assert.ok(until > w.now);
  w.now += 60_000; w.mod.tick();
  assert.deepEqual(w.installs, ["1.3.40"], "Share не вышел (установка не прошла) — не повторяем каждую минуту");
  w.now += Server.RETRY_INSTALL_MS; w.mod.tick();
  assert.deepEqual(w.installs, ["1.3.40", "1.3.40"]);
  assert.equal(Server.consumeQuietStart(w.dir, until - 1000), true);
  assert.equal(Server.consumeQuietStart(w.dir, until - 1000), false, "одноразовый");
  assert.equal(JSON.parse(fs.readFileSync(path.join(w.dir, "server.json"), "utf8")).updates, "idle", "остальные настройки на месте");
  fs.writeFileSync(path.join(w.dir, "server.json"), JSON.stringify({ quietStartUntil: 5 }));
  assert.equal(Server.consumeQuietStart(w.dir, 10), false, "просрочен — окно как обычно");
  assert.equal(Server.consumeQuietStart(fs.mkdtempSync(path.join(os.tmpdir(), "q-")), 10), false);
});
