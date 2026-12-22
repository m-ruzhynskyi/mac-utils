"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { describe, lockWindows } = require("../../link/index");

test("строки для трея и окна: Mac на связи с откликом, причина с подсказкой про Norton, без городов", () => {
  const d = describe({ macs: [{ name: "MacBook Air", online: true, rtt: 18 }, { name: "Mac mini", online: false, rtt: null }], problem: "Порт 47130 закрыт или занят" });
  assert.deepEqual(d.lines, ["Mac «MacBook Air» на связи · 18 мс", "Mac «Mac mini» — нет связи"]);
  assert.match(d.problem, /Norton/);
  assert.match(describe({ macs: [], problem: "tailscale" }).problem, /Tailscale ещё не подключён/);
  assert.equal(describe({ macs: [], problem: null }).problem, null);
});

test("блокировка Windows: на не-Windows — unsupported; на Windows — rundll32 LockWorkStation", async () => {
  if (process.platform !== "win32") assert.equal(await lockWindows(), "unsupported");
  else {
    const calls = [];
    const { EventEmitter } = require("events");
    const fake = (cmd, args) => { calls.push([cmd, args]); const c = new EventEmitter(); setImmediate(() => c.emit("exit", 0)); return c; };
    assert.equal(await lockWindows(fake), null);
    assert.deepEqual(calls, [[require("../../link/system-tool").systemTool("rundll32.exe"), ["user32.dll,LockWorkStation"]]]);
  }
});

test("в коде MU Link нет городов и личных названий", () => {
  const fs = require("fs"), path = require("path");
  const dir = path.join(__dirname, "../../link");
  for (const f of fs.readdirSync(dir)) {
    const text = fs.readFileSync(path.join(dir, f), "utf8");
    assert.ok(!/ки[еї]в|kyiv|kiev/i.test(text), f);
  }
});

test("запись картинки в буфер Windows: image/png через clipboard.write (Electron 44), 3 попытки, потом clipboard-busy с причиной в журнале", async () => {
  const { writeClipboardImage } = require("../../link/index");
  let calls = 0, fail = 2;
  const written = [];
  class ClipboardItem { constructor(items) { this.items = items; this.types = Object.keys(items); } }
  const electron = {
    nativeImage: { createFromBuffer: (b) => ({ isEmpty: () => b.length === 0, buf: b }) },
    ClipboardItem,
    clipboard: { read: async () => [], readText: async () => "", writeText: async () => {},
      write: async (items) => { calls++; if (calls <= fail) throw new Error("OpenClipboard failed (5)"); written.push(items); } },
  };
  const logs = [];
  const opts = { log: (l) => logs.push(l), pauseMs: 1 };
  assert.equal(await writeClipboardImage(electron, Buffer.from([1, 2]), 3, opts), null, "третья попытка удалась");
  assert.equal(calls, 3);
  const item = written[0][0];
  assert.deepEqual(item.types, ["image/png"]);
  assert.deepEqual(Buffer.from(await item.items["image/png"].arrayBuffer()), Buffer.from([1, 2]), "PNG как есть, Blob");
  calls = 0; fail = 5; logs.length = 0;
  assert.equal(await writeClipboardImage(electron, Buffer.from([1]), 3, opts), "clipboard-busy");
  assert.equal(calls, 3);
  assert.match(logs.at(-1), /не записана после 3 попыток: OpenClipboard failed \(5\)/, "настоящая ошибка — в журнал");
  assert.equal(await writeClipboardImage(electron, Buffer.alloc(0), 3, opts), "bad-image");
});

test("бета 1690345: Electron 44 без writeImage — раньше молча clipboard-busy, теперь в журнале видно, что API нет", async () => {
  const { writeClipboardImage } = require("../../link/index");
  const old = { nativeImage: { createFromBuffer: () => ({ isEmpty: () => false }) }, clipboard: { writeText: async () => {} } };
  const logs = [];
  assert.equal(await writeClipboardImage(old, Buffer.from([1]), 3, { log: (l) => logs.push(l), pauseMs: 1 }), "clipboard-busy");
  assert.match(logs.at(-1), /clipboard API недоступен/);
});

test("журнал mu-link.log: больше 1 МБ — в mu-link.old.log, новый с этой строки; прежний old заменяется", () => {
  const fs = require("fs"), path = require("path"), os = require("os");
  const { appendLine, oldName } = require("../../link/logfile");
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mulog-"));
  const file = path.join(dir, "mu-link.log");
  assert.equal(oldName(file), path.join(dir, "mu-link.old.log"));
  const now = () => new Date("2026-11-29T12:00:00Z");
  appendLine(file, "раз", { max: 100, now });
  assert.equal(fs.readFileSync(file, "utf8"), "2026-11-29T12:00:00.000Z раз\n");
  fs.appendFileSync(file, "x".repeat(200));
  fs.writeFileSync(oldName(file), "совсем старое");
  appendLine(file, "два", { max: 100, now });
  assert.equal(fs.readFileSync(file, "utf8"), "2026-11-29T12:00:00.000Z два\n", "новый журнал — с этой строки");
  assert.match(fs.readFileSync(oldName(file), "utf8"), /раз[\s\S]*x{200}$/, "старый — целиком в .old");
  appendLine(path.join(dir, "нет", "mu-link.log"), "без папки", { now }); // не бросает
  assert.equal(require("../../link/logfile").MAX_BYTES, 1024 * 1024);
});

test("трей у друга без Mac: только «Связать с Mac…»; ссылки и ДБЖ — при связанном Mac", () => {
  const { powerTrayItems } = require("../../link/index");
  const power = { line: () => "ДБЖ: от сети · ViewPower" };
  assert.deepEqual(powerTrayItems(power, { paired: false }), []);
  assert.deepEqual(powerTrayItems(power, { paired: true }).map((i) => i.label).filter(Boolean), ["ДБЖ: от сети · ViewPower"]);
  const src = require("fs").readFileSync(require("path").join(__dirname, "../../link/index.js"), "utf8");
  assert.match(src, /\.\.\.\(store\.hasPairs \? \[\{ label: i18n\.t\("link\.tray\.openLinks"\)/, "ссылки — только при связанном Mac");
  assert.match(src, /\{ label: i18n\.t\("link\.tray\.pair"\), click: openWindow \}/, "«Связать с Mac…» — всегда");
  const ru = require("../../i18n/link/ru.js");
  assert.equal(ru["link.tray.pair"], "Связать с Mac…");
  assert.equal(ru["link.tray.openLinks"], "Открывать ссылки с Mac");
});

test("NOTES выпуска: строка про связь с Mac (включается только после связывания)", () => {
  const ci = require("fs").readFileSync(require("path").join(__dirname, "../../../.github/workflows/windows.yml"), "utf8");
  assert.match(ci, /NOTES="[^"]*Связь с Mac \(MU Link\): общий буфер, файлы, ссылки, блокировка — включается только после связывания с Mac/);
});

test("буфер через RDP (§6.6): пауза в обе стороны; решение Mac помнится и возвращается, когда RDP закрыли", (t) => {
  const fs = require("fs"), os = require("os"), path = require("path");
  const { init } = require("../../link/index");
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "link-rdp-"));
  const lines = [];
  const electron = { app: { getPath: () => dir, getVersion: () => "1.0.0" }, BrowserWindow: class {}, ipcMain: { handle() {} },
    powerMonitor: { on() {} }, nativeImage: { createFromBuffer: () => ({ getSize: () => ({ width: 1, height: 1 }) }) }, shell: { openExternal: async () => {} } };
  const mod = init(electron, { userData: dir, log: (l) => lines.push(l), extraStatus: () => ({ load: { cpu: 1, mem: 2, diskFreeGB: 3, uptime: 4 } }) });
  t.after(() => mod.dispose("тест"));
  mod.server.onClipSync({ on: true, secrets: false });
  assert.equal(mod.clip.on, true);
  mod.setClipboardViaRdp(true);
  assert.equal(mod.clip.on, false, "RDP с этого Mac переносит буфер — MU Link молчит");
  assert.equal(mod.server.pausedClip(), "off");
  mod.server.onClipSync({ on: true, secrets: true }); // Mac переподключился и снова прислал clip-sync
  assert.equal(mod.clip.on, false, "пока RDP — всё равно пауза");
  mod.setClipboardViaRdp(false);
  assert.equal(mod.clip.on, true, "RDP закрыли — снова по решению Mac");
  assert.equal(mod.clip.secrets, true);
  assert.equal(mod.server.pausedClip(), null);
  assert.deepEqual(mod.server.status().load, { cpu: 1, mem: 2, diskFreeGB: 3, uptime: 4 });
  assert.ok(lines.some((l) => /общий буфер на паузе — буфер переносит RDP/.test(l)));
});

test("поиск ДБЖ в MU Link: нашёлся без связанного Mac — found; Windows сменила питание — искать сразу; без upsSearch — ни таймера, ни чтения", async (t) => {
  const fs = require("fs"), os = require("os"), path = require("path");
  const { EventEmitter } = require("events");
  const link = require("../../link/index");
  const start = (upsSearch) => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "link-ups-"));
    const powerMonitor = new EventEmitter();
    const electron = { app: { getPath: () => dir, getVersion: () => "9.9.9", isPackaged: false }, BrowserWindow: class {}, ipcMain: { handle() {} }, powerMonitor, shell: {}, clipboard: {}, nativeImage: {} };
    const l = link.init(electron, { userData: dir, featureOn: () => false, upsSearch });
    t.after(() => l.dispose());
    return { l, powerMonitor };
  };
  let wanted = true, reads = 0, found = 0, sample = { source: "unknown", via: null };
  const w = start({ delays: [3600000], wanted: () => wanted, found: () => { found++; wanted = false; }, read: async () => { reads++; return sample; } });
  assert.equal(reads, 0);
  w.powerMonitor.emit("on-battery"); await new Promise(setImmediate);
  assert.deepEqual([reads, found], [1, 0]);
  sample = { source: "ac", via: "windows" };
  w.powerMonitor.emit("on-ac"); await new Promise(setImmediate);
  assert.deepEqual([reads, found, w.l.power.polls], [2, 1, 0], "состояние для Mac без Mac не опрашивается");
  w.powerMonitor.emit("on-ac"); await new Promise(setImmediate);
  assert.equal(reads, 2, "нашли — больше не ищем");
  start(undefined).powerMonitor.emit("on-battery");
});
