"use strict";
// §7.2 «Папка под курсором»: что под курсором (Проводник, рабочий стол, прочее), запретные места, проверка записи,
// постоянный помощник mu-drop.exe (двойник процесса: никаких настоящих окон и помощников в тестах).
const test = require("node:test");
const assert = require("node:assert/strict");
const { EventEmitter } = require("events");
const { PassThrough } = require("stream");
const fs = require("fs");
const os = require("os");
const path = require("path");
const D = require("../../link/drop-target");

const ENV = { windir: "C:\\Windows", programFiles: ["C:\\Program Files", "C:\\Program Files (x86)"], programData: "C:\\ProgramData" };

test("classify: Проводник с папкой ФС — folder с именем; «Этот компьютер» и библиотеки — default; рабочий стол — desktop", () => {
  assert.deepEqual(D.classify({ cls: "CabinetWClass", path: "C:\\Users\\u\\Documents\\Звіти", name: "Звіти", drive: "Fixed" }),
    { kind: "folder", dir: "C:\\Users\\u\\Documents\\Звіти", folder: "Звіти", drive: "Fixed" });
  assert.equal(D.classify({ cls: "CabinetWClass", path: "::{20D04FE0-3AEA-1069-A2D8-08002B30309D}", name: "Этот компьютер" }).kind, "default");
  assert.equal(D.classify({ cls: "CabinetWClass", path: "", name: "" }).kind, "default");
  for (const cls of ["Progman", "WorkerW"]) assert.equal(D.classify({ cls, desktop: "C:\\Users\\u\\OneDrive\\Desktop", drive: "Fixed" }).kind, "desktop");
  assert.equal(D.classify({ cls: "Chrome_WidgetWin_1", desktop: "C:\\Users\\u\\Desktop" }).kind, "default", "другое окно — «С Mac»");
  assert.equal(D.classify(null).kind, "default");
  assert.equal(D.classify({ error: "boom", cls: "CabinetWClass", path: "C:\\x" }).kind, "default");
  assert.equal(D.classify({ cls: "CabinetWClass", path: "C:\\Users\\u\\Projects" }).folder, "Projects", "нет имени — последняя часть пути");
});

const KNOWN = { desktop: "C:\\Users\\u\\Desktop", documents: "C:\\Users\\u\\Documents", profile: "C:\\Users\\u",
  appData: "C:\\Users\\u\\AppData\\Roaming", localAppData: "C:\\Users\\u\\AppData\\Local",
  startup: "C:\\Users\\u\\AppData\\Roaming\\Microsoft\\Windows\\Start Menu\\Programs\\Startup",
  commonStartup: "C:\\ProgramData\\Microsoft\\Windows\\Start Menu\\Programs\\StartUp", windows: "C:\\Windows",
  programFiles: "C:\\Program Files", programFilesX86: "C:\\Program Files (x86)", programData: "C:\\ProgramData" };

test("forbidden: Windows, Program Files, ProgramData, AppData целиком, «Автозагрузка», корень диска, не Fixed, не путь ФС", () => {
  assert.equal(D.forbidden("C:\\Users\\u\\Documents", "Fixed", ENV, KNOWN), false);
  assert.equal(D.forbidden("C:\\Users\\u", "Fixed", ENV, KNOWN), false, "профиль — можно (структура пакета — в новую папку)");
  assert.equal(D.forbidden("D:\\Проекты\\Звіти", "Fixed", ENV, KNOWN), false);
  for (const bad of ["C:\\Windows", "c:\\windows\\System32", "C:\\Program Files\\App", "C:\\Program Files (x86)", "C:\\ProgramData\\x", "C:\\", "D:\\",
    "C:\\Users\\u\\AppData", "C:\\Users\\u\\AppData\\LocalLow\\x", "C:\\Users\\u\\AppData\\Local\\Microsoft\\WindowsApps",
    "C:\\Users\\u\\AppData\\Roaming\\Microsoft\\Windows\\Start Menu\\Programs\\Startup", "C:\\ProgramData\\Microsoft\\Windows\\Start Menu\\Programs\\StartUp"]) {
    assert.equal(D.forbidden(bad, "Fixed", ENV, KNOWN), true, bad);
  }
  assert.equal(D.forbidden("C:\\Windowsy\\ok", "Fixed", ENV, KNOWN), false, "только сама папка и внутри неё");
  for (const drive of ["Network", "Removable", "CDRom", "Ram", ""]) assert.equal(D.forbidden("E:\\Фото", drive, ENV, KNOWN), true, drive);
  assert.equal(D.forbidden("\\\\nas\\share\\x", "Network", ENV, KNOWN), true);
  assert.equal(D.forbidden("::{GUID}", "Fixed", ENV, KNOWN), true);
  // Без помощника (known пуст) — переменные Windows: AppData из %APPDATA% / %LOCALAPPDATA% / %USERPROFILE%.
  const env = D.envOf({ SystemRoot: "D:\\Win", ProgramFiles: "D:\\PF", "ProgramFiles(x86)": "D:\\PF86", ProgramData: "D:\\PD",
    APPDATA: "D:\\U\\AppData\\Roaming", LOCALAPPDATA: "D:\\U\\AppData\\Local", USERPROFILE: "D:\\U" });
  assert.deepEqual(env.programFiles, ["D:\\PF", "D:\\PF86"]);
  assert.equal(D.forbidden("D:\\U\\AppData\\LocalLow", "Fixed", env, {}), true);
  assert.equal(D.forbidden("D:\\U\\Documents", "Fixed", env, {}), false);
});

/** Двойник помощника для resolve: окно, атрибуты по пути, known. */
function helperOf(info, { attrs = {}, drive = "Fixed", known = KNOWN } = {}) {
  return { known, query: async () => info,
    attrs: async (p) => ({ attrs: Object.prototype.hasOwnProperty.call(attrs, p) ? attrs[p] : 0x10, drive }) };
}

test("resolve: путь разворачивается до настоящего (точка соединения в AppData — default); скрытая/системная папка на пути — default", async () => {
  const ok = async () => true;
  const same = async (p) => p;
  assert.deepEqual(await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "C:\\Users\\u\\Docs\\Звіти", name: "Звіти", drive: "Fixed" }), env: ENV, canWrite: ok, realpath: same }),
    { kind: "folder", dir: "C:\\Users\\u\\Docs\\Звіти", folder: "Звіти" });
  assert.deepEqual(await D.resolve({ helper: helperOf({ cls: "WorkerW", drive: "Fixed" }), env: ENV, canWrite: ok, realpath: same }),
    { kind: "desktop", dir: "C:\\Users\\u\\Desktop", folder: "" }, "рабочий стол — из known (OneDrive — как есть)");
  // Окно показывает «C:\Users\u\Ярлык», а это точка соединения на AppData\Roaming — запрет по настоящему пути.
  const junction = async (p) => (p === "C:\\Users\\u\\Ярлык" ? "C:\\Users\\u\\AppData\\Roaming\\Microsoft" : p);
  assert.equal((await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "C:\\Users\\u\\Ярлык", name: "Ярлык" }), env: ENV, canWrite: ok, realpath: junction })).kind, "default");
  // Префикс \\?\ от realpath.native не мешает.
  assert.equal((await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "C:\\Users\\u\\X", name: "X" }), env: ENV, canWrite: ok, realpath: async () => "\\\\?\\C:\\Users\\u\\X" })).dir, "C:\\Users\\u\\X");
  // Скрытая папка на пути (0x2) или системная (0x4) — default; корень диска («скрытый, системный» всегда) не считается.
  assert.equal((await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "C:\\Users\\u\\.cfg\\x", name: "x" }, { attrs: { "C:\\Users\\u\\.cfg": 0x12 } }), env: ENV, canWrite: ok, realpath: same })).kind, "default");
  assert.equal((await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "D:\\Sys\\x", name: "x" }, { attrs: { "D:\\Sys": 0x14 } }), env: ENV, canWrite: ok, realpath: same })).kind, "default");
  assert.equal((await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "C:\\Users\\u\\Фото", name: "Фото" }, { attrs: { "C:\\": 0x16 } }), env: ENV, canWrite: ok, realpath: same })).kind, "folder");
  // Настоящий путь — на сетевом диске (точка соединения на \\nas) — default.
  assert.equal((await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "C:\\Users\\u\\Фото", name: "Фото" }, { drive: "Network" }), env: ENV, canWrite: ok, realpath: same })).kind, "default");
  // Нет записи, запрет, ошибки помощника и realpath — default.
  assert.equal((await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "C:\\Users\\u\\RO", name: "RO" }), env: ENV, canWrite: async () => false, realpath: same })).kind, "default");
  assert.equal((await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "C:\\Program Files\\X", name: "X" }), env: ENV, canWrite: ok, realpath: same })).kind, "default");
  assert.equal((await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "C:\\x", name: "x" }), env: ENV, canWrite: ok, realpath: async () => { throw new Error("ENOENT"); } })).kind, "default");
  assert.equal((await D.resolve({ helper: { known: KNOWN, query: async () => { throw new Error("x"); }, attrs: async () => null }, env: ENV, canWrite: ok })).kind, "default");
  assert.equal((await D.resolve({ helper: helperOf(null), env: ENV, canWrite: ok })).kind, "default");
  assert.equal((await D.resolve({ helper: { known: KNOWN, query: async () => ({ cls: "CabinetWClass", path: "C:\\x\\y", name: "y" }), attrs: async () => null }, env: ENV, canWrite: ok, realpath: same })).kind, "default", "атрибутов нет — default");
  assert.equal((await D.resolve({ helper: null })).kind, "default");
});

test("ревью pc-files №2 (Р2-3): годится только разрешённое — папки пользователя и подпапки профиля; корень профиля, «.»/«_» в нём, другие диски — default", async () => {
  const ok = async () => true;
  const same = async (p) => p;
  const at = async (p, extra = {}) => (await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: p, name: path.win32.basename(p) }, extra), env: ENV, canWrite: ok, realpath: same }));
  assert.equal((await at("C:\\Users\\u\\Documents\\Отчёты")).kind, "folder");
  assert.equal((await at("C:\\Users\\u\\Projects\\site")).kind, "folder", "подпапка профиля");
  for (const p of ["C:\\Users\\u", "C:\\Users\\u\\.config", "C:\\Users\\u\\.config\\git", "C:\\Users\\u\\_vim", "C:\\tools", "D:\\Games\\x", "C:\\Users\\other\\Documents"]) {
    assert.equal((await at(p)).kind, "default", p);
  }
  // Папка пользователя перенаправлена (OneDrive, другой диск) — годится её дерево.
  const known = { ...KNOWN, documents: "D:\\OneDrive\\Документы", oneDrive: "D:\\OneDrive" };
  assert.equal((await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "D:\\OneDrive\\Документы\\Счета", name: "Счета" }, { known }), env: ENV, canWrite: ok, realpath: same })).kind, "folder");
  assert.equal((await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "D:\\OneDrive\\Фото", name: "Фото" }, { known }), env: ENV, canWrite: ok, realpath: same })).kind, "folder");
  // «Документы» — точка соединения на D:\Docs: разрешено по настоящему пути.
  const real = async (p) => (p === "C:\\Users\\u\\Documents" ? "D:\\Docs" : p);
  assert.equal((await D.resolve({ helper: helperOf({ cls: "CabinetWClass", path: "D:\\Docs\\x", name: "x" }), env: ENV, canWrite: ok, realpath: real })).kind, "folder");
  assert.equal(D.allowed("C:\\Users\\u\\AppData\\Local\\x", KNOWN), false);
  assert.equal(D.allowed("C:\\Users\\uu\\x", KNOWN), false, "соседний профиль с тем же началом имени — не профиль");
});

test("writable: проба записи (создать и удалить); папки нет или запись запрещена — false; кэш на 30 с", async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mu-drop-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  assert.equal(await D.writable(dir), true);
  assert.deepEqual(fs.readdirSync(dir), [], "пробный файл удалён");
  assert.equal(await D.writable(path.join(dir, "нет")), false);
  if (process.platform !== "win32" && process.getuid?.() !== 0) {
    const ro = path.join(dir, "ro"); fs.mkdirSync(ro); fs.chmodSync(ro, 0o555);
    const r = await D.writable(ro);
    fs.chmodSync(ro, 0o755);
    assert.equal(r, false, "нет права записи (ACL на Windows) — false, а не fs.access");
  }
  let checks = 0, now = 0;
  const cached = D.cachedWritable({ check: async () => { checks++; return true; }, now: () => now });
  await cached("C:\\A"); await cached("c:\\a\\"); now = 29_000; await cached("C:\\A");
  assert.equal(checks, 1, "та же папка в пределах 30 с — без новой пробы");
  now = 31_000; await cached("C:\\A");
  assert.equal(checks, 2);
});

/** Двойник mu-drop.exe watch: ready (через readyMs), ответы с тем же id; answer(cmd, id, arg) — объект, строка или undefined (молчит). */
function fakeRun(answer, calls, { readyMs = 0, known = KNOWN } = {}) {
  return (file, args, opts) => {
    calls.push({ file, args, opts });
    const child = new EventEmitter();
    child.stdin = new PassThrough(); child.stdout = new PassThrough();
    child.kill = () => { child.killed = true; setImmediate(() => child.emit("exit", 0)); };
    const timer = setTimeout(() => child.stdout.write(JSON.stringify({ ready: 1, known }) + "\n"), readyMs);
    child.on("exit", () => clearTimeout(timer));
    child.stdin.on("data", (d) => {
      for (const line of String(d).split("\n").filter(Boolean)) {
        const [cmd, id, ...rest] = line.split(" ");
        const a = answer(cmd, Number(id), rest.join(" "), calls.length);
        if (a !== undefined) setImmediate(() => child.stdout.write(typeof a === "string" ? a : JSON.stringify({ id: Number(id), ...a }) + "\n"));
      }
    });
    return child;
  };
}

test("DropHelper: один процесс mu-drop.exe watch на все вопросы, без окна; known из ready; атрибуты и Sunshine", async () => {
  const calls = [];
  const h = new D.DropHelper({ exe: "C:\\MU\\resources\\mu-drop.exe", platform: "win32", exists: () => true, answerMs: 200,
    run: fakeRun((cmd, id, arg) => (cmd === "q" ? { cls: "Progman", drive: "Fixed" } : cmd === "a" ? { attrs: arg.endsWith("Скрытая") ? 0x12 : 0x10, drive: "Fixed" } : { sun: 1, peers: ["100.64.0.2", "fd7a:115c:a1e0::5"] }), calls) });
  h.start();
  assert.equal((await h.query()).cls, "Progman");
  assert.equal((await h.attrs("C:\\Users\\u\\Скрытая")).attrs, 0x12);
  // Р2-2: стрим — только с адреса этого Mac (адрес сеанса MU Link; Node даёт IPv4 как «::ffff:…»).
  assert.equal(await h.sunshine("::ffff:100.64.0.2"), true);
  assert.equal(await h.sunshine("FD7A:115C:A1E0::5"), true);
  assert.equal(await h.sunshine("100.64.0.9"), false, "стрим с другого адреса (телевизор, телефон) — нет");
  assert.equal(await h.sunshine(), false, "адреса Mac нет — нет");
  assert.equal(calls.length, 1, "помощник живёт между вопросами");
  assert.deepEqual(calls[0].args, ["watch"]);
  assert.equal(calls[0].file, "C:\\MU\\resources\\mu-drop.exe");
  assert.equal(calls[0].opts.windowsHide, true);
  assert.equal(h.known.desktop, KNOWN.desktop);
  assert.equal(await h.attrs("C:\\a\nq 99"), null, "перевод строки в пути — не вопрос");
  h.stop();

  // Не Windows, нет exe — null без запуска.
  const h2 = new D.DropHelper({ exe: "C:\\x.exe", platform: "darwin", run: () => { throw new Error("не должен запускаться"); } });
  assert.equal(await h2.query(), null);
  assert.equal(await h2.sunshine(), false);
  const h3 = new D.DropHelper({ exe: "C:\\x.exe", platform: "win32", exists: () => false, run: () => { throw new Error("не должен запускаться"); } });
  assert.equal(await h3.query(), null);
});

test("DropHelper: медленный старт (3 с) — первый вопрос ждёт ready, помощника не убивают; после ready — 1 с на ответ, поздний ответ не путается", async () => {
  const calls = [];
  let n = 0;
  const h = new D.DropHelper({ exe: "C:\\mu-drop.exe", platform: "win32", exists: () => true, answerMs: 300, startMs: 10_000,
    run: fakeRun((cmd, id) => {
      n++;
      if (n === 2) { setTimeout(() => {}, 0); return undefined; } // второй вопрос молчит
      return { cls: `W${id}`, drive: "Fixed" };
    }, calls, { readyMs: 3000 }) });
  h.start();
  const t0 = Date.now();
  const first = await h.query();
  assert.ok(Date.now() - t0 >= 2900, "ждали ready, а не 1 с");
  assert.equal(first.cls, "W1");
  assert.equal(calls.length, 1, "пока стартовал — не убит и не перезапущен");
  const t1 = Date.now();
  assert.equal(await h.query(), null, "после ready молчит — null за answerMs");
  assert.ok(Date.now() - t1 < 900);
  assert.equal((await h.query()).cls, "W3", "ответ своему вопросу, не чужой");
  assert.equal(calls.length, 1, "один пропуск — без перезапуска");
  h.stop();
});

test("DropHelper: 3 ответа подряд не пришли — перезапуск; упал — следующий вопрос запустит заново; не готов за startMs — null", async () => {
  const calls = [];
  const h = new D.DropHelper({ exe: "C:\\mu-drop.exe", platform: "win32", exists: () => true, answerMs: 50,
    run: fakeRun((cmd, id, arg, launch) => (launch === 1 ? undefined : { cls: "WorkerW" }), calls) });
  for (let i = 0; i < 3; i++) assert.equal(await h.query(), null);
  await new Promise((r) => setTimeout(r, 20));
  assert.equal((await h.query()).cls, "WorkerW");
  assert.equal(calls.length, 2, "после трёх пропусков — новый помощник");
  h.child.emit("exit", 1);
  assert.equal((await h.query()).cls, "WorkerW");
  assert.equal(calls.length, 3);
  h.stop();

  const never = new D.DropHelper({ exe: "C:\\mu-drop.exe", platform: "win32", exists: () => true, startMs: 100,
    run: fakeRun(() => ({ cls: "x" }), [], { readyMs: 60_000 }) });
  assert.equal(await never.query(), null);
  never.stop();
});

test("ревью pc-files №2 (Р2-4): не готов за startMs — процесс убран, следующий вопрос запускает новый и получает ответ", async () => {
  const calls = [];
  const h = new D.DropHelper({ exe: "C:\\mu-drop.exe", platform: "win32", exists: () => true, startMs: 100, answerMs: 200,
    run: (file, args, opts) => fakeRun(() => ({ cls: "WorkerW" }), calls, { readyMs: calls.length === 0 ? 60_000 : 0 })(file, args, opts) });
  assert.equal(await h.query(), null, "первый не стал готов — null");
  assert.equal(calls.length, 1);
  assert.equal(h.child, null, "залипший помощник убран");
  assert.equal((await h.query()).cls, "WorkerW", "второй запуск отвечает");
  assert.equal(calls.length, 2);
  h.stop();
});

test("ревью pc-files №2 (Р2-2): sameAddr — IPv4 в IPv6, зона, скобки, регистр; пустое — не совпадает", () => {
  assert.equal(D.sameAddr("::ffff:100.64.0.2", "100.64.0.2"), true);
  assert.equal(D.sameAddr("[fd7a::1%12]", "FD7A::1"), true);
  assert.equal(D.sameAddr("100.64.0.2", "100.64.0.20"), false);
  assert.equal(D.sameAddr("", ""), false);
});
