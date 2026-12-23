"use strict";
// MU Link v2 (выпуск Б): атаки из аудита, матрица старых и новых сторон, ошибки В2.7, смена ключа, файлы под DPAPI. Только петля.
const test = require("node:test");
const assert = require("node:assert/strict");
const crypto = require("crypto");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { S2, cpace, until, sleep, makeServer, portOf, mac, P, fromSeed } = require("./helpers.cjs");
const { LinkStore } = require("../../link/store");
const { LinkServer } = require("../../link/server");
const { Identity } = require("../../link/identity");
const { windowsSealer } = require("../../link/sealed-file");
const { acceptUpgrade, connect } = require("../../link/ws");
const http = require("http");
const index = require("../../link/index");

const newKey = () => fromSeed(crypto.randomBytes(32));
const wrongOf = (code) => (code === "000000" ? "111111" : "000000");

function setup(t, extra = {}) {
  const lines = [], urls = [];
  const s = makeServer({ addresses: () => ["127.0.0.1", "::1"], allowRemote: (a) => ["127.0.0.1", "::ffff:127.0.0.1", "::1"].includes(a),
    log: (m) => lines.push(m), openUrl: async (u) => { urls.push(u); return null; }, ...extra });
  t.after(() => s.server.stop());
  return { ...s, store: s.server.store, lines, urls };
}
async function pair(ctx, key = newKey(), o = {}) {
  const m = await mac(ctx.server, { key, code: ctx.server.openPairing(), ...o });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  return { m, key };
}
const errorOf = async (m) => { const f = await m.waitFor((x) => x.type === "error", 3000, "error"); await until(() => m.closed !== null, 3000, "закрыто"); return [f.code, m.closed]; };
const closed = async (m) => { await until(() => m.closed !== null, 3000, "закрыто"); return m.closed; };

/** Закрыть тестовый http-сервер вместе с сокетами после Upgrade (closeAllConnections их не видит). */
function tidy(t, srv) {
  const sockets = new Set();
  srv.on("connection", (x) => { sockets.add(x); x.on("close", () => sockets.delete(x)); });
  t.after(() => { srv.close(); for (const x of sockets) x.destroy(); });
}

/** Посредник: WebSocket с обеих сторон; onUp / onDown(kind, data, send) — что делать с кадром (по умолчанию — передать). */
async function proxy(t, port, { onUp, onDown } = {}) {
  const pass = (kind, data, send) => send(kind, data);
  const log = [];
  const srv = http.createServer();
  srv.on("upgrade", async (req, socket, head) => {
    const queue = [];
    const down = acceptUpgrade(req, socket, head, { path: P.PATH, maxMessage: 1 << 21 });
    const to = (c) => (kind, data) => (kind === "text" ? c.send(data) : c.sendBinary(data));
    let up = null;
    const handleUp = (kind, data) => { log.push({ dir: "m2p", kind, data }); (onUp || pass)(kind, data, to(up), to(down)); };
    for (const k of ["text", "binary"]) down.on(k, (d) => (up ? handleUp(k, d) : queue.push([k, d])));
    down.on("close", (c) => up?.close(c > 1006 ? c : 1000));
    up = await connect({ host: "127.0.0.1", port, path: P.PATH, maxMessage: 1 << 21 });
    for (const k of ["text", "binary"]) up.on(k, (d) => { log.push({ dir: "p2m", kind: k, data: d }); (onDown || pass)(k, d, to(down), to(up)); });
    up.on("close", (c) => down.close(c > 1006 ? c : 1000));
    for (const [k, d] of queue) handleUp(k, d);
  });
  tidy(t, srv);
  await new Promise((r) => srv.listen(0, "127.0.0.1", r));
  return { port: srv.address().port, log };
}

// MARK: F1

test("F1: в записанном сопряжении нет ничего, что проверяет догадку о коде; прежний перебор HMAC неприменим", async (t) => {
  const ctx = setup(t);
  const code = ctx.server.openPairing();
  const px = await proxy(t, await portOf(ctx.server));
  const m = await mac(ctx.server, { code, port: px.port });
  await m.waitFor((f) => f.type === "ready");
  // Открыто по проводу — только два hello, без proof, sig и имён; остальное — записи.
  const open = px.log.filter((x) => x.kind === "text").map((x) => JSON.parse(x.data));
  assert.deepEqual(open.map((f) => f.type), ["hello", "hello"]);
  for (const f of open) for (const k of ["proof", "sig", "name", "tag", "Y"]) assert.equal(f[k], undefined, k);
  assert.ok(px.log.length > 6 && px.log.every((x) => x.kind === "text" || x.data[2] === 2));
});

test("F1: подставной ПК, который сам провёл рукопожатие, по ответам Mac не отличает верный код от неверных", async (t) => {
  // Хуже записи: у подставного ПК есть все ключи канала и Ya. Проверяемое — tag_mac, но без кода Mac его не пришлёт.
  const seen = [];
  const key = newKey(), id = newKey(), code = "042917";
  const srv = http.createServer();
  srv.on("upgrade", (req, socket, head) => {
    const ws = acceptUpgrade(req, socket, head, { path: P.PATH, maxMessage: 1 << 20 });
    const hs = new S2.Handshake(), kx = S2.newKx();
    let ch, sid;
    const say = (type, f) => { const b = Buffer.from(P.encode(type, f, undefined, 2)); hs.add(b); ws.sendBinary(ch.seal(1, b)); };
    ws.on("text", (text, raw) => {
      const h = JSON.parse(text);
      const mine = P.encode("hello", { role: "pc", app: "x", version: "1", caps: [], pub: id.publicKey, nonce: P.newNonce(), kx: P.b64u(kx.publicKey) }, undefined, 2);
      hs.add(raw); hs.add(Buffer.from(mine)); hs.begin(S2.dh(kx.privateKey, P.bytes(h.kx, 32)));
      ws.send(mine);
      ch = hs.channel("hs", "pc");
      const sig = id.sign2(S2.LABEL.pc, hs.th);
      say("pc-auth", { sig: P.b64u(sig), fin: P.b64u(hs.finMac("pc", hs.th, sig)) });
      sid = hs.th;
    });
    ws.on("binary", (b) => {
      const rec = ch.open(b), f = JSON.parse(rec.data);
      seen.push(f);
      if (f.type !== "pake-a") return;
      const thA = hs.add(rec.data), y = cpace.sampleScalar(), Ya = P.bytes(f.Y, 32);
      const Yb = cpace.scalarMult(y, S2.pakeGenerator("000000", P.fromB64u(key.publicKey), P.fromB64u(id.publicKey), sid));
      say("pake-b", { Y: P.b64u(Yb), tag: P.b64u(S2.tagPc(S2.pakeKeys(sid, cpace.scalarMultVfy(y, Ya), Ya, Yb, thA), thA, Yb)), attemptsLeft: 4 });
    });
  });
  tidy(t, srv);
  await new Promise((r) => srv.listen(0, "127.0.0.1", r));
  const m = await mac(null, { key, code, port: srv.address().port });
  assert.ok(m.wrongCode, "одна догадка на подключение — и она не подошла");
  await until(() => seen.length === 2);
  assert.deepEqual(seen.map((f) => f.type), ["pake-a", "error"]);
  assert.ok(!JSON.stringify(seen).includes("Тестовый Mac") && seen.every((f) => !f.tag && !f.sig), "ни имени, ни подписи, ни tag");
});

// MARK: F2, записи

test("F2: посредник вставляет open-url после ready — bad-record, команда не выполнена", async (t) => {
  const ctx = setup(t);
  const { key } = await pair(ctx);
  let toPc = null;
  const px = await proxy(t, await portOf(ctx.server), { onUp: (k, d, up) => { toPc = up; up(k, d); } });
  const m = await mac(ctx.server, { key, port: px.port });
  await m.waitFor((f) => f.type === "status");
  toPc("text", P.encode("open-url", { url: "https://evil.example/" }));
  assert.deepEqual(await errorOf(m), ["bad-record", 4400]);
  assert.deepEqual(ctx.urls, []);

  // Контроль: та же вставка в сеанс старого Mac (v1) проходит — это и есть F2, и тест её видит.
  const oldKey = newKey();
  ctx.store.add(oldKey.publicKey, "Старый Mac", { proto: 1 });
  const old = await mac(ctx.server, { key: oldKey, port: px.port, old: true });
  await old.waitFor((f) => f.type === "status");
  toPc("text", P.encode("open-url", { url: "https://evil.example/" }));
  await until(() => ctx.urls.length === 1);
});

for (const [name, attack] of Object.entries({
  "повтор записи": (rec, up) => { up("binary", rec); up("binary", rec); },
  "подмена бита": (rec, up) => { const c = Buffer.from(rec); c[c.length - 20] ^= 1; up("binary", c); },
  "пропуск записи": () => {},
  "чужой seq": (rec, up) => { const c = Buffer.from(rec); c[11] += 1; up("binary", c); },
  "обрезана": (rec, up) => up("binary", rec.subarray(0, 20)),
  "отражение записи ПК": (rec, up, log) => up("binary", log.filter((x) => x.dir === "p2m" && x.kind === "binary").at(-1).data),
})) {
  test(`запись на пути: ${name} — bad-record, ничего лишнего не выполнено`, async (t) => {
    const ctx = setup(t);
    const { key } = await pair(ctx);
    let armed = false, px;
    px = await proxy(t, await portOf(ctx.server), { onUp: (k, d, up) => { if (!armed) return up(k, d); armed = false; attack(d, up, px.log); } });
    const m = await mac(ctx.server, { key, port: px.port });
    await m.waitFor((f) => f.type === "status");
    armed = true;
    m.send("open-url", { url: "https://a.example/" }, "u1");
    if (name === "пропуск записи") await sleep(50);
    m.send("open-url", { url: "https://b.example/" }, "u2");
    assert.equal(await closed(m), 4400);
    assert.deepEqual(ctx.urls, name === "повтор записи" ? ["https://a.example/"] : []);
  });
}

test("перестановка двух записей — bad-record, ни одна не выполнена", async (t) => {
  const ctx = setup(t);
  const { m } = await pair(ctx);
  const [a, b] = ["https://a.example/", "https://b.example/"].map((url) => m.v2.send.seal(1, Buffer.from(P.encode("open-url", { url }, undefined, 2))));
  m.rawBinary(b); m.rawBinary(a);
  assert.deepEqual(await errorOf(m), ["bad-record", 4400]);
  assert.deepEqual(ctx.urls, []);
});

test("запись прошлого подключения в новом не принимается", async (t) => {
  const ctx = setup(t);
  const { m, key } = await pair(ctx);
  const old = m.v2.send.seal(1, Buffer.from(P.encode("open-url", { url: "https://a.example/" }, undefined, 2)));
  const m2 = await mac(ctx.server, { key });
  await m2.waitFor((f) => f.type === "ready");
  m2.rawBinary(old);
  assert.deepEqual(await errorOf(m2), ["bad-record", 4400]);
  assert.deepEqual(ctx.urls, []);
});

test("большие данные в v2: текст почти 1 МиБ и куски идут записями", async (t) => {
  const ctx = setup(t);
  const { m } = await pair(ctx);
  m.send("ping", { t: 1, pad: "x".repeat((1 << 20) - 200) }, "big");
  await m.waitFor((f) => f.type === "pong" && f.id === "big");
  assert.equal(m.closed, null);
});

// MARK: рукопожатие

/** Сырой hello v2 с правкой полей; ответ ПК — первый кадр. */
async function rawHello(ctx, patch) {
  const m = await mac(ctx.server, { raw: true, old: true });
  m.rawSend(P.encode("hello", { role: "mac", app: "x", version: "1", caps: [], pub: newKey().publicKey, nonce: P.newNonce(), kx: P.b64u(S2.newKx().publicKey), ...patch }, undefined, 2));
  return m;
}

test("hello v2: нет kx, kx малого порядка, ключ самого ПК, не та роль — bad-handshake 4401 до подписи", async (t) => {
  const ctx = setup(t);
  ctx.server.openPairing();
  for (const patch of [{ kx: undefined }, { kx: P.b64u(Buffer.alloc(32)) }, { pub: ctx.identity.publicKey }, { role: "pc" }, { nonce: P.b64u(Buffer.alloc(16)) }]) {
    const m = await rawHello(ctx, patch);
    assert.deepEqual(await errorOf(m), ["bad-handshake", 4401], JSON.stringify(patch));
    assert.equal(m.frames.length, 1);
  }
});

test("открытый кадр после hello v2 и команда вместо mac-auth не проходят", async (t) => {
  const ctx = setup(t);
  const { key } = await pair(ctx);
  const a = await mac(ctx.server, { key, stopAt: "pc-auth" });
  a.rawSend(P.encode("lock", {}));
  assert.deepEqual(await errorOf(a), ["bad-record", 4400]);
  const b = await mac(ctx.server, { key, stopAt: "pc-auth" });
  b.send("lock", {});
  assert.deepEqual(await errorOf(b), ["bad-handshake", 4401]);
  assert.equal(ctx.server.locks.length, 0);
});

test("посредник меняет caps в hello — подпись ПК у Mac не сходится", async (t) => {
  const ctx = setup(t);
  const { key } = await pair(ctx);
  const px = await proxy(t, await portOf(ctx.server), { onUp: (k, d, up) => up(k, k === "text" ? d.replace('"caps":[]', '"caps":["x"]') : d) });
  await assert.rejects(mac(ctx.server, { key, port: px.port }), /pc-auth|подпись|запис/i);
  assert.equal(ctx.server.state.macs[0].online && ctx.server.sessions.size > 1, false);
});

test("F8 в v2: неверный mac-auth — bad-signature, связан ключ или нет; верный незнакомый — unknown-key", async (t) => {
  const ctx = setup(t);
  const { key } = await pair(ctx);
  for (const pub of [key.publicKey, newKey().publicKey]) {
    const m = await mac(ctx.server, { key: { ...newKey(), publicKey: pub } });
    assert.deepEqual(await errorOf(m), ["bad-signature", 4401]);
  }
  assert.deepEqual(await errorOf(await mac(ctx.server)), ["unknown-key", 4401]);
});

test("окно закрыто — pairing-closed; негодная Y — bad-handshake, попытка не тратится; тишина после pake-b — тратится", async (t) => {
  const ctx = setup(t, { timing: { handshake: 400, pairing: 500 } });
  await pair(ctx);
  assert.deepEqual(await errorOf(await mac(ctx.server, { code: "123456" })), ["pairing-closed", 4403]);
  const code = ctx.server.openPairing();
  const m = await mac(ctx.server, { stopAt: "pc-auth" });
  m.send("pake-a", { Y: P.b64u(Buffer.alloc(32)) });
  assert.deepEqual(await errorOf(m), ["bad-handshake", 4401]);
  assert.equal(ctx.server.pairing.attempts, 0);
  const silent = await mac(ctx.server, { code, stopAt: "pake-b" });
  assert.equal(silent.attemptsLeft, 4);
  assert.equal(await closed(silent), 4408);
  assert.deepEqual(ctx.server.state.pairing.failed, { address: "127.0.0.1", left: 4 });
  const ok = await mac(ctx.server, { code });
  await ok.waitFor((f) => f.type === "ready");
});

test("ПК не верит Mac с неверным tag: bad-code, пара не создана", async (t) => {
  const ctx = setup(t);
  const code = ctx.server.openPairing();
  const m = await mac(ctx.server, { code: wrongOf(code), stopAt: "pake-b" });
  const { hs } = m.v2, th = hs.th, sig = m.key.sign2(S2.LABEL.mac, th);
  const text = P.encode("mac-auth", { sig: P.b64u(sig), fin: P.b64u(hs.finMac("mac", th, sig)), name: "x", tag: P.b64u(crypto.randomBytes(32)) }, undefined, 2);
  hs.add(Buffer.from(text));
  m.conn.send(text);
  m.v2.recv = hs.channel("ap", "mac");
  assert.deepEqual(await errorOf(m), ["bad-code", 4403]);
  assert.equal(ctx.store.hasPairs, false);
});

test("F10: третья попытка с адреса — rate-limited, другой адрес связывается; одновременно второе сопряжение — busy", async (t) => {
  const ctx = setup(t);
  const code = ctx.server.openPairing();
  const holder = await mac(ctx.server, { code: wrongOf(code), host: "::1", stopAt: "pake-b" });
  assert.deepEqual(await errorOf(await mac(ctx.server, { code })), ["busy", 4403]);
  holder.conn.destroy();
  await until(() => !ctx.server.pairing.active);
  const second = await mac(ctx.server, { code: wrongOf(code), host: "::1" });
  await closed(second);
  assert.deepEqual(await errorOf(await mac(ctx.server, { code, host: "::1" })), ["rate-limited", 4403]);
  assert.deepEqual(ctx.server.state.pairing.failed, { address: "::1", left: 3 });
  const ok = await mac(ctx.server, { code });
  await ok.waitFor((f) => f.type === "ready");
});

// MARK: откат и старые стороны

test("посредник переписывает v: 2 → 1 — ПК отвечает v1 с меткой MUL2DNGR под подписью", async (t) => {
  const ctx = setup(t);
  const { key } = await pair(ctx);
  const px = await proxy(t, await portOf(ctx.server), { onUp: (k, d, up) => up(k, k === "text" ? d.replace('"v":2', '"v":1') : d) });
  const m = await mac(ctx.server, { key, port: px.port });
  const h = m.answeredV1;
  assert.ok(P.verify(h.pub, h.sig, P.message("server", key.publicKey, h.pub, m.nonce, h.nonce)));
  assert.ok(P.fromB64u(h.nonce).subarray(24).equals(P.DOWNGRADE_MARK));
  assert.ok(!h.caps.includes("key-update"));
});

test("старый Mac, пара до v2: работает с предупреждением; после первого сеанса v2 — «только v2», 4426", async (t) => {
  const ctx = setup(t);
  const key = newKey();
  ctx.store.add(key.publicKey, "Мой Mac", { proto: 1 });
  ctx.server.reconcile();
  const old = await mac(ctx.server, { key, old: true });
  await old.waitFor((f) => f.type === "ready");
  old.send("lock", {}, "l1");
  assert.equal((await old.waitFor((f) => f.type === "ack")).ok, true);
  assert.equal(ctx.server.state.macs[0].old, "legacy");
  assert.match(index.describe(ctx.server.state).problem, /старой Mac Utils — связь без защиты сеанса/);
  // Mac обновился: та же пара, без пересвязывания.
  const neu = await mac(ctx.server, { key });
  await neu.waitFor((f) => f.type === "ready");
  assert.equal(ctx.store.protoOf(key.publicKey), 2);
  assert.deepEqual([ctx.server.state.macs[0].secure, ctx.server.state.macs[0].old], [true, null]);
  assert.equal(index.describe(ctx.server.state).problem, null);
  neu.conn.destroy();
  await until(() => !ctx.server.state.macs[0].online);
  assert.deepEqual(await errorOf(await mac(ctx.server, { key, old: true })), ["downgrade", 4426]);
  assert.match(index.describe(ctx.server.state).problem, /перешёл на старую Mac Utils/);
});

test("чужой без ключа Mac не вызовет «перешёл на старую»: отметка — только после верной подписи", async (t) => {
  const ctx = setup(t);
  const { key } = await pair(ctx);
  const fake = { ...newKey(), publicKey: key.publicKey };
  assert.deepEqual(await errorOf(await mac(ctx.server, { key: fake, old: true })), ["bad-signature", 4401]);
  assert.equal(ctx.server.state.macs[0].old, null);
});

test("старый Mac связывается заново — update-required 4426, код не проверяется и не тратится", async (t) => {
  const ctx = setup(t);
  const code = ctx.server.openPairing();
  const m = await mac(ctx.server, { code, old: true });
  assert.deepEqual(await errorOf(m), ["update-required", 4426]);
  assert.equal(m.frames.find((f) => f.type === "error").message, "Обновите Mac Utils, чтобы связать");
  assert.deepEqual([ctx.server.pairing.attempts, ctx.store.hasPairs], [0, false]);
});

test("«Пускать старые Mac» выключено: открытый сеанс v1 закрывается, новый — update-required; v2 работает", async (t) => {
  const ctx = setup(t);
  const key = newKey();
  ctx.store.add(key.publicKey, "Мой Mac", { proto: 1 });
  const { m: fresh } = await pair(ctx);
  const old = await mac(ctx.server, { key, old: true });
  await old.waitFor((f) => f.type === "ready");
  ctx.server.setAllowOld(false);
  assert.deepEqual(await errorOf(old), ["update-required", 4426]);
  assert.deepEqual(await errorOf(await mac(ctx.server, { key, old: true })), ["update-required", 4426]);
  assert.equal(fresh.closed, null);
  assert.equal(ctx.server.state.allowOld, false);
});

// MARK: смена ключа

function keyUpdate(m, neu, { th = m.v2.thM, signer = neu } = {}, id = "k1") {
  // Подпись нового ключа — чистый Ed25519; в двойнике ключ — seed.
  const msg = S2.keyUpdateMessage(th, P.fromB64u(m.key.publicKey), P.fromB64u(neu.pub));
  m.send("key-update", { pub: neu.pub, sig: P.b64u(crypto.sign(null, msg, signer.key)) }, id);
  return m.waitFor((f) => f.type === "ack" && f.id === id);
}
function rawKey() { const seed = crypto.randomBytes(32), key = P.privateKeyFromSeed(seed); return { key, pub: P.publicKeyOf(key), id: fromSeed(seed) }; }

test("key-update: файл — до ack; команды в этом сеансе идут дальше; новый ключ входит, старый — нет", async (t) => {
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "mu-key-")), "mu-link.json");
  t.after(() => fs.rmSync(path.dirname(file), { recursive: true, force: true }));
  const ctx = setup(t, { store: new LinkStore(file) });
  const { m, key } = await pair(ctx);
  const neu = rawKey();
  assert.equal((await keyUpdate(m, neu)).ok, true);
  assert.ok(new LinkStore(file).isKnown(neu.pub) && !new LinkStore(file).isKnown(key.publicKey));
  m.send("lock", {}, "l1");
  assert.equal((await m.waitFor((f) => f.id === "l1" && f.type === "ack")).ok, true);
  const again = await mac(ctx.server, { key: neu.id });
  await again.waitFor((f) => f.type === "ready");
  // Повтор с тем же ключом (Mac не дождался ack) — ok.
  assert.equal((await keyUpdate(again, neu)).ok, true);
  assert.deepEqual(await errorOf(await mac(ctx.server, { key })), ["unknown-key", 4401]);
});

test("key-update: чужая подпись, подпись другого сеанса, занятый ключ, ошибка диска — отказ, старый ключ остаётся", async (t) => {
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "mu-key-")), "mu-link.json");
  t.after(() => fs.rmSync(path.dirname(file), { recursive: true, force: true }));
  const ctx = setup(t, { store: new LinkStore(file) });
  const { m, key } = await pair(ctx);
  const neu = rawKey(), other = rawKey();
  ctx.store.add(other.pub, "Другой Mac");
  assert.equal((await keyUpdate(m, neu, { signer: other }, "a")).error, "bad-signature");
  assert.equal((await keyUpdate(m, neu, { th: crypto.randomBytes(32) }, "b")).error, "bad-signature");
  assert.equal((await keyUpdate(m, other, {}, "c")).error, "key-in-use");
  const rename = t.mock.method(fs, "renameSync", () => { throw Object.assign(new Error("занят"), { code: "EPERM" }); });
  assert.equal((await keyUpdate(m, neu, {}, "d")).error, "save-failed");
  rename.mock.restore();
  assert.ok(ctx.store.isKnown(key.publicKey) && !ctx.store.isKnown(neu.pub));
  assert.equal((await keyUpdate(m, neu, {}, "e")).ok, true);
});

// MARK: F12

/** Подставная печать: обратимая, но без открытого текста в файле. */
const fakeSealer = { seal: (s) => Buffer.from(Buffer.from(s).map((b) => b ^ 0x5a)).toString("base64"), open: (b) => { const s = Buffer.from(Buffer.from(b, "base64").map((x) => x ^ 0x5a)).toString(); JSON.parse(s); return s; } };

test("F12: открытые файлы прежней версии запечатываются при запуске, ключ и пары те же; открытых копий не остаётся", (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mu-seal-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const idFile = path.join(dir, "mu-link-identity.json"), storeFile = path.join(dir, "mu-link.json");
  const seed = P.b64u(crypto.randomBytes(32)), pub = newKey().publicKey;
  fs.writeFileSync(idFile, JSON.stringify({ v: 1, seed }));
  fs.writeFileSync(storeFile, JSON.stringify({ v: 1, name: "ПК", macs: [{ pub, name: "Мой Mac", pairedAt: "x" }] }));
  const id = new Identity(idFile, { sealer: fakeSealer }), store = new LinkStore(storeFile, { sealer: fakeSealer });
  assert.equal(id.publicKey, fromSeed(P.fromB64u(seed)).publicKey);
  assert.equal(store.protoOf(pub), 1);
  for (const f of [idFile, storeFile]) assert.deepEqual(Object.keys(JSON.parse(fs.readFileSync(f, "utf8"))), ["v", "sealed"]);
  assert.ok(fs.readdirSync(dir).every((f) => ![seed, pub].some((x) => fs.readFileSync(path.join(dir, f), "utf8").includes(x))));
  store.markV2(pub); store.setAllowOld(false);
  const again = new LinkStore(storeFile, { sealer: fakeSealer });
  assert.deepEqual([again.nameOf(pub), again.protoOf(pub), again.allowOld], ["Мой Mac", 2, false]);
  assert.equal(new Identity(idFile, { sealer: fakeSealer }).publicKey, id.publicKey);
});

test("F12: запечатано, а DPAPI недоступна — файлы не затираются; не расшифровать — копия рядом", (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mu-seal-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const idFile = path.join(dir, "id.json"), storeFile = path.join(dir, "store.json");
  const id = new Identity(idFile, { sealer: fakeSealer });
  new LinkStore(storeFile, { sealer: fakeSealer }).add(newKey().publicKey, "Mac");
  const before = [idFile, storeFile].map((f) => fs.readFileSync(f, "utf8"));
  const locked = new LinkStore(storeFile), temp = new Identity(idFile);
  assert.equal(locked.fileState, "locked");
  locked.setName("Другое");
  assert.equal(locked.error, "DPAPI");
  assert.ok(temp.temporary && temp.publicKey !== id.publicKey);
  assert.deepEqual([idFile, storeFile].map((f) => fs.readFileSync(f, "utf8")), before);
  assert.equal(new Identity(idFile, { sealer: fakeSealer }).publicKey, id.publicKey);
  const other = { seal: fakeSealer.seal, open: () => { throw new Error("DPAPI: другой пользователь"); } };
  assert.equal(new LinkStore(storeFile, { sealer: other }).fileState, "broken");
  const copies = () => fs.readdirSync(dir).filter((f) => f.startsWith("store.json.unreadable-"));
  assert.deepEqual(copies().map((f) => fs.readFileSync(path.join(dir, f), "utf8")), [before[1]]);
  new LinkStore(storeFile, { sealer: other });
  assert.equal(copies().length, 1, "тот же файл второй раз не копируется");
});

test("F12: запечатанный ключ не расшифрован — файл цел, сбой прошёл — ключ прежний; новый — только при «Связать с Mac»", (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mu-seal-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const file = path.join(dir, "id.json"), id = new Identity(file, { sealer: fakeSealer }), before = fs.readFileSync(file, "utf8");
  let fails = true;
  const flaky = { seal: fakeSealer.seal, open: (b) => { if (fails) throw new Error("DPAPI"); return fakeSealer.open(b); } };
  const copies = () => fs.readdirSync(dir).filter((f) => f.startsWith("id.json.unreadable-")).map((f) => fs.readFileSync(path.join(dir, f), "utf8"));

  const temp = new Identity(file, { sealer: flaky });
  assert.ok(temp.temporary && temp.publicKey !== id.publicKey);
  assert.equal(temp.problem, "broken");
  assert.equal(fs.readFileSync(file, "utf8"), before, "файл ключа не тронут");

  // Сбой прошёл: и после перезапуска, и при «Связать с Mac» ключ прежний.
  fails = false;
  assert.equal(new Identity(file, { sealer: flaky }).publicKey, id.publicKey);
  temp.prepareForPairing();
  assert.deepEqual([temp.publicKey, temp.temporary, temp.problem], [id.publicKey, false, null]);

  // Не прошёл: человек открыл «Связать с Mac» — новый постоянный ключ, прежний файл в копии.
  fails = true;
  const full = new Identity(file, { sealer: { open: flaky.open, seal: () => { throw new Error("ENOSPC"); } } });
  assert.throws(() => full.prepareForPairing(), /ENOSPC/);
  assert.ok(full.temporary, "не записался — попробует снова");
  assert.equal(fs.readFileSync(file, "utf8"), before);
  const lost = new Identity(file, { sealer: flaky });
  const server = new LinkServer({ identity: lost, store: new LinkStore(null), addresses: () => [], storage: () => lost.problem });
  server.openPairing();
  t.after(() => { server.closePairing(); server.stop(); });
  assert.equal(lost.temporary, false);
  assert.equal(server.state.storage, "broken", "предупреждение остаётся: Mac нужно связать заново");
  assert.deepEqual(copies(), [before]);
  fails = false;
  assert.equal(new Identity(file, { sealer: flaky }).publicKey, lost.publicKey);
  const key = lost.publicKey;
  server.openPairing();
  assert.equal(lost.publicKey, key, "повторно ключ не меняется");
});

test("F12: ключ не расшифрован — при запуске файл цел, окно и трей предупреждают", (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mu-seal-")), file = path.join(dir, "mu-link-identity.json");
  new Identity(file, { sealer: fakeSealer });
  const before = fs.readFileSync(file, "utf8");
  const electron = { app: { getPath: () => dir, getVersion: () => "1.0.0" }, BrowserWindow: class {}, ipcMain: { handle() {} },
    powerMonitor: { on() {} }, nativeImage: {}, shell: {} };
  const mod = index.init(electron, { userData: dir, sealer: { seal: fakeSealer.seal, open: () => { throw new Error("DPAPI"); } } });
  t.after(() => { mod.dispose("тест"); fs.rmSync(dir, { recursive: true, force: true }); });
  assert.equal(fs.readFileSync(file, "utf8"), before);
  assert.equal(mod.server.state.storage, "broken");
  assert.match(index.describe(mod.server.state).problem, /расшифровать/);
});

test("«Пускать старые Mac»: в файл попадает только явный выбор — умолчание следующего выпуска дойдёт до всех", (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mu-old-")), file = path.join(dir, "store.json");
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const saved = () => JSON.parse(fs.readFileSync(file, "utf8"));
  const store = new LinkStore(file);
  assert.equal(store.allowOld, true);
  store.add(newKey().publicKey, "Mac"); store.setName("ПК");
  assert.ok(!("allowOld" in saved()));
  const again = new LinkStore(file); again.setName("Другое");
  assert.ok(!("allowOld" in saved()), "и после перезапуска");
  for (const on of [false, true]) {
    again.setAllowOld(on);
    assert.equal(saved().allowOld, on);
    assert.equal(new LinkStore(file).allowOld, on);
  }
});

test("F12: печать — только Windows и только когда DPAPI доступна (на Mac safeStorage открыл бы «Связку ключей»)", () => {
  const ss = (ok) => ({ safeStorage: { isEncryptionAvailable: () => ok, encryptString: (s) => Buffer.from(`!${s}`), decryptString: (b) => b.toString().slice(1) } });
  assert.equal(windowsSealer(ss(true), { platform: "darwin" }), null);
  assert.equal(windowsSealer(ss(false), { platform: "win32" }), null);
  const s = windowsSealer(ss(true), { platform: "win32" });
  assert.equal(s.open(s.seal("ключ")), "ключ");
  const st = (storage) => ({ macs: [], problem: null, storage });
  assert.match(index.describe(st("plain")).problem, /без шифрования/);
  assert.match(index.describe(st("locked")).problem, /Перезапустите/);
  assert.equal(index.describe(st(null)).problem, null);
});
