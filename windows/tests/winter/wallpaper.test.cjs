"use strict";
// Обои (этап 7): winter/wallpaper.js с подменённым mu-winter.exe — настоящие обои в тестах не трогаются.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { createWallpapers, parseMonitors, neededSize } = require("../../winter/wallpaper");

const PNG = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), Buffer.alloc(100)]);

function fakeSystem(dir) {
  const before = { A: path.join(dir, "old-a.jpg"), B: path.join(dir, "old-b.jpg") };
  for (const p of Object.values(before)) fs.writeFileSync(p, "x");
  const now = { ...before }, calls = [];
  const run = async (args) => {
    calls.push(args);
    if (args[1] === "get") return JSON.stringify({ m: Object.entries(now).map(([id, p], i) => [id, p, i * 1920, 0, 1920, 1080]) }) + "\n";
    if (args[1] === "set") { if (args[2] === "*") for (const k of Object.keys(now)) now[k] = args[3]; else now[args[2]] = args[3]; return '{"ok":1}\n'; }
    return "";
  };
  return { before, now, calls, run };
}

test("поставить: файл в своей папке, прежние запомнены по мониторам; вторые наши обои прежние не затирают; вернуть — каждому свои", async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "winter-wall-"));
  const sys = fakeSystem(root);
  const opts = { dir: path.join(root, "walls"), stateFile: path.join(root, "state.json"), run: sys.run, ids: ["aurora", "blizzard"] };
  let w = createWallpapers(opts);
  assert.deepEqual(w.view, { current: null, canRestore: false, busy: false });
  assert.equal(sys.calls.length, 0, "сами по себе обои не трогаем");

  assert.deepEqual(await w.apply("aurora", PNG, { w: 3840, h: 2160 }), { ok: true, error: null });
  const file = path.join(root, "walls", "aurora-3840x2160.png");
  assert.ok(fs.existsSync(file));
  assert.deepEqual(sys.now, { A: file, B: file });
  assert.deepEqual(w.view, { current: "aurora", canRestore: true, busy: false });

  await w.apply("blizzard", PNG, { w: 3840, h: 2160 });
  w = createWallpapers(opts); // перезапуск: состояние из файла
  assert.equal(w.view.current, "blizzard");
  assert.deepEqual(await w.restore(), { ok: true, error: null });
  assert.deepEqual(sys.now, sys.before, "вернулись прежние, а не наши первые");
  assert.deepEqual(w.view, { current: null, canRestore: false, busy: false });
  assert.equal((await w.restore()).error, "nothing");
});

test("не PNG, чужой id, огромный файл — отказ без вызова помощника", async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "winter-wall-"));
  const sys = fakeSystem(root);
  const w = createWallpapers({ dir: path.join(root, "walls"), stateFile: path.join(root, "s.json"), run: sys.run, ids: ["aurora"] });
  assert.equal((await w.apply("evil", PNG, { w: 10, h: 10 })).error, "id");
  assert.equal((await w.apply("aurora", Buffer.from("GIF89a................................................................"), { w: 10, h: 10 })).error, "image");
  assert.equal(sys.calls.length, 0);
});

test("разбор ответа помощника и размер под самый большой монитор", () => {
  assert.deepEqual(parseMonitors('{"m":[["\\\\\\\\?\\\\DISPLAY#1","C:\\\\w.jpg",0,0,3840,2160]]}'), [{ id: "\\\\?\\DISPLAY#1", path: "C:\\w.jpg", x: 0, y: 0, w: 3840, h: 2160 }]);
  assert.deepEqual(parseMonitors("мусор"), []);
  assert.deepEqual(neededSize([{ bounds: { width: 2560, height: 1440 }, scaleFactor: 1.5 }, { bounds: { width: 1920, height: 1080 }, scaleFactor: 1 }]), { w: 3840, h: 2160 });
  assert.deepEqual(neededSize([{ bounds: { width: 7680, height: 2160 }, scaleFactor: 2 }]), { w: 7680, h: 2160 });
});
