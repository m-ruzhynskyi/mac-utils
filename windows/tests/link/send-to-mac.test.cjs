"use strict";
// «Отправить на Mac» в Проводнике: какие ключи HKCU писать и убирать, ярлык в «Отправить», пути из командной строки,
// сбор нескольких запусков в один пакет. Реестр и ярлыки — только двойники (никаких настоящих reg.exe в тестах).
const test = require("node:test");
const assert = require("node:assert/strict");
const S = require("../../link/send-to-mac");

const EXE = "C:\\Users\\u\\AppData\\Local\\Programs\\MU Station\\MU Station.exe";

test("registryPlan: включено — пункт для файлов и папок только в HKCU, подпись, значок, по одной команде на файл", () => {
  const plan = S.registryPlan({ exe: EXE, label: "Надіслати на Mac", on: true });
  assert.ok(plan.every((s) => s.op === "add" && s.key.startsWith("HKCU\\Software\\Classes\\")), "без HKLM — без прав администратора");
  for (const base of S.KEYS) {
    assert.deepEqual(plan.filter((s) => s.key === base).map((s) => [s.value, s.data]),
      [["MUIVerb", "Надіслати на Mac"], ["Icon", `"${EXE}",0`], ["MultiSelectModel", "Player"]]);
    assert.deepEqual(plan.find((s) => s.key === `${base}\\command`), { op: "add", key: `${base}\\command`, data: `"${EXE}" --send-to-mac "%1"` });
  }
  assert.deepEqual(S.KEYS, ["HKCU\\Software\\Classes\\*\\shell\\MUStation.SendToMac", "HKCU\\Software\\Classes\\Directory\\shell\\MUStation.SendToMac"]);
  assert.deepEqual(S.registryPlan({ exe: EXE, label: "x", on: false }), S.KEYS.map((key) => ({ op: "delete", key })));
});

test("regArgs: значение по умолчанию — /ve; удаление — /f", () => {
  assert.deepEqual(S.regArgs({ op: "add", key: "HKCU\\K", value: "MUIVerb", data: "Надіслати" }), ["add", "HKCU\\K", "/v", "MUIVerb", "/t", "REG_SZ", "/d", "Надіслати", "/f"]);
  assert.deepEqual(S.regArgs({ op: "add", key: "HKCU\\K\\command", data: "\"a.exe\" --send-to-mac \"%1\"" }), ["add", "HKCU\\K\\command", "/ve", "/t", "REG_SZ", "/d", "\"a.exe\" --send-to-mac \"%1\"", "/f"]);
  assert.deepEqual(S.regArgs({ op: "delete", key: "HKCU\\K" }), ["delete", "HKCU\\K", "/f"]);
});

test("ярлык в «Отправить»: одно имя на всех языках (его убирает установщик), аргумент --send-to-mac", () => {
  const l = S.sendToShortcut({ appData: "C:\\Users\\u\\AppData\\Roaming", exe: EXE, label: "Send to Mac" });
  assert.equal(l.file, "C:\\Users\\u\\AppData\\Roaming\\Microsoft\\Windows\\SendTo\\Mac (MU Station).lnk");
  assert.deepEqual(l.options, { target: EXE, args: "--send-to-mac", description: "Send to Mac", icon: EXE, iconIndex: 0 });
  const nsh = require("fs").readFileSync(require("path").join(__dirname, "..", "..", "installer", "autostart.nsh"), "utf8");
  assert.ok(nsh.includes(S.SENDTO_NAME), "установщик убирает ярлык");
  for (const k of S.KEYS) assert.ok(nsh.includes(k.replace(/^HKCU\\/, "")), `установщик убирает ${k}`);
});

test("pathsFromArgv: пути после --send-to-mac; без флага — null", () => {
  assert.deepEqual(S.pathsFromArgv([EXE, "--send-to-mac", "C:\\a.pdf"]), ["C:\\a.pdf"]);
  assert.deepEqual(S.pathsFromArgv([EXE, "--allow-file-access", "--send-to-mac", "C:\\a", "D:\\b c"]), ["C:\\a", "D:\\b c"]);
  assert.equal(S.pathsFromArgv([EXE]), null);
  assert.deepEqual(S.pathsFromArgv([EXE, "--send-to-mac"]), []);
});

test("Gatherer: запуски Проводника на каждый файл — один пакет после тишины, без повторов", async () => {
  const got = [];
  const g = new S.Gatherer((p) => got.push(p), { ms: 40 });
  g.add(["C:\\a"]); g.add(["C:\\b"]); g.add(["c:\\A"]);
  await new Promise((r) => setTimeout(r, 15));
  g.add(["C:\\c"]);
  await new Promise((r) => setTimeout(r, 80));
  assert.deepEqual(got, [["C:\\a", "C:\\b", "C:\\c"]]);
});

test("ExplorerMenu: только установленная копия на Windows; повтор того же — без reg.exe; ярлык пишется и убирается", async () => {
  const calls = [], links = [], removed = [];
  const run = (file, args, opts, cb) => { calls.push({ file, args, opts }); setImmediate(() => cb(args[0] === "delete" ? new Error("нет ключа") : null)); };
  const shell = { writeShortcutLink: (f, mode, o) => { links.push({ f, mode, o }); return true; } };
  const fs = { rmSync: (f) => removed.push(f) };
  const m = new S.ExplorerMenu({ exe: EXE, packaged: true, platform: "win32", env: { SystemRoot: "C:\\Windows", APPDATA: "C:\\R" }, run, shell, fs });
  assert.equal(await m.apply({ on: true, label: "Надіслати на Mac" }), true);
  assert.equal(calls.length, 8);
  assert.equal(calls[0].file, "C:\\Windows\\System32\\reg.exe");
  assert.ok(calls.every((c) => c.opts.windowsHide));
  assert.equal(links[0].f, "C:\\R\\Microsoft\\Windows\\SendTo\\Mac (MU Station).lnk");
  await m.apply({ on: true, label: "Надіслати на Mac" });
  assert.equal(calls.length, 8, "то же состояние — без reg.exe");
  await m.apply({ on: true, label: "Send to Mac" });
  assert.equal(calls.length, 16, "сменился язык — подпись заново");
  assert.equal(await m.apply({ on: false, label: "Send to Mac" }), true, "удалять нечего — не ошибка");
  assert.deepEqual(calls.slice(16).map((c) => c.args[0]), ["delete", "delete"]);
  assert.deepEqual(removed, ["C:\\R\\Microsoft\\Windows\\SendTo\\Mac (MU Station).lnk"]);
  const dev = new S.ExplorerMenu({ exe: "electron.exe", packaged: false, platform: "win32", run: () => { throw new Error("нельзя"); } });
  assert.equal(await dev.apply({ on: true, label: "x" }), false);
  const mac = new S.ExplorerMenu({ packaged: true, platform: "darwin", run: () => { throw new Error("нельзя"); } });
  assert.equal(await mac.apply({ on: true, label: "x" }), false);
});

const LAUNCHER = "C:\\Users\\u\\AppData\\Local\\Programs\\MU Station\\resources\\mu-drop.exe";

test("ревью pc-files №1 (В6): с mu-drop.exe — команда «mu-drop.exe send --app <exe> %1» (лёгкий запуск, не Electron); ярлык — тоже через него", () => {
  const plan = S.registryPlan({ exe: EXE, launcher: LAUNCHER, label: "Send to Mac", on: true });
  for (const base of S.KEYS) {
    assert.equal(plan.find((s) => s.key === `${base}\\command`).data, `"${LAUNCHER}" send --app "${EXE}" "%1"`);
    assert.equal(plan.find((s) => s.key === base && s.value === "Icon").data, `"${EXE}",0`, "значок — MU Station");
  }
  assert.ok(plan.every((s) => s.key.startsWith("HKCU\\")), "только HKCU");
  const l = S.sendToShortcut({ appData: "C:\\Users\\u\\AppData\\Roaming", exe: EXE, launcher: LAUNCHER, label: "Send to Mac" });
  assert.deepEqual(l.options, { target: LAUNCHER, args: `send --app "${EXE}"`, description: "Send to Mac", icon: EXE, iconIndex: 0 });
});

test("pathsFromPipe: по строке на путь; только абсолютные пути Windows; без повторов; «C:\"» от Проводника — «C:\\»", () => {
  assert.deepEqual(S.pathsFromPipe("C:\\a b\\x.txt\r\nrel\\y\n--send-to-mac\n\\\\nas\\share\\f\nc:\\A B\\X.TXT\nD:\\\"\n\n"),
    ["C:\\a b\\x.txt", "\\\\nas\\share\\f", "D:\\"]);
  assert.deepEqual(S.pathsFromPipe(""), []);
  assert.deepEqual(S.pathsFromPipe("C:\\a\0b\n"), [], "NUL — не путь");
  assert.equal(S.pipeName("Користувач"), "\\\\.\\pipe\\mu-station-send-Користувач");
});

test("канал «Отправить на Mac»: 300 запусков mu-drop.exe (по пути на каждый) — один пакет, ничего не потеряно", async (t) => {
  const os = require("os"), path = require("path"), net = require("net");
  const name = process.platform === "win32" ? S.pipeName(`test-${process.pid}`) : path.join(os.tmpdir(), `mu-pipe-${process.pid}.sock`);
  const batches = [];
  const g = new S.Gatherer((p) => batches.push(p), { ms: 150 });
  const server = S.startPipe({ name, onPaths: (p) => g.add(p) });
  t.after(() => server.close());
  await new Promise((r) => (server.listening ? r() : server.once("listening", r)));
  const all = Array.from({ length: 300 }, (_, i) => `C:\\Users\\u\\Pictures\\Отпуск\\IMG_${String(i).padStart(4, "0")}.jpg`);
  // Как Проводник: запуски почти разом, кучками.
  for (let i = 0; i < all.length; i += 30) {
    await Promise.all(all.slice(i, i + 30).map((p) => new Promise((res, rej) => {
      const c = net.connect(name, () => c.end(`${p}\n`));
      c.on("close", res); c.on("error", rej);
    })));
    await new Promise((r) => setTimeout(r, 20));
  }
  await new Promise((r) => setTimeout(r, 400));
  assert.equal(batches.length, 1, "один пакет");
  assert.deepEqual([...batches[0]].sort(), [...all].sort(), "все 300 путей");
});

test("Gatherer: каждый новый путь продлевает ожидание; запуски без конца — не дольше maxMs", () => {
  // Свои часы и таймеры: без гонок с разрешением таймеров Windows.
  let now = 0;
  const timers = new Map();
  let seq = 0;
  const fakeTimers = { setTimeout: (fn, ms) => { const id = ++seq; timers.set(id, { fn, at: now + ms }); return id; }, clearTimeout: (id) => timers.delete(id) };
  const advance = (ms) => {
    const end = now + ms;
    for (;;) {
      const due = [...timers].filter(([, x]) => x.at <= end).sort((a, b) => a[1].at - b[1].at)[0];
      if (!due) break;
      now = due[1].at; timers.delete(due[0]); due[1].fn();
    }
    now = end;
  };
  const got = [];
  const g = new S.Gatherer((p) => got.push(p), { ms: 60, maxMs: 250, now: () => now, timers: fakeTimers });
  for (let i = 0; i < 6; i++) { g.add([`C:\\${i}`]); advance(40); }
  assert.equal(got.length, 0, "пока запуски идут чаще ms — ждём");
  advance(60);
  assert.deepEqual(got, [["C:\\0", "C:\\1", "C:\\2", "C:\\3", "C:\\4", "C:\\5"]]);
  got.length = 0;
  for (let i = 0; i < 12; i++) { g.add([`D:\\${i}`]); advance(30); }
  assert.equal(got.length, 1, "через maxMs (250) пакет ушёл, хотя запуски шли каждые 30");
  assert.equal(got[0].length, 9);
  advance(100);
  assert.equal(got.length, 2, "остальное — следующим пакетом");
  assert.equal(got[0].length + got[1].length, 12);
});

test("SendQueue: идёт пакет — пути в очередь ({ queued }), без «занято»; пакет кончился — один следующий пакет", async () => {
  let busy = true;
  const sent = [];
  const q = new S.SendQueue({ busy: () => busy, send: async (p) => { sent.push(p); return null; } });
  assert.deepEqual(q.push(["C:\\a", "C:\\b"]), { queued: 2 });
  assert.deepEqual(q.push(["c:\\A", "C:\\c"]), { queued: 1 }, "без повторов");
  q.next();
  assert.equal(sent.length, 0, "ещё идёт — ждём");
  busy = false;
  q.next();
  await new Promise((r) => setImmediate(r));
  assert.deepEqual(sent, [["C:\\a", "C:\\b", "C:\\c"]]);
  assert.equal(q.size, 0);
});

test("ревью pc-files №2 (Р2-6): пока пакет готовится (вопрос «больше 2 ГБ?») — второй пакет в очередь, не «занято»; ушёл следом", async () => {
  let busy = false, answer;
  const sent = [], results = [];
  const asked = new Promise((r) => { answer = r; });
  let release;
  const p = S.sendPipeline({ enabled: () => true, paired: () => true, busy: () => busy, warnBytes: 100,
    collect: async (paths) => ({ items: paths.map((x) => ({ path: x })), total: paths.includes("C:\\big.iso") ? 500 : 1 }),
    confirmLarge: () => { answer(); return new Promise((r) => { release = r; }); },
    sendFiles: (items) => { sent.push(items.map((i) => i.path)); busy = true; return null; }, onResult: (r) => results.push(r) });
  const first = p.sendPaths(["C:\\big.iso"]);
  await asked;
  assert.equal(p.preparing, true);
  assert.deepEqual(await p.sendPaths(["C:\\a.txt"]), { queued: 1 }, "готовится — в очередь");
  release(true);
  assert.equal(await first, null);
  assert.deepEqual(sent, [["C:\\big.iso"]]);
  busy = false; p.queue.next();
  await new Promise((r) => setTimeout(r, 20));
  assert.deepEqual(sent, [["C:\\big.iso"], ["C:\\a.txt"]], "очередь ушла следующим пакетом");
  assert.deepEqual(results, []);
  // Отказались от большого — очередь уходит сразу (отправка не началась).
  busy = false; sent.length = 0;
  const second = p.sendPaths(["C:\\big.iso"]);
  await new Promise((r) => setImmediate(r));
  assert.deepEqual(await p.sendPaths(["C:\\b.txt"]), { queued: 1 });
  release(false);
  assert.equal(await second, "declined");
  await new Promise((r) => setTimeout(r, 20));
  assert.deepEqual(sent, [["C:\\b.txt"]]);
  assert.equal(await S.sendPipeline({ enabled: () => false, paired: () => true, busy: () => false }).sendPaths(["x"]), "off");
});
