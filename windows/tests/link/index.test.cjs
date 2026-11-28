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

test("запись картинки в буфер Windows: изображение, 3 попытки с паузой, потом clipboard-busy", async () => {
  const { writeClipboardImage } = require("../../link/index");
  let calls = 0, fail = 2;
  const electron = {
    nativeImage: { createFromBuffer: (b) => ({ isEmpty: () => b.length === 0, buf: b }) },
    clipboard: { writeImage: async () => { calls++; if (calls <= fail) throw new Error("busy"); } },
  };
  assert.equal(await writeClipboardImage(electron, Buffer.from([1])), null, "третья попытка удалась");
  assert.equal(calls, 3);
  calls = 0; fail = 5;
  assert.equal(await writeClipboardImage(electron, Buffer.from([1])), "clipboard-busy");
  assert.equal(calls, 3);
  assert.equal(await writeClipboardImage(electron, Buffer.alloc(0)), "bad-image");
});
