"use strict";
// MU Link §7.2: приём файлов на ПК — имена для Windows, только внутри «С Mac», место до начала, докачка по sha256+size,
// «(2)» при совпадении, отмена. Пишет только во временную папку.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const os = require("os");
const path = require("path");
const crypto = require("crypto");
const { FILES, cleanSegment, safeRelative, inside, FileReceiver } = require("../../link/files");

function tmp(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mu-files-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}
const sha = (b) => crypto.createHash("sha256").update(b).digest("hex");
function receiver(t, extra = {}) {
  const dir = tmp(t);
  const folder = path.join(dir, "С Mac");
  const r = new FileReceiver({ folder: () => folder, indexFile: path.join(dir, "index.json"), ...extra });
  return { r, folder, dir };
}
async function sendAll(r, st, data, from = 0) {
  const out = [];
  for (let off = from; off < data.length; off += 256 * 1024) out.push(...(await r.chunk(st, { offset: off, data: data.subarray(off, off + 256 * 1024) })));
  return out;
}

test("имена: запрещённые символы, точки в конце, зарезервированные, длина; выход из папки — нельзя", () => {
  assert.equal(cleanSegment('a<b>c:d"e|f?g*h'), "a_b_c_d_e_f_g_h");
  assert.equal(cleanSegment("отчёт. . "), "отчёт");
  assert.equal(cleanSegment("CON"), "_CON");
  assert.equal(cleanSegment("lpt1.txt"), "_lpt1.txt");
  assert.equal(cleanSegment("console.txt"), "console.txt");
  assert.equal(cleanSegment("a\\b"), "a_b", "обратная косая с Mac — символ, не разделитель");
  const long = cleanSegment("я".repeat(300) + ".xlsx");
  assert.equal(long.length, FILES.maxSegment);
  assert.ok(long.endsWith(".xlsx"));
  assert.deepEqual(safeRelative("Отчёты/март.xlsx"), ["Отчёты", "март.xlsx"]);
  for (const bad of ["", "/etc/passwd", "\\\\server\\share", "C:/Windows/x", "c:x", "../x", "a/../../x", "a//b", "./a", "a/.", "...", " ."]) {
    assert.equal(safeRelative(bad), null, JSON.stringify(bad));
  }
  const base = path.join(os.tmpdir(), "base");
  assert.ok(inside(base, ["a", "b.txt"]).startsWith(path.resolve(base)));
  assert.equal(inside(base, [".."]), null);
  assert.equal(inside(base, []), null);
});

test("файл целиком: временное .mu-part, ack каждые 4 МиБ и в конце, sha256 → имя, done", async (t) => {
  const { r, folder } = receiver(t);
  const data = crypto.randomBytes(9 * 1024 * 1024 + 123);
  const res = await r.offer({ file: "F1", name: "Отчёты/март.xlsx", size: data.length, sha256: sha(data), batchSize: data.length });
  assert.deepEqual(res.accept, { offset: 0, name: "Отчёты/март.xlsx" });
  assert.ok(res.state.temp.endsWith(".mu-part"));
  assert.ok(fs.existsSync(res.state.temp), "временный файл рядом");
  const out = await sendAll(r, res.state, data);
  assert.deepEqual(out.filter((m) => m.type === "file-ack").map((m) => m.fields.offset), [4 * 1024 * 1024, 8 * 1024 * 1024, data.length]);
  assert.deepEqual(out.at(-1), { type: "file-done", fields: { file: "f1", name: "Отчёты/март.xlsx" } });
  assert.ok(fs.readFileSync(path.join(folder, "Отчёты", "март.xlsx")).equals(data));
  assert.equal(fs.existsSync(res.state.temp), false);
  // То же имя ещё раз — «март (2).xlsx».
  const small = Buffer.from("второй");
  const again = await r.offer({ file: "F2", name: "Отчёты/март.xlsx", size: small.length, sha256: sha(small) });
  const out2 = await sendAll(r, again.state, small);
  assert.equal(out2.at(-1).fields.name, "Отчёты/март (2).xlsx");
  // Пустой файл.
  const empty = await r.offer({ file: "F3", name: "пусто.txt", size: 0, sha256: sha(Buffer.alloc(0)) });
  assert.equal(empty.state.got, empty.state.size);
  assert.equal((await r.finish(empty.state)).at(-1).type, "file-done");
  // Имя с запрещёнными символами — заменено, файл внутри папки.
  const odd = await r.offer({ file: "F4", name: 'итог: "март"?.txt', size: 1, sha256: sha(Buffer.from("x")) });
  assert.equal(odd.accept.name, "итог_ _март__.txt");
});

test("обрыв: недокачанное находится по sha256+size, докачка с места; через 7 дней — удаляется", async (t) => {
  let now = 1_000_000;
  const { r, folder, dir } = receiver(t, { now: () => now });
  const data = crypto.randomBytes(3 * 256 * 1024 + 10);
  const first = await r.offer({ file: "A", name: "большой.bin", size: data.length, sha256: sha(data) });
  await r.chunk(first.state, { offset: 0, data: data.subarray(0, 256 * 1024) });
  await r.chunk(first.state, { offset: 256 * 1024, data: data.subarray(256 * 1024, 512 * 1024) });
  // Переподключение: новый приёмник с тем же индексом (как после перезапуска Share).
  const r2 = new FileReceiver({ folder: () => folder, indexFile: path.join(dir, "index.json"), now: () => now });
  const again = await r2.offer({ file: "A", name: "большой.bin", size: data.length, sha256: sha(data) });
  assert.equal(again.accept.offset, 512 * 1024, "с места обрыва");
  const out = await sendAll(r2, again.state, data, 512 * 1024);
  assert.equal(out.at(-1).type, "file-done");
  assert.ok(fs.readFileSync(path.join(folder, "большой.bin")).equals(data));
  // Старое недокачанное чистится.
  const other = crypto.randomBytes(100);
  const part = await r2.offer({ file: "B", name: "старое.bin", size: 1000, sha256: sha(other) });
  await r2.chunk(part.state, { offset: 0, data: other });
  now += 8 * 86400000;
  await r2.cleanup();
  assert.equal(fs.existsSync(part.state.temp), false);
  assert.deepEqual(r2.index, {});
});

test("отказы: мало места — до начала; не тот sha256 — bad-hash; не по порядку — io; плохое имя; выключено; отмена", async (t) => {
  const { r } = receiver(t, { free: async () => 100 * 1024 * 1024 });
  const big = await r.offer({ file: "X", name: "x.bin", size: 50 * 1024 * 1024, sha256: "ab".repeat(32), batchSize: 50 * 1024 * 1024 });
  assert.deepEqual(big, { cancel: "no-space" }, "64 МиБ запаса");
  const ok = await r.offer({ file: "Y", name: "y.bin", size: 4, sha256: "00".repeat(32) });
  const bad = await sendAll(r, ok.state, Buffer.from("abcd"));
  assert.deepEqual(bad.at(-1), { type: "file-cancel", fields: { file: "y", reason: "bad-hash" } });
  assert.equal(fs.existsSync(ok.state.temp), false);
  const data = Buffer.from("hello");
  const st = (await r.offer({ file: "Z", name: "z.txt", size: data.length, sha256: sha(data) })).state;
  assert.deepEqual(await r.chunk(st, { offset: 3, data: data.subarray(3) }), [{ type: "file-cancel", fields: { file: "z", reason: "io" } }]);
  for (const name of ["../секрет.txt", "/abs.txt", "C:/x.txt", "a//b"]) {
    assert.deepEqual(await r.offer({ file: "N", name, size: 1, sha256: sha(Buffer.from("x")) }), { cancel: "bad-name" }, name);
  }
  const off = new FileReceiver({ folder: () => os.tmpdir(), enabled: () => false });
  assert.deepEqual(await off.offer({ file: "D", name: "d.txt", size: 1, sha256: sha(Buffer.from("x")) }), { cancel: "disabled" });
  const c = (await r.offer({ file: "C", name: "c.bin", size: 10, sha256: sha(Buffer.alloc(10)) })).state;
  await r.chunk(c, { offset: 0, data: Buffer.alloc(4) });
  await r.cancel(c);
  assert.equal(fs.existsSync(c.temp), false, "отмена — временный файл удалён");
});

// Сервер целиком с двойником Mac: приём — только связанному Mac после ready (§6.1), куски по сети, докачка после обрыва.
const { makeServer, mac, until, fromSeed, P } = require("./helpers.cjs");

test("сервер: связанный Mac шлёт файл кусками → «С Mac»; чужой — not-paired; обрыв — докачка", async (t) => {
  const dir = tmp(t);
  const folder = path.join(dir, "С Mac");
  const { server } = makeServer({ filesFolder: () => folder, filesIndex: path.join(dir, "index.json") });
  t.after(() => server.stop());
  assert.ok(P.CAPS.includes("files"));
  const key = fromSeed(crypto.randomBytes(32));
  const m = await mac(server, { key, code: server.openPairing() });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  assert.ok(m.pc.caps.includes("files"));

  const data = crypto.randomBytes(5 * 256 * 1024 + 7);
  const file = crypto.randomUUID();
  const offer = { file, name: "Папка/данные.bin", size: data.length, sha256: sha(data), batch: crypto.randomUUID(), batchSize: data.length };
  m.send("file-offer", offer);
  const acc = await m.waitFor((f) => f.type === "file-accept" && f.file === file, 3000, "file-accept");
  assert.equal(acc.offset, 0);
  // Два куска — и обрыв.
  for (const off of [0, 256 * 1024]) m.conn.sendBinary(P.encodeChunk(P.CHUNK.kindFile, file, off, data.subarray(off, off + 256 * 1024)));
  await until(() => fs.readdirSync(path.join(folder, "Папка")).some((n) => n.endsWith(".mu-part") && fs.statSync(path.join(folder, "Папка", n)).size === 512 * 1024), 3000, "записано 2 куска");
  m.conn.close();
  // Тот же Mac снова: докачка с 512 КиБ.
  const m2 = await mac(server, { key });
  await m2.waitFor((f) => f.type === "ready", 3000, "ready 2");
  m2.send("file-offer", offer);
  const acc2 = await m2.waitFor((f) => f.type === "file-accept" && f.file === file, 3000, "file-accept 2");
  assert.equal(acc2.offset, 512 * 1024, "докачка с места обрыва");
  for (let off = acc2.offset; off < data.length; off += 256 * 1024) m2.conn.sendBinary(P.encodeChunk(P.CHUNK.kindFile, file, off, data.subarray(off, off + 256 * 1024)));
  const done = await m2.waitFor((f) => f.type === "file-done" && f.file === file, 5000, "file-done");
  assert.equal(done.name, "Папка/данные.bin");
  assert.ok(fs.readFileSync(path.join(folder, "Папка", "данные.bin")).equals(data));

  // Чужой Mac: даже до проверки подписи файл не принимается.
  const stranger = await mac(server, { raw: true });
  stranger.send("file-offer", { ...offer, file: crypto.randomUUID() });
  const no = await stranger.waitFor((f) => f.type === "file-cancel", 3000, "отказ чужому");
  assert.equal(no.reason, "not-paired");
  assert.equal(fs.readdirSync(folder).length, 1, "ничего лишнего");
});

test("ревью #237: NFC, длинное имя .mu-part, COM¹/CONIN$, отмена по ключу sha256+size", async (t) => {
  const { partPath } = require("../../link/files");
  // NFD («й» = «и» + знак) → NFC: тот же файл находит то же имя.
  const nfd = "Звіт й ї.txt".normalize("NFD");
  assert.notEqual(nfd, "Звіт й ї.txt");
  assert.deepEqual(safeRelative(nfd), ["Звіт й ї.txt"]);
  const { r, folder } = receiver(t);
  const x = Buffer.from("x");
  const first = await r.offer({ file: "A", name: "Звіт й ї.txt", size: 1, sha256: sha(x) });
  await sendAll(r, first.state, x);
  const second = await r.offer({ file: "B", name: nfd, size: 1, sha256: sha(x) });
  const out = await sendAll(r, second.state, x);
  assert.equal(out.at(-1).fields.name, "Звіт й ї (2).txt", "совпало после NFC — «(2)»");
  // Сегмент 250 символов: временное имя не длиннее 255.
  const long = "я".repeat(245) + ".xlsx";
  assert.ok(partPath(path.join(folder, long)).length - folder.length - 1 <= 255);
  const lp = await r.offer({ file: "L", name: long, size: 1, sha256: sha(x) });
  assert.ok(lp.accept, "не io");
  assert.ok(path.basename(lp.state.temp).length <= 255);
  assert.equal((await sendAll(r, lp.state, x)).at(-1).type, "file-done");
  for (const n of ["COM¹.txt", "lpt³", "CONIN$", "conout$.log"]) assert.ok(cleanSegment(n).startsWith("_"), n);
  // Отмена по ключу: недокачанное есть — убрано; нет — ничего.
  const big = crypto.randomBytes(300 * 1024);
  const part = await r.offer({ file: "P", name: "большой.bin", size: big.length, sha256: sha(big) });
  await r.chunk(part.state, { offset: 0, data: big.subarray(0, 256 * 1024) });
  assert.ok(fs.existsSync(part.state.temp));
  assert.equal(await r.cancelKey(sha(big).toUpperCase(), big.length), true);
  assert.equal(fs.existsSync(part.state.temp), false);
  assert.equal(await r.cancelKey(sha(big), big.length), false);
});

test("сервер: отменили без связи — file-cancel с sha256+size после переподключения убирает .mu-part; чужому — нет", async (t) => {
  const dir = tmp(t);
  const folder = path.join(dir, "С Mac");
  const { server } = makeServer({ filesFolder: () => folder, filesIndex: path.join(dir, "index.json") });
  t.after(() => server.stop());
  const key = fromSeed(crypto.randomBytes(32));
  const m = await mac(server, { key, code: server.openPairing() });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  const data = crypto.randomBytes(3 * 256 * 1024);
  const file = crypto.randomUUID();
  m.send("file-offer", { file, name: "отменённый.bin", size: data.length, sha256: sha(data), batchSize: data.length });
  await m.waitFor((f) => f.type === "file-accept" && f.file === file, 3000, "file-accept");
  m.conn.sendBinary(P.encodeChunk(P.CHUNK.kindFile, file, 0, data.subarray(0, 256 * 1024)));
  const parts = () => fs.readdirSync(folder).filter((n) => n.endsWith(".mu-part"));
  await until(() => parts().length === 1 && fs.statSync(path.join(folder, parts()[0])).size === 256 * 1024, 3000, "записан кусок");
  // Обрыв: старая сессия больше ничего не пишет.
  m.conn.close();
  await until(() => m.closed !== null, 3000, "обрыв");
  // Чужой Mac с тем же ключом недокачанного — не трогает.
  const stranger = await mac(server, { raw: true });
  stranger.send("file-cancel", { file, reason: "cancelled", sha256: sha(data), size: data.length });
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(parts().length, 1, "чужому — нельзя");
  // Тот же Mac после переподключения говорит об отмене.
  const m2 = await mac(server, { key });
  await m2.waitFor((f) => f.type === "ready", 3000, "ready 2");
  m2.send("file-cancel", { file, reason: "cancelled", sha256: sha(data), size: data.length });
  await until(() => parts().length === 0, 3000, ".mu-part убран");
});
