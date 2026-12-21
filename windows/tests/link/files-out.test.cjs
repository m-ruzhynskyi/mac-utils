"use strict";
// §7.3: файлы ПК → Mac — зеркало §7.2. Двойник подключения (port): что ушло текстом и кусками. Временные файлы — в tmp.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const os = require("os");
const path = require("path");
const crypto = require("crypto");
const P = require("../../link/protocol");
const { OUT, collect, sha256Prefix, FileSender } = require("../../link/files-out");

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function until(cond, ms = 3000, what = "условие") {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await cond()) return; await sleep(5); }
  throw new Error(`не дождались: ${what}`);
}
const sha = (b) => crypto.createHash("sha256").update(b).digest("hex");
function tmp(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mu-out-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

/** Подключение Mac: caps, тексты и куски (sendBinary отвечает сразу, как сокет). */
function port(caps = [P.MAC_CAPS.filesIn]) {
  const p = { caps, texts: [], chunks: [], down: false };
  p.send = (type, fields) => p.texts.push({ type, ...fields });
  p.sendBinary = (buf, sent) => { if (p.down) return setImmediate(() => sent(new Error("closed"))); p.chunks.push(P.decodeChunk(buf)); setImmediate(() => sent(null)); };
  p.last = (type) => [...p.texts].reverse().find((m) => m.type === type);
  return p;
}
function sender() {
  const s = new FileSender();
  s.events = [];
  s.on("event", (e) => s.events.push(e));
  return s;
}

test("collect: файлы и папки со структурой через «/», пустые папки и повторы — нет, пропавшие — в missing", async (t) => {
  const d = tmp(t);
  fs.mkdirSync(path.join(d, "Смета", "Чертежи", "пусто"), { recursive: true });
  fs.writeFileSync(path.join(d, "Смета", "v3.pdf"), "pdf");
  fs.writeFileSync(path.join(d, "Смета", "Чертежи", "план.dwg"), "dwg!");
  fs.writeFileSync(path.join(d, "a.txt"), "a");
  const r = await collect([path.join(d, "Смета"), path.join(d, "a.txt"), path.join(d, "a.txt"), path.join(d, "нет")]);
  assert.deepEqual(new Set(r.items.map((i) => i.name)), new Set(["Смета/v3.pdf", "Смета/Чертежи/план.dwg", "a.txt"]));
  assert.equal(r.total, 3 + 4 + 1);
  assert.deepEqual(r.missing, [path.join(d, "нет")]);
});

test("sha256Prefix: первые size байт; файл короче — null", async (t) => {
  const d = tmp(t);
  const f = path.join(d, "x");
  fs.writeFileSync(f, "привет, Mac\nи ещё");
  assert.equal(await sha256Prefix(f, 18), sha(Buffer.from("привет, Mac\n")));
  assert.equal(await sha256Prefix(f, 1000), null);
  assert.equal(await sha256Prefix(f, 0), sha(Buffer.alloc(0)));
});

test("пакет: offer → accept → куски по 256 КиБ, без ack не больше 16 МиБ и без тайм-аута; ack — дальше; done → следующий; итог", async (t) => {
  const d = tmp(t);
  const big = crypto.randomBytes(20 * 1024 * 1024 + 5), small = Buffer.from("привет, Mac\n");
  fs.writeFileSync(path.join(d, "big.bin"), big); fs.writeFileSync(path.join(d, "v3.pdf"), small);
  const s = sender(), p = port();
  s.linkUp(p);
  assert.equal(s.start([{ path: path.join(d, "big.bin"), name: "big.bin", size: big.length }, { path: path.join(d, "v3.pdf"), name: "Смета/v3.pdf", size: small.length }]), true);
  assert.equal(s.start([]), false, "один пакет за раз");
  await until(() => p.last("file-offer"));
  const offer = p.last("file-offer");
  assert.equal(offer.name, "big.bin"); assert.equal(offer.size, big.length); assert.equal(offer.sha256, sha(big));
  assert.equal(offer.batchSize, big.length + small.length, "сколько осталось в пакете вместе с этим файлом");
  assert.match(offer.file, /^[0-9a-f-]{36}$/); assert.match(offer.batch, /^[0-9a-f-]{36}$/);
  assert.equal(p.chunks.length, 0, "до file-accept кусков нет");
  s.received({ type: "file-accept", file: offer.file, offset: 0, name: "big.bin" });
  await until(() => p.chunks.length === OUT.window / OUT.chunk, 3000, "окно 16 МиБ");
  await sleep(300);
  assert.equal(p.chunks.length, OUT.window / OUT.chunk, "без file-ack — стоим, ошибки нет (Mac бережёт стрим, §7.4)");
  assert.equal(s.busy, true);
  assert.ok(p.chunks.every((c, i) => c.kind === P.CHUNK.kindFile && c.transfer === offer.file && c.offset === i * OUT.chunk));
  s.received({ type: "file-ack", file: offer.file, offset: 4 * 1024 * 1024 });
  await until(() => p.chunks.length === 20 * 1024 * 1024 / OUT.chunk, 3000, "ещё 4 МиБ — снова до окна");
  await sleep(100);
  assert.equal(p.chunks.length, 20 * 1024 * 1024 / OUT.chunk, "сверх окна — нет");
  s.received({ type: "file-ack", file: offer.file, offset: 8 * 1024 * 1024 });
  await until(() => p.chunks.reduce((n, c) => n + c.data.length, 0) === big.length, 3000, "весь файл");
  assert.ok(Buffer.concat(p.chunks.map((c) => c.data)).equals(big));
  s.received({ type: "file-ack", file: offer.file, offset: big.length });
  s.received({ type: "file-done", file: offer.file, name: "big.bin" });
  await until(() => p.texts.filter((m) => m.type === "file-offer").length === 2);
  const o2 = p.last("file-offer");
  assert.equal(o2.batch, offer.batch); assert.equal(o2.batchSize, small.length); assert.equal(o2.name, "Смета/v3.pdf");
  s.received({ type: "file-accept", file: o2.file, offset: 0 });
  await until(() => p.chunks.some((c) => c.transfer === o2.file));
  s.received({ type: "file-done", file: o2.file, name: "Смета/v3 (2).pdf" });
  const done = s.events.at(-1);
  assert.equal(done.type, "done");
  assert.deepEqual(done.names, ["big.bin", "Смета/v3 (2).pdf"]);
  assert.equal(done.count, 2); assert.equal(done.bytes, big.length + small.length);
  assert.ok(s.events.some((e) => e.type === "progress"));
  assert.equal(s.busy, false);
});

test("обрыв: ждём сколько угодно; после переподключения — тот же file, sha256, size; Mac говорит смещение — докачка с него", async (t) => {
  const d = tmp(t);
  const data = crypto.randomBytes(3 * 1024 * 1024);
  fs.writeFileSync(path.join(d, "a.bin"), data);
  const s = sender(), p1 = port();
  s.linkUp(p1);
  s.start([{ path: path.join(d, "a.bin"), name: "a.bin", size: data.length }]);
  await until(() => p1.last("file-offer"));
  const o1 = p1.last("file-offer");
  s.received({ type: "file-accept", file: o1.file, offset: 0 });
  await until(() => p1.chunks.length >= 2);
  p1.down = true;
  s.linkDown();
  assert.equal(s.events.at(-1).type, "waiting");
  await sleep(100);
  const p2 = port();
  s.linkUp(p2);
  await until(() => p2.last("file-offer"));
  const o2 = p2.last("file-offer");
  assert.deepEqual([o2.file, o2.sha256, o2.size, o2.batch], [o1.file, o1.sha256, o1.size, o1.batch]);
  s.received({ type: "file-accept", file: o2.file, offset: 1024 * 1024 });
  await until(() => p2.chunks.reduce((n, c) => n + c.data.length, 0) === 2 * 1024 * 1024);
  assert.equal(p2.chunks[0].offset, 1024 * 1024);
  s.received({ type: "file-done", file: o2.file, name: "a.bin" });
  assert.equal(s.events.at(-1).type, "done");
});

test("отказы Mac: bad-hash — один повтор с начала; bad-name — файл пропущен; busy — снова позже; disabled, no-space — пакет закончен", async (t) => {
  const d = tmp(t);
  for (const n of ["a", "b", "c"]) fs.writeFileSync(path.join(d, n), n.repeat(10));
  const items = ["a", "b", "c"].map((n) => ({ path: path.join(d, n), name: n, size: 10 }));
  const s = sender(), p = port();
  s.linkUp(p);
  s.start(items);
  await until(() => p.last("file-offer"));
  let o = p.last("file-offer");
  s.received({ type: "file-cancel", file: o.file, reason: "bad-hash" });
  await until(() => p.texts.filter((m) => m.type === "file-offer").length === 2, 2000, "повтор после bad-hash");
  assert.equal(p.last("file-offer").file, o.file);
  s.received({ type: "file-cancel", file: o.file, reason: "bad-name" });
  await until(() => p.last("file-offer").name === "b");
  o = p.last("file-offer");
  // busy: снова через OUT.busyRetryMs (в тесте — подменённый таймер).
  const timers = [];
  s.timers = { setTimeout: (fn) => { timers.push(fn); return 1; }, clearTimeout: () => {} };
  s.received({ type: "file-cancel", file: o.file, reason: "busy" });
  assert.equal(timers.length, 1);
  timers[0]();
  await until(() => p.texts.filter((m) => m.type === "file-offer" && m.name === "b").length === 2);
  s.received({ type: "file-cancel", file: o.file, reason: "no-space" });
  assert.deepEqual(s.events.at(-1), { type: "failed", reason: "no-space" });
  assert.equal(s.busy, false);
  // disabled — тоже конец.
  s.start(items);
  await until(() => p.texts.filter((m) => m.type === "file-offer").length >= 5);
  s.received({ type: "file-cancel", file: p.last("file-offer").file, reason: "disabled" });
  assert.deepEqual(s.events.at(-1), { type: "failed", reason: "disabled" });
});

test("bad-name у всех — done с пропущенными; Mac без files-in — unsupported; нет связи — waiting; отвязали — failed not-paired", async (t) => {
  const d = tmp(t);
  fs.writeFileSync(path.join(d, "a"), "a");
  const items = [{ path: path.join(d, "a"), name: "a", size: 1 }];
  const s = sender(), p = port();
  s.linkUp(p);
  s.start(items);
  await until(() => p.last("file-offer"));
  s.received({ type: "file-cancel", file: p.last("file-offer").file, reason: "bad-name" });
  assert.deepEqual(s.events.at(-1).skipped, ["a"]);
  assert.equal(s.events.at(-1).type, "done");

  const old = sender();
  old.linkUp(port([]));
  old.start(items);
  assert.deepEqual(old.events.at(-1), { type: "unsupported" });

  const off = sender();
  off.start(items);
  assert.deepEqual(off.events.at(-1), { type: "waiting" });
  off.abort("not-paired");
  assert.deepEqual(off.events.at(-1), { type: "failed", reason: "not-paired" });
});

test("отмена: на связи — file-cancel с sha256 и size; без связи — после следующего подключения", async (t) => {
  const d = tmp(t);
  const data = crypto.randomBytes(1024);
  fs.writeFileSync(path.join(d, "a"), data);
  const items = [{ path: path.join(d, "a"), name: "a", size: data.length }];
  const s = sender(), p = port();
  s.linkUp(p);
  s.start(items);
  await until(() => p.last("file-offer"));
  const o = p.last("file-offer");
  s.received({ type: "file-accept", file: o.file, offset: 0 });
  s.cancel();
  assert.deepEqual(p.last("file-cancel"), { type: "file-cancel", file: o.file, reason: "cancelled", sha256: sha(data), size: data.length });
  assert.deepEqual(s.events.at(-1), { type: "cancelled" });
  // Без связи: оборвалось после offer — отмена уйдёт после переподключения.
  s.start(items);
  await until(() => p.texts.filter((m) => m.type === "file-offer").length === 2);
  const o2 = p.last("file-offer");
  s.received({ type: "file-accept", file: o2.file, offset: 0 });
  s.linkDown();
  s.cancel();
  const p2 = port();
  s.linkUp(p2);
  assert.deepEqual(p2.texts, [{ type: "file-cancel", file: o2.file, reason: "cancelled", sha256: sha(data), size: data.length }]);
});

test("ревью pc-files №1 (Н7): корень диска («C:\\», «D:», «C:\"» от Проводника) — не папка пакета, в missing", async () => {
  const FO = require("../../link/files-out");
  for (const p of ["C:\\", "C:", "D:/", "\\\\?\\C:\\", "/"]) assert.equal(FO.isDriveRoot(p), true, p);
  for (const p of ["C:\\Users", "D:\\Фото", "\\\\nas\\share"]) assert.equal(FO.isDriveRoot(p), false, p);
  const r = await FO.collect(["C:\\", "D:"]);
  assert.deepEqual(r.items, []);
  assert.deepEqual(r.missing, ["C:\\", "D:"]);
});
