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
  for (const name of ["helloPcFiles2", "helloMacFiles", "fileTarget", "fileTargetBatch", "fileTargetReply", "fileAcceptFolder", "fileOfferToMac", "fileAcceptOnMac", "fileCancelDisabled"]) {
    const f = P.decode(JSON.stringify(V[name]));
    assert.equal(f.type, V[name].type, name);
  }
  assert.deepEqual(keys(V.fileTargetReply), ["folder", "kind"]);
  assert.deepEqual(keys(V.fileTarget), ["at"]);
  assert.deepEqual(keys(V.fileTargetBatch), ["at", "batch"]);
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
  const { server } = makeServer({ filesFolder: () => path.join(dir, "С Mac"), filesIndex: path.join(dir, "index.json"),
    dropTarget: async () => { calls++; if (slow) await sleep(slow); return { kind: "folder", dir: target, folder: "Звіти" }; } });
  t.after(() => server.stop());
  const m = await mac(server, { code: server.openPairing(), caps: V.helloMacFiles.caps });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  assert.deepEqual(m.pc.caps, V.helloPcFiles2.caps.filter((c) => P.CAPS.includes(c)));
  assert.ok(m.pc.caps.includes("files-drop") && m.pc.caps.includes("files-out"));

  m.send("file-target", { at: V.fileTarget.at }, "t1");
  const probe = await m.waitFor((f) => f.type === "file-target" && f.id === "t1", 3000, "ответ пробы");
  assert.deepEqual({ kind: probe.kind, folder: probe.folder }, { kind: V.fileTargetReply.kind, folder: "Звіти" });
  assert.deepEqual(server.files.batches, {}, "проба ничего не запоминает");

  // Бросили: file-target с batch и сразу file-offer — offer ждёт ответа на target (помощник думает 150 мс).
  slow = 150;
  const data = Buffer.from("привет, ПК\n");
  const batch = crypto.randomUUID(), file = crypto.randomUUID();
  m.send("file-target", { at: "cursor", batch }, "t2");
  m.send("file-offer", { file, name: "Квартал/март.xlsx", size: data.length, sha256: sha(data), batch, batchSize: data.length }, "o1");
  const acc = await m.waitFor((f) => f.type === "file-accept" && f.file === file, 3000, "accept");
  const tIdx = m.frames.findIndex((f) => f.type === "file-target" && f.id === "t2"), aIdx = m.frames.indexOf(acc);
  assert.ok(tIdx >= 0 && tIdx < aIdx, "сначала ответ на file-target, потом file-accept");
  assert.deepEqual({ kind: acc.kind, folder: acc.folder, name: acc.name }, { kind: "folder", folder: "Звіти", name: "Квартал/март.xlsx" });
  m.conn.sendBinary(P.encodeChunk(P.CHUNK.kindFile, file, 0, data));
  await m.waitFor((f) => f.type === "file-done" && f.file === file, 3000, "done");
  assert.ok(fs.readFileSync(path.join(target, "Квартал", "март.xlsx")).equals(data));
  assert.equal(calls, 2);
});

test("file-target: помощник упал или вернул чужое — default без folder; чужому Mac — not-paired", async (t) => {
  const dir = tmp(t);
  const { server } = makeServer({ filesFolder: () => path.join(dir, "С Mac"), dropTarget: async () => { throw new Error("нет PowerShell"); } });
  t.after(() => server.stop());
  const m = await mac(server, { code: server.openPairing() });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  m.send("file-target", { at: "cursor" }, "p1");
  const r = await m.waitFor((f) => f.type === "file-target" && f.id === "p1");
  assert.equal(r.kind, "default"); assert.equal(r.folder, undefined);
  server.dropTarget = async () => ({ kind: "evil", dir: "C:\\Windows" });
  m.send("file-target", { at: "cursor" }, "p2");
  assert.equal((await m.waitFor((f) => f.type === "file-target" && f.id === "p2")).kind, "default");
  const stranger = await mac(server, { raw: true });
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
