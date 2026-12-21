"use strict";
// §7.2 «Папка под курсором»: что под курсором (Проводник, рабочий стол, прочее), запретные места, проверка записи,
// постоянный помощник PowerShell (двойник процесса: никаких настоящих окон и PowerShell в тестах).
const test = require("node:test");
const assert = require("node:assert/strict");
const { EventEmitter } = require("events");
const { PassThrough } = require("stream");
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

test("forbidden: Windows, Program Files (оба), ProgramData, корень диска, не Fixed, не путь ФС", () => {
  assert.equal(D.forbidden("C:\\Users\\u\\Documents", "Fixed", ENV), false);
  assert.equal(D.forbidden("D:\\Проекты\\Звіти", "Fixed", ENV), false);
  for (const bad of ["C:\\Windows", "c:\\windows\\System32", "C:\\Program Files\\App", "C:\\Program Files (x86)", "C:\\ProgramData\\x", "C:\\", "D:\\"]) {
    assert.equal(D.forbidden(bad, "Fixed", ENV), true, bad);
  }
  assert.equal(D.forbidden("C:\\Windowsy\\ok", "Fixed", ENV), false, "только сама папка и внутри неё");
  for (const drive of ["Network", "Removable", "CDRom", "Ram", ""]) assert.equal(D.forbidden("E:\\Фото", drive, ENV), true, drive);
  assert.equal(D.forbidden("\\\\nas\\share\\x", "Network", ENV), true);
  assert.equal(D.forbidden("::{GUID}", "Fixed", ENV), true);
  const env = D.envOf({ SystemRoot: "D:\\Win", ProgramFiles: "D:\\PF", "ProgramFiles(x86)": "D:\\PF86", ProgramData: "D:\\PD" });
  assert.deepEqual(env, { windir: "D:\\Win", programFiles: ["D:\\PF", "D:\\PF86"], programData: "D:\\PD" });
});

test("resolve: папка годится — folder; нет записи, запрет, ошибка помощника, null — default; полный путь только у ПК", async () => {
  const q = (info) => async () => info;
  const ok = async () => true;
  assert.deepEqual(await D.resolve({ query: q({ cls: "CabinetWClass", path: "C:\\Users\\u\\Docs\\Звіти", name: "Звіти", drive: "Fixed" }), env: ENV, canWrite: ok }),
    { kind: "folder", dir: "C:\\Users\\u\\Docs\\Звіти", folder: "Звіти" });
  assert.deepEqual(await D.resolve({ query: q({ cls: "WorkerW", desktop: "C:\\Users\\u\\Desktop", drive: "Fixed" }), env: ENV, canWrite: ok }),
    { kind: "desktop", dir: "C:\\Users\\u\\Desktop", folder: "" });
  assert.equal((await D.resolve({ query: q({ cls: "CabinetWClass", path: "C:\\Users\\u\\RO", name: "RO", drive: "Fixed" }), env: ENV, canWrite: async () => false })).kind, "default");
  assert.equal((await D.resolve({ query: q({ cls: "CabinetWClass", path: "C:\\Program Files\\X", name: "X", drive: "Fixed" }), env: ENV, canWrite: ok })).kind, "default");
  assert.equal((await D.resolve({ query: async () => { throw new Error("x"); }, env: ENV, canWrite: ok })).kind, "default");
  assert.equal((await D.resolve({ query: q(null), env: ENV, canWrite: ok })).kind, "default");
});

/** Двойник PowerShell: отвечает строкой JSON на каждую «q». */
function fakeRun(answer, calls) {
  return (file, args, opts) => {
    calls.push({ file, args, opts });
    const child = new EventEmitter();
    child.stdin = new PassThrough(); child.stdout = new PassThrough();
    child.kill = () => { child.killed = true; child.emit("exit", 0); };
    child.stdin.on("data", (d) => {
      for (const line of String(d).split("\n").filter(Boolean)) {
        const a = answer(line, calls.length);
        if (a !== undefined) setImmediate(() => child.stdout.write(typeof a === "string" ? a : JSON.stringify(a) + "\n"));
      }
    });
    return child;
  };
}

test("CursorHelper: один процесс на много вопросов, без окна; не ответил за срок — null и новый процесс; не Windows — null", async () => {
  const calls = [];
  const h = new D.CursorHelper({ platform: "win32", env: { SystemRoot: "C:\\Windows" }, answerMs: 200, idleMs: 10_000,
    run: fakeRun(() => ({ cls: "Progman", desktop: "C:\\Users\\u\\Desktop", drive: "Fixed" }), calls) });
  const a = await h.query(); const b = await h.query();
  assert.equal(a.cls, "Progman"); assert.equal(b.cls, "Progman");
  assert.equal(calls.length, 1, "помощник живёт между вопросами");
  assert.equal(calls[0].file, "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe");
  assert.equal(calls[0].opts.windowsHide, true);
  assert.ok(calls[0].args.includes("-EncodedCommand") && calls[0].args.includes("-NonInteractive") && calls[0].args.includes("-NoProfile"));
  const script = Buffer.from(calls[0].args.at(-1), "base64").toString("utf16le");
  assert.match(script, /GetCursorPos/); assert.match(script, /WindowFromPoint/); assert.match(script, /CabinetWClass/);
  h.stop();

  // Молчит — null за answerMs, следующий вопрос — новый процесс.
  const calls2 = [];
  let n = 0;
  const h2 = new D.CursorHelper({ platform: "win32", answerMs: 100, idleMs: 10_000,
    run: fakeRun(() => (++n === 1 ? undefined : { cls: "WorkerW", desktop: "C:\\D", drive: "Fixed" }), calls2) });
  const t0 = Date.now();
  assert.equal(await h2.query(), null);
  assert.ok(Date.now() - t0 < 900, "не дольше срока");
  assert.equal((await h2.query()).cls, "WorkerW");
  assert.equal(calls2.length, 2, "после тишины — новый помощник");
  h2.stop();

  // Кривая строка (BOM, не JSON) — null, без падения.
  const h3 = new D.CursorHelper({ platform: "win32", answerMs: 200, run: fakeRun(() => "\uFEFF{не json\n", []) });
  assert.equal(await h3.query(), null);
  h3.stop();

  const h4 = new D.CursorHelper({ platform: "darwin", run: () => { throw new Error("не должен запускаться"); } });
  assert.equal(await h4.query(), null);
});

test("CursorHelper: минута без вопросов — помощник выходит", async () => {
  const calls = [];
  const h = new D.CursorHelper({ platform: "win32", answerMs: 200, idleMs: 50, run: fakeRun(() => ({ cls: "x" }), calls) });
  await h.query();
  await new Promise((r) => setTimeout(r, 120));
  assert.equal(h.child, null);
  await h.query();
  assert.equal(calls.length, 2);
  h.stop();
});
