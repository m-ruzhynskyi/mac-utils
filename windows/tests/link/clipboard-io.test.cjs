"use strict";
// Буфер Windows через Electron 44 (W3C Clipboard API, только main): текст и картинка, чтение и запись (бета 1690345).
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const IO = require("../../link/clipboard-io");

/** Двойник Electron 44: clipboard.read/write/readText/writeText — Promise, readImage/writeImage нет (как в electron.d.ts 44.7.2). */
function electron44(state = {}) {
  class ClipboardItem {
    constructor(items) { this.items = items; this.types = Object.keys(items); }
    async getType(t) { if (!(t in this.items)) throw new Error("NotFoundError"); const v = await this.items[t]; return typeof v === "string" ? new Blob([v]) : v; }
  }
  return {
    ClipboardItem,
    nativeImage: { createFromBuffer: (b) => ({ isEmpty: () => !b.length, toPNG: () => Buffer.concat([Buffer.from("PNG:"), b]) }) },
    clipboard: {
      readText: async () => state.text ?? "",
      writeText: async (t) => { state.text = t; state.items = [new ClipboardItem({ "text/plain": t })]; },
      read: async () => state.items || [],
      write: async (items) => { state.items = items; },
    },
    state,
  };
}

test("текст: запись и чтение — Promise; результат строка", async () => {
  const e = electron44();
  await IO.writeText(e, "привет с Mac");
  assert.equal(await IO.readText(e), "привет с Mac");
  assert.equal(await IO.readText(electron44({ text: undefined })), "");
});

test("картинка: запись image/png Blob, чтение обратно тем же PNG; другой image/* — в PNG через nativeImage", async () => {
  const e = electron44();
  const png = Buffer.from("89504e470d0a1a0a0001", "hex");
  await IO.writeImagePng(e, png);
  assert.deepEqual(e.state.items[0].types, ["image/png"]);
  assert.deepEqual(await IO.readImagePng(e), png);
  const jpeg = electron44({ items: [new (electron44().ClipboardItem)({ "text/plain": "x", "image/jpeg": new Blob([Buffer.from([9])]) })] });
  assert.deepEqual(await IO.readImagePng(jpeg), Buffer.from("PNG:\x09"));
  assert.equal(await IO.readImagePng(electron44({ items: [new (electron44().ClipboardItem)({ "text/plain": "x" })] })), null, "без картинки — null");
});

test("старый API (readImage/writeImage, синхронный readText) — понятная ошибка, а не тихое «занято»", async () => {
  const old = { clipboard: { readText: () => "x", writeImage: () => {}, readImage: () => ({}) }, nativeImage: {} };
  await assert.rejects(IO.writeImagePng(old, Buffer.from([1])), /clipboard API недоступен/);
  await assert.rejects(IO.readImagePng(old), /clipboard API недоступен/);
  assert.equal(IO.reason(new TypeError("x is not a function")), "TypeError: x is not a function");
});

test("в коде MU Link нет удалённых в Electron 44 вызовов буфера (readImage/writeImage/синхронный readText)", () => {
  const dir = path.join(__dirname, "../../link");
  for (const f of fs.readdirSync(dir).filter((f) => f.endsWith(".js"))) {
    const src = fs.readFileSync(path.join(dir, f), "utf8").replace(/\/\/.*$/gm, "").replace(/\/\*[\s\S]*?\*\//g, "");
    if (f !== "clipboard-io.js") assert.ok(!/\bclipboard\.\w+\s*\(/.test(src), `${f}: буфер только через clipboard-io.js`);
    assert.ok(!/clipboard\.(readImage|writeImage|readHTML|writeHTML|readBuffer|writeBuffer|availableFormats)\s*\(/.test(src), f);
  }
});

test("установленная сборка: слежение за буфером — mu-audio.exe (extraResources, собирается в CI), PowerShell для буфера не нужен; .ps1 с BOM", () => {
  const app = path.join(__dirname, "../..");
  const pkg = JSON.parse(fs.readFileSync(path.join(app, "package.json"), "utf8"));
  assert.ok(pkg.build.files.includes("link/**"), "link/ в сборке");
  assert.ok(pkg.build.extraResources.some((r) => r.from === "bin/mu-audio.exe" && r.to === "mu-audio.exe"), "помощник рядом с app.asar");
  assert.ok(!pkg.build.asarUnpack.some((f) => /clip-watch/.test(f)), "clip-watch.ps1 больше нет");
  assert.ok(!fs.existsSync(path.join(app, "link/clip-watch.ps1")));
  const ci = fs.readFileSync(path.join(app, "../.github/workflows/windows.yml"), "utf8");
  assert.match(ci, /cl [^\n]*native\\mu-audio\.cpp [^\n]*\/Fe:bin\\mu-audio\.exe/, "CI собирает помощник до electron-builder");
  const main = fs.readFileSync(path.join(app, "main.js"), "utf8");
  assert.match(main, /const HELPER = app\.isPackaged \? path\.join\(process\.resourcesPath, "mu-audio\.exe"\)/);
  assert.match(main, /require\("\.\/link"\)\.init\([\s\S]{0,400}helper: HELPER/, "MU Link получает путь к помощнику");
  assert.match(fs.readFileSync(path.join(app, "link/index.js"), "utf8"), /startWatcher\([^;]*helper: options\.helper/);
  for (const ps1 of ["remote/tv-uia.ps1", "remote/clip-conceal.ps1"]) {
    assert.ok(pkg.build.asarUnpack.includes(ps1), `${ps1} в asarUnpack`);
    assert.deepEqual([...fs.readFileSync(path.join(app, ps1)).subarray(0, 3)], [0xef, 0xbb, 0xbf], `${ps1}: UTF-8 с BOM`);
  }
});
