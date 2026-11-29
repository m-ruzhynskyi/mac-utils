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
    assert.deepEqual(calls, [["rundll32.exe", ["user32.dll,LockWorkStation"]]]);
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
