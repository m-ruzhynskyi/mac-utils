"use strict";
// pc-files: §7.2 «Папка под курсором» (`file-target`) и §7.3 файлы ПК → Mac — сервер ПК против двойника Mac по векторам
// (Tests/Fixtures/mu-link/vectors.json: helloMacFiles, helloPcFiles2, fileTarget*, fileAcceptFolder, fileOfferToMac,
// fileAcceptOnMac, fileCancelDisabled, chunkFile). Пишет только во временную папку; папку под курсором подменяет тест.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const os = require("os");
const path = require("path");
const crypto = require("crypto");
const { makeServer, mac, until, sleep, P, fromSeed } = require("./helpers.cjs");

const VECTORS = JSON.parse(fs.readFileSync(path.join(__dirname, "..", "..", "..", "Tests", "Fixtures", "mu-link", "vectors.json"), "utf8"));
const V = VECTORS.frames;
const sha = (b) => crypto.createHash("sha256").update(b).digest("hex");
function tmp(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mu-pcfiles-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}
const keys = (o) => Object.keys(o).filter((k) => !["v", "type", "id"].includes(k)).sort();

test("векторы pc-files разбираются; поля кадров — как шлёт и ждёт ПК", () => {
  for (const name of ["helloPcFiles2", "helloMacFiles", "fileTarget", "fileTargetBatch", "fileTargetReply", "fileAcceptFolder", "fileOfferToMac", "fileAcceptOnMac", "fileCancelDisabled", "fileCancelOnMac"]) {
    const f = P.decode(JSON.stringify(V[name]));
    assert.equal(f.type, V[name].type, name);
  }
  assert.deepEqual(keys(V.fileTargetReply), ["folder", "kind"]);
  assert.deepEqual(keys(V.fileTarget), ["at", "drag"]);
  assert.deepEqual(keys(V.fileTargetBatch), ["at", "batch", "drag"]);
  assert.equal(V.fileTarget.drag, V.fileTargetBatch.drag, "проба и «бросили» — одно перетаскивание");
  assert.ok(keys(V.fileCancelOnMac).includes("file") && keys(V.fileCancelOnMac).includes("reason"));
  assert.equal(V.fileCancelOnMac.reason, "cancelled");
  assert.deepEqual(keys(V.fileAcceptFolder), ["file", "folder", "kind", "name", "offset"]);
  assert.deepEqual(keys(V.fileOfferToMac), ["batch", "batchSize", "file", "name", "sha256", "size"]);
  // Кусок ПК → Mac — тот же chunkFile (вид 1): ПК кодирует байт в байт так же.
  const c = VECTORS.chunkFile;
  assert.equal(P.encodeChunk(P.CHUNK.kindFile, c.transfer, c.offset, Buffer.from(c.payloadHex, "hex")).toString("hex"), c.frameHex);
});

test("file-target: проба — ответ с тем же id (kind, folder); с batch — папка пакета, file-offer этого пакета ждёт ответа", async (t) => {
  const dir = tmp(t);
  const target = path.join(dir, "Документы", "Звіти");
  fs.mkdirSync(target, { recursive: true });
  let calls = 0, slow = 0;
  fs.mkdirSync(path.join(target, "Квартал")); // уже есть — пакет ляжет в «Квартал (2)», в чужую папку не пишем
  const { server } = makeServer({ filesFolder: () => path.join(dir, "С Mac"), filesIndex: path.join(dir, "index.json"), filesBatches: path.join(dir, "batches.json"),
    streamActive: async () => true,
    dropTarget: async () => { calls++; if (slow) await sleep(slow); return { kind: "folder", dir: target, folder: "Звіти" }; } });
  t.after(() => server.stop());
  const m = await mac(server, { code: server.openPairing(), caps: V.helloMacFiles.caps });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  assert.deepEqual(m.pc.caps, V.helloPcFiles2.caps.filter((c) => P.CAPS.includes(c)).concat("key-update"));
  assert.ok(m.pc.caps.includes("files-drop") && m.pc.caps.includes("files-out"));

  m.send("file-target", { at: V.fileTarget.at, drag: V.fileTarget.drag }, "t1");
  const probe = await m.waitFor((f) => f.type === "file-target" && f.id === "t1", 3000, "ответ пробы");
  assert.deepEqual({ kind: probe.kind, folder: probe.folder }, { kind: V.fileTargetReply.kind, folder: "Звіти" });
  assert.deepEqual(server.files.batches, {}, "проба ничего не запоминает");

  // Бросили: file-target с batch и сразу file-offer — offer ждёт ответа на target (помощник думает 150 мс).
  slow = 150;
  const data = Buffer.from("привет, ПК\n");
  const batch = crypto.randomUUID(), file = crypto.randomUUID();
  m.send("file-target", { at: "cursor", batch, drag: V.fileTarget.drag }, "t2");
  m.send("file-offer", { file, name: "Квартал/март.xlsx", size: data.length, sha256: sha(data), batch, batchSize: data.length }, "o1");
  const acc = await m.waitFor((f) => f.type === "file-accept" && f.file === file, 3000, "accept");
  const tIdx = m.frames.findIndex((f) => f.type === "file-target" && f.id === "t2"), aIdx = m.frames.indexOf(acc);
  assert.ok(tIdx >= 0 && tIdx < aIdx, "сначала ответ на file-target, потом file-accept");
  assert.deepEqual({ kind: acc.kind, folder: acc.folder, name: acc.name }, { kind: "folder", folder: "Звіти", name: "Квартал (2)/март.xlsx" });
  m.conn.sendBinary(P.encodeChunk(P.CHUNK.kindFile, file, 0, data));
  await m.waitFor((f) => f.type === "file-done" && f.file === file, 3000, "done");
  assert.ok(fs.readFileSync(path.join(target, "Квартал (2)", "март.xlsx")).equals(data));
  assert.deepEqual(fs.readdirSync(path.join(target, "Квартал")), [], "в существующую папку ничего не легло");
  // Второй файл того же пакета — в ту же «Квартал (2)» (запомнена с пакетом, и для докачки).
  const d2 = Buffer.from("ще\n"), file2 = crypto.randomUUID();
  m.send("file-offer", { file: file2, name: "Квартал/квітень.xlsx", size: d2.length, sha256: sha(d2), batch, batchSize: data.length + d2.length }, "o2");
  assert.equal((await m.waitFor((f) => f.type === "file-accept" && f.file === file2, 3000, "accept 2")).name, "Квартал (2)/квітень.xlsx");
  assert.equal(JSON.parse(fs.readFileSync(path.join(dir, "batches.json"), "utf8"))[batch].tops["квартал"], "Квартал (2)");
  assert.equal(calls, 2);
});

test("file-target §7.2: без drag, приём выключен, нет стрима Sunshine, batch без свежей пробы, больше 4 проб в секунду — default без вопроса помощнику", async (t) => {
  const dir = tmp(t);
  let calls = 0, stream = true, on = true, now = 1_000_000;
  const { server } = makeServer({ filesFolder: () => path.join(dir, "С Mac"), filesEnabled: () => on, now: () => now,
    streamActive: async () => stream, dropTarget: async () => { calls++; return { kind: "desktop", dir, folder: "" }; } });
  t.after(() => server.stop());
  const m = await mac(server, { code: server.openPairing(), caps: V.helloMacFiles.caps });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  let n = 0;
  const ask = async (extra) => { const id = `g${++n}`; m.send("file-target", { at: "cursor", ...extra }, id); return (await m.waitFor((f) => f.type === "file-target" && f.id === id, 3000, id)).kind; };
  const drag = V.fileTarget.drag;

  assert.equal(await ask({}), "default", "без drag");
  assert.equal(calls, 0);
  assert.equal(await ask({ drag }), "desktop");
  assert.equal(calls, 1);
  // Пачка проб: в эту секунду уже 1, ещё 3 — да, пятая — default без помощника.
  for (let i = 0; i < 3; i++) assert.equal(await ask({ drag }), "desktop");
  assert.equal(await ask({ drag }), "default", "пятая проба за секунду");
  assert.equal(calls, 4);
  now += 1500;
  // batch: проба этого drag была 1,5 с назад — можно; другого drag — нет; через 5 с — нет.
  assert.equal(await ask({ drag, batch: crypto.randomUUID() }), "desktop");
  assert.equal(await ask({ drag: crypto.randomUUID(), batch: crypto.randomUUID() }), "default", "чужое перетаскивание");
  now += 5000;
  assert.equal(await ask({ drag, batch: crypto.randomUUID() }), "default", "проба старше 5 с");
  assert.equal(calls, 5);
  // Нет стрима — default (помощник курсора не спрошен).
  now += 2000; stream = false;
  assert.equal(await ask({ drag }), "default");
  assert.equal(calls, 5);
  // Приём выключен — default.
  stream = true; on = false;
  assert.equal(await ask({ drag }), "default");
  assert.equal(calls, 5);
});

test("file-target: помощник упал или вернул чужое — default без folder; чужому Mac — not-paired", async (t) => {
  const dir = tmp(t);
  const { server } = makeServer({ filesFolder: () => path.join(dir, "С Mac"), streamActive: async () => true, dropTarget: async () => { throw new Error("нет помощника"); } });
  t.after(() => server.stop());
  const m = await mac(server, { code: server.openPairing() });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  m.send("file-target", { at: "cursor", drag: V.fileTarget.drag }, "p1");
  const r = await m.waitFor((f) => f.type === "file-target" && f.id === "p1");
  assert.equal(r.kind, "default"); assert.equal(r.folder, undefined);
  server.dropTarget = async () => ({ kind: "evil", dir: "C:\\Windows" });
  m.send("file-target", { at: "cursor", drag: V.fileTarget.drag }, "p2");
  assert.equal((await m.waitFor((f) => f.type === "file-target" && f.id === "p2")).kind, "default");
  const stranger = await mac(server, { raw: true, old: true });
  stranger.send("file-target", { at: "cursor" }, "p3");
  assert.equal((await stranger.waitFor((f) => f.type === "error")).code, "not-paired");
});

/** Двойник Mac-приёмника: отвечает на file-offer ПК по §7.3, собирает куски и подтверждает каждые 4 МиБ и в конце. */
function macReceiver(m, { reason = null, holdAcks = false } = {}) {
  const got = new Map(); // file → { offer, parts }
  const r = { got, acks: [], hold: holdAcks };
  m.conn.on("text", (t) => {
    const f = JSON.parse(t);
    if (f.type !== "file-offer") return;
    if (reason) return m.send("file-cancel", { file: f.file, reason });
    got.set(f.file, { offer: f, parts: [], have: 0, acked: 0 });
    m.send("file-accept", { file: f.file, offset: 0, name: f.name });
    if (f.size === 0) m.send("file-done", { file: f.file, name: f.name });
  });
  m.conn.on("binary", (b) => {
    const c = P.decodeChunk(b);
    const e = got.get(c.transfer);
    if (!e || c.offset !== e.have) return;
    e.parts.push(Buffer.from(c.data)); e.have += c.data.length;
    if (!r.hold && (e.have - e.acked >= 4 * 1024 * 1024 || e.have === e.offer.size)) { e.acked = e.have; r.acks.push(e.have); m.send("file-ack", { file: c.transfer, offset: e.have }); }
    if (e.have === e.offer.size) {
      const all = Buffer.concat(e.parts);
      if (sha(all) === e.offer.sha256) m.send("file-done", { file: c.transfer, name: e.offer.name });
      else m.send("file-cancel", { file: c.transfer, reason: "bad-hash" });
    }
  });
  return r;
}

test("§7.3 ПК → Mac через сервер: только Mac с files-in; offer как fileOfferToMac; куски вида 1; done; итог пакета", async (t) => {
  const dir = tmp(t);
  const a = Buffer.from("привет, Mac\n"), b = crypto.randomBytes(5 * 1024 * 1024 + 11);
  fs.mkdirSync(path.join(dir, "Смета"));
  fs.writeFileSync(path.join(dir, "Смета", "v3.pdf"), a);
  fs.writeFileSync(path.join(dir, "big.bin"), b);
  const { server } = makeServer({ filesFolder: () => path.join(dir, "С Mac") });
  t.after(() => server.stop());
  const events = [];
  server.sender.on("event", (e) => events.push(e));
  const m = await mac(server, { code: server.openPairing(), caps: ["files-in"] });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  const recv = macReceiver(m);
  assert.deepEqual(server.senderState(), { online: true, name: "Тестовый Mac", accepts: true, busy: false });
  const { collect } = require("../../link/files-out");
  const { items } = await collect([path.join(dir, "Смета"), path.join(dir, "big.bin")]);
  assert.equal(server.sendFiles(items), null);
  assert.equal(server.sendFiles(items), "busy");
  await until(() => events.some((e) => e.type === "done"), 8000, "пакет дошёл");
  const offers = m.frames.filter((f) => f.type === "file-offer");
  assert.deepEqual(offers.map((o) => o.name), ["Смета/v3.pdf", "big.bin"]);
  assert.deepEqual(keys(offers[0]), keys(V.fileOfferToMac));
  assert.equal(offers[0].batchSize, a.length + b.length);
  assert.ok(Buffer.concat(recv.got.get(offers[1].file).parts).equals(b));
  assert.ok(recv.acks.includes(4 * 1024 * 1024) && recv.acks.includes(b.length));
  assert.ok(m.chunks.every((c) => c.kind === P.CHUNK.kindFile));
  const done = events.find((e) => e.type === "done");
  assert.equal(done.count, 2);
});

test("§7.3: Mac без files-in — unsupported; Mac отказал disabled (fileCancelDisabled) — failed; Mac держит ack — ждём без ошибки", async (t) => {
  const dir = tmp(t);
  fs.writeFileSync(path.join(dir, "a.txt"), "a");
  const item = [{ path: path.join(dir, "a.txt"), name: "a.txt", size: 1 }];
  const { server } = makeServer({ filesFolder: () => path.join(dir, "С Mac") });
  t.after(() => server.stop());
  const events = [];
  server.sender.on("event", (e) => events.push(e));
  const key = fromSeed(crypto.randomBytes(32));
  const old = await mac(server, { key, code: server.openPairing() });
  await old.waitFor((f) => f.type === "ready", 3000, "ready");
  assert.equal(server.senderState().accepts, false);
  server.sendFiles(item);
  assert.deepEqual(events.at(-1), { type: "unsupported" });
  assert.equal(old.frames.filter((f) => f.type === "file-offer").length, 0, "старому Mac файлы не шлём");
  old.conn.close();
  await until(() => !server.senderState().online, 3000, "ушёл");

  const m = await mac(server, { key, caps: ["files-in"] });
  await m.waitFor((f) => f.type === "ready", 3000, "ready 2");
  macReceiver(m, { reason: V.fileCancelDisabled.reason });
  server.sendFiles(item);
  await until(() => events.at(-1)?.type === "failed", 3000, "отказ");
  assert.deepEqual(events.at(-1), { type: "failed", reason: "disabled" });
  m.conn.close();
  await until(() => !server.senderState().online, 3000, "ушёл 2");

  // Mac бережёт стрим (§7.4): подтверждений нет — ПК стоит на 16 МиБ и не считает это ошибкой.
  const big = crypto.randomBytes(18 * 1024 * 1024);
  fs.writeFileSync(path.join(dir, "big.bin"), big);
  const m3 = await mac(server, { key, caps: ["files-in"] });
  await m3.waitFor((f) => f.type === "ready", 3000, "ready 3");
  const r3 = macReceiver(m3, { holdAcks: true });
  server.sendFiles([{ path: path.join(dir, "big.bin"), name: "big.bin", size: big.length }]);
  await until(() => [...r3.got.values()][0]?.have === 16 * 1024 * 1024, 5000, "окно 16 МиБ");
  await sleep(400);
  assert.equal([...r3.got.values()][0].have, 16 * 1024 * 1024);
  assert.equal(server.sender.busy, true);
  assert.notEqual(events.at(-1)?.type, "failed");
  server.sender.cancel();
});

test("§7.3: обрыв посреди файла — тот же Mac снова: тот же file и sha256, докачка; отвязали на ПК — пакет закончен", async (t) => {
  const dir = tmp(t);
  const data = crypto.randomBytes(2 * 1024 * 1024);
  fs.writeFileSync(path.join(dir, "a.bin"), data);
  const { server } = makeServer({ filesFolder: () => path.join(dir, "С Mac") });
  t.after(() => server.stop());
  const events = [];
  server.sender.on("event", (e) => events.push(e));
  const key = fromSeed(crypto.randomBytes(32));
  const m = await mac(server, { key, code: server.openPairing(), caps: ["files-in"] });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  // Mac принимает, но не подтверждает — и связь рвётся.
  m.conn.on("text", (t) => { const f = JSON.parse(t); if (f.type === "file-offer") m.send("file-accept", { file: f.file, offset: 0 }); });
  server.sendFiles([{ path: path.join(dir, "a.bin"), name: "a.bin", size: data.length }]);
  await until(() => m.chunks.length >= 2, 3000, "куски пошли");
  const o1 = m.frames.find((f) => f.type === "file-offer");
  m.conn.destroy();
  await until(() => events.some((e) => e.type === "waiting"), 3000, "ждём Mac");
  const m2 = await mac(server, { key, caps: ["files-in"] });
  await m2.waitFor((f) => f.type === "ready", 3000, "ready 2");
  const o2 = await m2.waitFor((f) => f.type === "file-offer", 3000, "снова offer");
  assert.deepEqual([o2.file, o2.sha256, o2.size], [o1.file, o1.sha256, o1.size]);
  m2.send("file-accept", { file: o2.file, offset: 1024 * 1024 });
  await until(() => m2.chunks.reduce((n, c) => n + c.data.length, 0) === 1024 * 1024, 3000, "докачка");
  assert.equal(m2.chunks[0].offset, 1024 * 1024);
  server.unpair(key.publicKey);
  assert.deepEqual(events.at(-1), { type: "failed", reason: "not-paired" });
});

test("§7.3: Mac отменил приём посреди пакета (fileCancelOnMac, cancelled) — весь пакет закончен, следующие файлы не предлагаются; done — с именем Mac", async (t) => {
  const dir = tmp(t);
  const big = crypto.randomBytes(6 * 1024 * 1024);
  fs.writeFileSync(path.join(dir, "a.bin"), big);
  fs.writeFileSync(path.join(dir, "b.txt"), "b");
  const { server } = makeServer({ filesFolder: () => path.join(dir, "С Mac") });
  t.after(() => server.stop());
  const events = [];
  server.sender.on("event", (e) => events.push(e));
  const m = await mac(server, { code: server.openPairing(), caps: ["files-in"], name: "MacBook Тест" });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  let cancelled = false;
  const onText = (txt) => {
    const f = JSON.parse(txt);
    if (f.type === "file-offer") m.send("file-accept", { file: f.file, offset: 0, name: f.name });
  };
  const onBin = (b) => {
    const c = P.decodeChunk(b);
    if (!cancelled) { cancelled = true; m.send("file-cancel", { file: c.transfer, reason: V.fileCancelOnMac.reason }); }
  };
  m.conn.on("text", onText);
  m.conn.on("binary", onBin);
  const { collect } = require("../../link/files-out");
  const { items } = await collect([path.join(dir, "a.bin"), path.join(dir, "b.txt")]);
  server.sendFiles(items);
  await until(() => events.at(-1)?.type === "failed", 5000, "пакет закончен");
  assert.deepEqual(events.at(-1), { type: "failed", reason: "cancelled" });
  assert.equal(events[0].mac, "MacBook Тест", "старт — с именем Mac");
  await sleep(200);
  assert.deepEqual(m.frames.filter((f) => f.type === "file-offer").map((f) => f.name), ["a.bin"], "b.txt уже не предлагается");
  assert.equal(server.sender.busy, false);

  // Следующий пакет до конца — done с именем Mac (тост «Отправлено на «MacBook Тест»…»).
  m.conn.off("text", onText);
  m.conn.off("binary", onBin);
  macReceiver(m);
  server.sendFiles([items[1]]);
  await until(() => events.at(-1)?.type === "done", 5000, "done");
  assert.equal(events.at(-1).mac, "MacBook Тест");
});

test("ревью pc-files №2 (Р2-1, Р2-2): курсор — только при стриме с адреса этого Mac; папка пакета одного Mac не открыта другому", async (t) => {
  const dir = tmp(t);
  const target = path.join(dir, "Загрузки");
  fs.mkdirSync(target);
  const addrs = [];
  let streamFrom = "127.0.0.1";
  const { server } = makeServer({ filesFolder: () => path.join(dir, "С Mac"), filesIndex: path.join(dir, "index.json"),
    streamActive: async (addr) => { addrs.push(addr); return String(addr).replace(/^::ffff:/, "") === streamFrom; },
    dropTarget: async () => ({ kind: "folder", dir: target, folder: "Загрузки" }) });
  t.after(() => server.stop());
  const a = await mac(server, { code: server.openPairing(), caps: V.helloMacFiles.caps });
  await a.waitFor((f) => f.type === "ready", 3000, "ready A");
  const b = await mac(server, { code: server.openPairing(), caps: V.helloMacFiles.caps, name: "Другой Mac" });
  await b.waitFor((f) => f.type === "ready", 3000, "ready B");
  const drag = crypto.randomUUID(), batch = crypto.randomUUID();
  const ask = async (m, extra, id) => { m.send("file-target", { at: "cursor", drag, ...extra }, id); return (await m.waitFor((f) => f.type === "file-target" && f.id === id, 3000, id)).kind; };
  // Стрим идёт с другого адреса — default.
  streamFrom = "100.64.0.9";
  assert.equal(await ask(a, {}, "p0"), "default");
  assert.match(String(addrs.at(-1)), /127\.0\.0\.1$/, "сервер передаёт адрес сеанса MU Link");
  streamFrom = "127.0.0.1";
  assert.equal(await ask(a, {}, "p1"), "folder");
  assert.equal(await ask(a, { batch }, "p2"), "folder");
  // Mac B шлёт file-offer в чужой batch — «С Mac».
  const d = Buffer.from("dll");
  const shaD = crypto.createHash("sha256").update(d).digest("hex");
  b.send("file-offer", { file: "f-b", name: "version.dll", size: d.length, sha256: shaD, batch, batchSize: d.length });
  const accB = await b.waitFor((f) => f.type === "file-accept" && f.file === "f-b", 3000, "accept B");
  assert.equal(accB.kind, "default");
  a.send("file-offer", { file: "f-a", name: "a.txt", size: d.length, sha256: shaD, batch, batchSize: d.length });
  const accA = await a.waitFor((f) => f.type === "file-accept" && f.file === "f-a", 3000, "accept A");
  assert.equal(accA.kind, "folder");
});
