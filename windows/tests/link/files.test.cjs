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
// Ключ Mac, бросившего пакет (Р2-1): новые файлы пакета — только от него.
const MAC = "bWFjLWtleS1mb3ItdGVzdHM";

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
  assert.deepEqual(res.accept, { offset: 0, name: "Отчёты/март.xlsx", kind: "default" }, "§7.2: kind у ПК с \"files-drop\"");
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
  const stranger = await mac(server, { raw: true, old: true });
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
  const stranger = await mac(server, { raw: true, old: true });
  stranger.send("file-cancel", { file, reason: "cancelled", sha256: sha(data), size: data.length });
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(parts().length, 1, "чужому — нельзя");
  // Тот же Mac после переподключения говорит об отмене.
  const m2 = await mac(server, { key });
  await m2.waitFor((f) => f.type === "ready", 3000, "ready 2");
  m2.send("file-cancel", { file, reason: "cancelled", sha256: sha(data), size: data.length });
  await until(() => parts().length === 0, 3000, ".mu-part убран");
});

test("§7.2 папка под курсором: пакет с запомненной папкой — туда, kind/folder в accept; незнакомый batch и пропавшая папка — «С Mac»", async (t) => {
  const { r, folder, dir } = receiver(t, { batchFile: null });
  const target = path.join(dir, "Документы", "Звіти");
  fs.mkdirSync(target, { recursive: true });
  const data = Buffer.from("привет, ПК\n");
  await r.setBatchTarget("6BA7B811-9DAD-11D1-80B4-00C04FD430C8", { kind: "folder", dir: target, folder: "Звіти" }, { pub: MAC });
  const res = await r.offer({ file: "F1", name: "Квартал/март.xlsx", size: data.length, sha256: sha(data), batch: "6ba7b811-9dad-11d1-80b4-00c04fd430c8", batchSize: data.length }, { pub: MAC });
  assert.deepEqual(res.accept, { offset: 0, name: "Квартал/март.xlsx", kind: "folder", folder: "Звіти" });
  const out = await sendAll(r, res.state, data);
  assert.equal(out.at(-1).type, "file-done");
  assert.ok(fs.readFileSync(path.join(target, "Квартал", "март.xlsx")).equals(data), "в папке под курсором, со структурой пакета");
  // Не та папка (незнакомый batch) — «С Mac».
  const other = await r.offer({ file: "F2", name: "a.txt", size: data.length, sha256: sha(data), batch: "00000000-0000-0000-0000-000000000000", batchSize: data.length }, { pub: MAC });
  assert.equal(other.accept.kind, "default");
  assert.ok(other.state.target.startsWith(path.resolve(folder)));
  // «default» не запоминается; папку удалили — «С Mac».
  await r.setBatchTarget("11111111-1111-1111-1111-111111111111", { kind: "default", dir: null }, { pub: MAC });
  assert.equal(r.batches["11111111-1111-1111-1111-111111111111"], undefined);
  await r.setBatchTarget("22222222-2222-2222-2222-222222222222", { kind: "desktop", dir: path.join(dir, "нет такой"), folder: "" }, { pub: MAC });
  const gone = await r.offer({ file: "F3", name: "b.txt", size: 1, sha256: sha(Buffer.from("x")), batch: "22222222-2222-2222-2222-222222222222", batchSize: 1 }, { pub: MAC });
  assert.equal(gone.accept.kind, "default");
});

test("§7.2: папка пакета хранится 7 дней (и после перезапуска); метка «из интернета» на готовом файле; тост — один на пакет", async (t) => {
  let now = 1_000_000;
  const marked = [], batches = [];
  const { r, dir } = receiver(t, { batchFile: null, now: () => now, markWeb: async (f) => { marked.push(f); throw new Error("FAT32"); }, onBatch: (b) => batches.push(b) });
  const batchFile = path.join(dir, "batches.json");
  r.batchFile = batchFile;
  const target = path.join(dir, "Рабочий стол");
  fs.mkdirSync(target);
  await r.setBatchTarget("6ba7b811-9dad-11d1-80b4-00c04fd430c8", { kind: "desktop", dir: target, folder: "" }, { pub: MAC });
  const again = new FileReceiver({ folder: () => path.join(dir, "С Mac"), batchFile, now: () => now });
  assert.equal(again.batches["6ba7b811-9dad-11d1-80b4-00c04fd430c8"].kind, "desktop", "после перезапуска MU Station");
  // Два файла пакета: batchSize — сколько осталось вместе с этим файлом.
  const a = Buffer.from("первый"), b = Buffer.from("второй файл");
  const batch = "6ba7b811-9dad-11d1-80b4-00c04fd430c8";
  const r1 = await r.offer({ file: "A", name: "a.txt", size: a.length, sha256: sha(a), batch, batchSize: a.length + b.length }, { pub: MAC });
  await sendAll(r, r1.state, a);
  assert.equal(batches.length, 0, "пакет ещё не весь");
  const r2 = await r.offer({ file: "B", name: "b.txt", size: b.length, sha256: sha(b), batch, batchSize: b.length }, { pub: MAC });
  const out = await sendAll(r, r2.state, b);
  assert.equal(out.at(-1).type, "file-done", "метка не записалась — файл всё равно принят");
  assert.equal(marked.length, 2);
  assert.ok(marked.every((f) => f.startsWith(target)));
  assert.equal(batches.length, 1);
  assert.equal(batches[0].count, 2); assert.equal(batches[0].bytes, a.length + b.length); assert.equal(batches[0].kind, "desktop");
  // Через 7 дней папка пакета забыта.
  now += 8 * 86400000;
  await r.cleanup();
  assert.deepEqual(r.batches, {});
});

test("markFromInternet: только Windows — поток Zone.Identifier с ZoneId=3; на других системах ничего не пишет", async (t) => {
  const { markFromInternet, ZONE_IDENTIFIER } = require("../../link/files");
  assert.equal(ZONE_IDENTIFIER, "[ZoneTransfer]\r\nZoneId=3\r\n");
  const d = tmp(t);
  const f = path.join(d, "x.txt");
  fs.writeFileSync(f, "x");
  assert.equal(await markFromInternet(f, "darwin"), false);
  assert.deepEqual(fs.readdirSync(d), ["x.txt"], "без лишних файлов «x.txt:Zone.Identifier»");
});

test("ревью pc-files №1: Cf-символы в именах → «_»; запас места — по max(batchSize, size); кусок сверх size — io и .mu-part удалён", async (t) => {
  assert.equal(cleanSegment("отчёт\u202Efdp.exe"), "отчёт_fdp.exe", "RLO не перевернёт расширение");
  for (const ch of ["\u200B", "\u200C", "\u200D", "\u200E", "\u200F", "\u202A", "\u202B", "\u202C", "\u202D", "\u202E", "\u2066", "\u2067", "\u2068", "\u2069", "\uFEFF", "\u00AD", "\u061C"]) {
    assert.equal(cleanSegment(`a${ch}b.txt`), "a_b.txt", `U+${ch.codePointAt(0).toString(16)}`);
  }
  assert.equal(cleanSegment("Звіт 2026.pdf"), "Звіт 2026.pdf");
  const { r } = receiver(t, { free: async () => 100 * 1024 * 1024 });
  // Mac занизил batchSize (1 байт) — запас всё равно по size.
  assert.deepEqual(await r.offer({ file: "S", name: "s.bin", size: 50 * 1024 * 1024, sha256: "ab".repeat(32), batchSize: 1 }), { cancel: "no-space" });
  const st = (await r.offer({ file: "O", name: "o.bin", size: 4, sha256: sha(Buffer.from("abcd")) })).state;
  assert.deepEqual(await r.chunk(st, { offset: 0, data: Buffer.from("abcdef") }), [{ type: "file-cancel", fields: { file: "o", reason: "io" } }]);
  assert.equal(fs.existsSync(st.temp), false);
});

test("ревью pc-files №1: под курсором — файл с папкой в новую верхнюю папку пакета «(2)»; в папку под курсором не записать (EACCES) — «С Mac»", async (t) => {
  const { r, folder, dir } = receiver(t, { batchFile: path.join(path.dirname(path.join(os.tmpdir(), "x")), `mu-b-${crypto.randomUUID()}.json`) });
  t.after(() => fs.rmSync(r.batchFile, { force: true }));
  const target = path.join(dir, "Робочий стіл");
  fs.mkdirSync(path.join(target, "Фото"), { recursive: true });
  fs.writeFileSync(path.join(target, "Фото", "старе.jpg"), "старе");
  const batch = crypto.randomUUID();
  await r.setBatchTarget(batch, { kind: "desktop", dir: target, folder: "" }, { pub: MAC });
  const d = Buffer.from("jpg");
  const a = await r.offer({ file: "A", name: "Фото/1.jpg", size: d.length, sha256: sha(d), batch, batchSize: 10 }, { pub: MAC });
  assert.equal(a.accept.name, "Фото (2)/1.jpg");
  await sendAll(r, a.state, d);
  const flat = await r.offer({ file: "B", name: "readme.txt", size: d.length, sha256: sha(d), batch, batchSize: 10 }, { pub: MAC });
  assert.equal(flat.accept.name, "readme.txt", "файл без папки — прямо в цель");
  await sendAll(r, flat.state, d);
  // Перезапуск MU Station посреди пакета: «Фото (2)» помнится с пакетом.
  const r2 = new FileReceiver({ folder: () => folder, indexFile: path.join(dir, "index.json"), batchFile: r.batchFile });
  const again = await r2.offer({ file: "C", name: "Фото/2.jpg", size: d.length, sha256: sha(d), batch, batchSize: 10 }, { pub: MAC });
  assert.equal(again.accept.name, "Фото (2)/2.jpg");
  assert.deepEqual(fs.readdirSync(path.join(target, "Фото")), ["старе.jpg"], "в существующую папку не пишем");
  // «С Mac» (default) — структура как есть, без новой верхней папки.
  const def = await r.offer({ file: "D", name: "Фото/3.jpg", size: d.length, sha256: sha(d) });
  assert.equal(def.accept.name, "Фото/3.jpg");

  if (process.platform !== "win32" && process.getuid?.() !== 0) {
    const ro = path.join(dir, "Только чтение");
    fs.mkdirSync(ro); fs.chmodSync(ro, 0o555);
    const b2 = crypto.randomUUID();
    await r.setBatchTarget(b2, { kind: "folder", dir: ro, folder: "Только чтение" }, { pub: MAC });
    const res = await r.offer({ file: "E", name: "e.txt", size: d.length, sha256: sha(d), batch: b2, batchSize: d.length }, { pub: MAC });
    fs.chmodSync(ro, 0o755);
    assert.equal(res.accept.kind, "default", "EACCES — в «С Mac», kind default");
    assert.ok(res.state.target.startsWith(path.resolve(folder)));
    assert.equal(r.batches[b2], undefined, "и остальное из пакета — туда же");
  }
});

test("ревью pc-files №1: ссылка (точка соединения) на пути под целью — bad-name; пакетов в mu-link-batches.json не больше 200", async (t) => {
  const { r, dir } = receiver(t, { batchFile: null });
  const target = path.join(dir, "Цель"), outside = path.join(dir, "Чужое");
  fs.mkdirSync(target); fs.mkdirSync(outside);
  fs.symlinkSync(outside, path.join(target, "link"), process.platform === "win32" ? "junction" : "dir");
  assert.equal(await r.realInside(target, path.join(target, "link")), false);
  fs.mkdirSync(path.join(target, "ok", "x"), { recursive: true });
  assert.equal(await r.realInside(target, path.join(target, "ok", "x")), true);
  // Через offer: верхняя папка пакета подменена ссылкой после того, как её выбрали — bad-name, в «Чужое» ничего.
  const batch = crypto.randomUUID();
  await r.setBatchTarget(batch, { kind: "folder", dir: target, folder: "Цель" }, { pub: MAC });
  r.batches[batch].tops = { "фото": "link" };
  const d = Buffer.from("x");
  assert.deepEqual(await r.offer({ file: "L", name: "Фото/a.txt", size: 1, sha256: sha(d), batch, batchSize: 1 }, { pub: MAC }), { cancel: "bad-name" });
  assert.deepEqual(fs.readdirSync(outside), []);

  let now = 1000;
  const capped = new FileReceiver({ folder: () => dir, now: () => now++ });
  for (let i = 0; i < 205; i++) await capped.setBatchTarget(`${String(i).padStart(8, "0")}-0000-0000-0000-000000000000`, { kind: "folder", dir: target, folder: "Цель" }, { pub: MAC });
  assert.equal(Object.keys(capped.batches).length, 200);
  assert.equal(capped.batches["00000000-0000-0000-0000-000000000000"], undefined, "старые выкинуты");
  assert.ok(capped.batches["00000204-0000-0000-0000-000000000000"]);
});

test("ревью pc-files №2 (Р2-1): новый файл в папку пакета — только ≤10 мин после последнего файла пакета и от того же Mac; докачка по ключу — туда же", async (t) => {
  let now = 5_000_000;
  const { r, folder, dir } = receiver(t, { batchFile: null, now: () => now });
  const target = path.join(dir, "Загрузки");
  fs.mkdirSync(target);
  const batch = crypto.randomUUID();
  await r.setBatchTarget(batch, { kind: "folder", dir: target, folder: "Загрузки" }, { pub: MAC });
  assert.equal(r.batches[batch].pub, MAC);
  const d = Buffer.from("dll"), e = Buffer.from("второй"), big = Buffer.alloc(600 * 1024, 7);
  // Другой Mac с тем же batch — «С Mac».
  const other = await r.offer({ file: "X", name: "version.dll", size: d.length, sha256: sha(d), batch, batchSize: 99 }, { pub: "другой-mac" });
  assert.equal(other.accept.kind, "default");
  assert.ok(other.state.target.startsWith(path.resolve(folder)));
  // Без ключа Mac (старый вызов) — тоже «С Mac».
  assert.equal((await r.offer({ file: "Y", name: "y.txt", size: d.length, sha256: sha(d), batch, batchSize: 99 })).accept.kind, "default");
  // Свой Mac, 9 мин — в папку; половина большого файла — недокачано.
  now += 9 * 60_000;
  const half = await r.offer({ file: "B", name: "big.bin", size: big.length, sha256: sha(big), batch, batchSize: 99 }, { pub: MAC });
  assert.equal(half.accept.kind, "folder");
  await r.chunk(half.state, { offset: 0, data: big.subarray(0, 256 * 1024) });
  // Через 11 мин после последнего файла: новый файл — «С Mac», докачка того же (ключ sha256 + size) — в папку пакета.
  now += 11 * 60_000;
  const late = await r.offer({ file: "E", name: "e.txt", size: e.length, sha256: sha(e), batch, batchSize: 99 }, { pub: MAC });
  assert.equal(late.accept.kind, "default", "пакет давно не живой");
  const resume = await r.offer({ file: "B2", name: "big.bin", size: big.length, sha256: sha(big), batch, batchSize: 99 }, { pub: MAC });
  assert.equal(resume.accept.kind, "folder");
  assert.equal(resume.accept.offset, 256 * 1024);
  const out = await sendAll(r, resume.state, big, 256 * 1024);
  assert.equal(out.at(-1).type, "file-done");
  assert.ok(fs.existsSync(path.join(target, "big.bin")));
  // Пакет снова живой (докачка закончилась сейчас) — следующий новый файл в папку.
  assert.equal((await r.offer({ file: "F", name: "f.txt", size: e.length, sha256: sha(e), batch, batchSize: e.length }, { pub: MAC })).accept.kind, "folder");
});

test("ревью pc-files №2 (Р2-3): под курсором верхний сегмент на «.» — с «_»; в «С Mac» — как есть", async (t) => {
  const { r, dir } = receiver(t, { batchFile: null });
  const target = path.join(dir, "Профиль-подпапка");
  fs.mkdirSync(target);
  const batch = crypto.randomUUID();
  await r.setBatchTarget(batch, { kind: "folder", dir: target, folder: "x" }, { pub: MAC });
  const d = Buffer.from("[core]");
  assert.equal((await r.offer({ file: "A", name: ".config/git/config", size: d.length, sha256: sha(d), batch, batchSize: 99 }, { pub: MAC })).accept.name, "_.config/git/config");
  assert.equal((await r.offer({ file: "B", name: ".bashrc", size: d.length, sha256: sha(d), batch, batchSize: 99 }, { pub: MAC })).accept.name, "_.bashrc");
  assert.equal(fs.existsSync(path.join(target, ".config")), false);
  assert.equal((await r.offer({ file: "C", name: ".bashrc", size: d.length, sha256: sha(d) })).accept.name, ".bashrc", "«С Mac» — своя папка, имя как есть");
});

test("ревью pc-files №2 (Р2-9): папка пакета стала ссылкой или больше не годится — «С Mac»; папки создаются по одной, за ссылку ничего не создаётся", async (t) => {
  let good = true;
  const { r, folder, dir } = receiver(t, { batchFile: null, placeOk: async () => good });
  const target = path.join(dir, "Цель"), outside = path.join(dir, "Чужое");
  fs.mkdirSync(target); fs.mkdirSync(outside);
  const batch = crypto.randomUUID();
  await r.setBatchTarget(batch, { kind: "folder", dir: target, folder: "Цель" }, { pub: MAC });
  const d = Buffer.from("x");
  // Проверка места (allowed/forbidden/скрытые) теперь «нет» — «С Mac».
  good = false;
  assert.equal((await r.offer({ file: "A", name: "a.txt", size: 1, sha256: sha(d), batch, batchSize: 9 }, { pub: MAC })).accept.kind, "default");
  good = true;
  // Саму папку цели подменили ссылкой на «Чужое» — «С Mac», в «Чужое» ничего.
  fs.rmSync(target, { recursive: true });
  fs.symlinkSync(outside, target, process.platform === "win32" ? "junction" : "dir");
  const res = await r.offer({ file: "B", name: "Фото/b.txt", size: 1, sha256: sha(d), batch, batchSize: 9 }, { pub: MAC });
  assert.equal(res.accept.kind, "default");
  assert.ok(res.state.target.startsWith(path.resolve(folder)));
  assert.deepEqual(fs.readdirSync(outside), []);
  // mkdirInside: ссылка в середине пути — false, глубже не создаётся.
  const base = path.join(dir, "База");
  fs.mkdirSync(base);
  fs.symlinkSync(outside, path.join(base, "mid"), process.platform === "win32" ? "junction" : "dir");
  assert.equal(await r.mkdirInside(base, path.join(base, "mid", "deep", "er")), false);
  assert.deepEqual(fs.readdirSync(outside), [], "по ту сторону ссылки — ни одной папки");
  assert.equal(await r.mkdirInside(base, path.join(base, "a", "b")), true);
  assert.ok(fs.statSync(path.join(base, "a", "b")).isDirectory());
});
