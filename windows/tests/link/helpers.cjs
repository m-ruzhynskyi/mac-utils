"use strict";
// Двойник Mac для тестов MU Link: подключается к серверу ПК на 127.0.0.1 и проходит рукопожатие по docs/mu-link-protocol.md.
const crypto = require("crypto");
const P = require("../../link/protocol");
const ws = require("../../link/ws");
const S2 = require("../../link/session2");
const cpace = require("../../link/cpace");
const { fromSeed } = require("../../link/identity");
const { LinkStore } = require("../../link/store");
const { LinkServer } = require("../../link/server");

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function until(cond, ms = 3000, what = "условие") {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await cond()) return; await sleep(10); }
  throw new Error(`не дождались: ${what}`);
}

/** Сервер ПК на петле, порт — свободный. */
function makeServer(extra = {}) {
  const store = new LinkStore(null, { hostname: "TEST-PC" });
  const identity = fromSeed(crypto.randomBytes(32));
  const locks = [];
  const server = new LinkServer({ identity, store, version: "1.3.0", osName: "Windows 10.0.26100", uptime: () => 42,
    addresses: () => ["127.0.0.1"], allowRemote: (a) => a === "127.0.0.1" || a === "::ffff:127.0.0.1", port: 0,
    lock: async () => { locks.push(Date.now()); return extra.lockError ?? null; }, ...extra });
  server.locks = locks;
  server.start();
  return { server, store, identity };
}

/** Фактический порт (сервер слушает на порту 0 в тестах). */
async function portOf(server) {
  await until(() => server.servers.get("127.0.0.1")?.address(), 2000, "сервер слушает");
  return server.servers.get("127.0.0.1").address().port;
}

/**
 * Двойник нового Mac (v2): hello → [pake] → mac-auth. Проверяет ПК так, как должен Mac. Возвращает { conn, frames, pc, closed,
 * send, waitFor, v2 }. После ключей `conn.send` / `conn.sendBinary` идут записями; мимо записей — `rawSend` / `rawBinary`.
 * old: true — двойник старой Mac Utils (v1); raw: true — только подключиться; stopAt: "pc-auth" | "pake-b" — дальше не идти.
 */
async function mac(server, { key = fromSeed(crypto.randomBytes(32)), code = null, name = "Тестовый Mac", raw = false, caps = [], old = false,
  host = "127.0.0.1", port = null, stopAt = null, expectPc = null } = {}) {
  if (!port) { await until(() => server.servers.get(host)?.address(), 2000, "сервер слушает"); port = server.servers.get(host).address().port; }
  const conn = await ws.connect({ host, port, path: P.PATH, maxMessage: P.MAX_FRAME + S2.RECORD.overhead });
  const frames = [];
  const state = { conn, frames, key, closed: null, pc: null };
  let v2 = null;
  state.wire = [];
  const got = [];
  conn.on("text", (t, bytes) => { state.wire.push({ text: t }); got.push(bytes); frames.push(JSON.parse(t)); });
  // Двоичные кадры от ПК (§7.3: куски файлов ПК → Mac).
  state.chunks = [];
  conn.on("binary", (b) => {
    state.wire.push({ record: b });
    if (old || raw) return state.chunks.push(P.decodeChunk(b));
    // pc-auth приходит тем же пакетом TCP, что и hello, — до того, как двойник вывел ключи.
    if (!v2) return early.push(b);
    onRecord(b);
  });
  const early = [];
  function onRecord(b) {
    const rec = v2.recv.open(b);
    if (!rec) { state.badRecord = true; return conn.close(P.CLOSE.protocol); }
    if (rec.kind === S2.RECORD.chunk) { state.chunks.push(P.decodeChunk(rec.data)); conn.emit("open-chunk", rec.data); return; }
    got.push(rec.data);
    frames.push(JSON.parse(rec.data.toString("utf8")));
    conn.emit("open-text", rec.data.toString("utf8"));
  }
  conn.on("close", (code) => { state.closed = code; });
  state.rawSend = conn.send.bind(conn);
  state.rawBinary = conn.sendBinary.bind(conn);
  state.send = (type, fields = {}, id) => conn.send(P.encode(type, fields, id, old ? 1 : 2));
  state.waitFor = async (pred, ms = 3000, what) => {
    await until(() => frames.find(pred), ms, what).catch(() => {});
    const f = frames.find(pred);
    if (!f) throw new Error(`нет кадра: ${what || pred}; пришло: ${frames.map((x) => x.type).join(",")}; закрыто ${state.closed}`);
    return f;
  };
  if (raw) return state;
  const nonce = P.newNonce();
  state.nonce = nonce;
  if (!old) return macV2();
  state.send("hello", { role: "mac", app: "Mac Utils", version: "1.0.0", caps, pub: key.publicKey, nonce });
  const pc = await state.waitFor((f) => f.type === "hello", 3000, "hello ПК");
  state.pc = pc;
  if (!P.verify(pc.pub, pc.sig, P.message("server", key.publicKey, pc.pub, nonce, pc.nonce))) throw new Error("подпись ПК");
  const clientSig = key.sign(P.message("client", key.publicKey, pc.pub, nonce, pc.nonce));
  if (code !== null) {
    state.send("pair", { proof: P.proof(code, P.message("pair-mac", key.publicKey, pc.pub, nonce, pc.nonce)), sig: clientSig, name });
  } else {
    state.send("auth", { sig: clientSig, name });
  }
  return state;

  async function macV2() {
    const hs = new S2.Handshake(), own = S2.newKx();
    const say = (type, fields) => { const text = P.encode(type, fields, undefined, 2); hs.add(Buffer.from(text)); conn.send(text); };
    const bytesOf = async (type) => { const f = await state.waitFor((x) => x.type === type, 3000, type); hs.add(got[frames.indexOf(f)]); return f; };
    say("hello", { role: "mac", app: "Mac Utils", version: "1.22.0", caps, pub: key.publicKey, nonce, kx: P.b64u(own.publicKey) });
    await until(() => frames.length, 3000, "hello ПК");
    if (frames[0].type !== "hello") throw new Error(`вместо hello — ${frames[0].type} ${frames[0].code}`);
    const pc = state.pc = frames[0];
    if (pc.v !== 2) { state.answeredV1 = pc; return state; }
    if (expectPc && pc.pub !== expectPc) throw new Error("другой ПК");
    hs.add(got[0]);
    hs.begin(S2.dh(own.privateKey, P.bytes(pc.kx, 32)));
    let ch = hs.channel("hs", "mac");
    // Приём и отправка переключаются порознь: приём на ap — сразу после mac-auth.
    v2 = state.v2 = { recv: ch, send: ch, hs };
    conn.send = (text) => state.rawBinary(v2.send.seal(S2.RECORD.text, Buffer.from(text)));
    conn.sendBinary = (buf, sent) => state.rawBinary(v2.send.seal(S2.RECORD.chunk, buf), sent);
    for (const b of early.splice(0)) onRecord(b);
    // Подписчики тестов на "text" / "binary" дальше видят содержимое записей.
    const inner = (e) => ({ text: "open-text", binary: "open-chunk" }[e] || e);
    for (const m of ["on", "off"]) { const base = conn[m].bind(conn); conn[m] = (e, fn) => base(inner(e), fn); }
    const thH = hs.th;
    const auth = await bytesOf("pc-auth");
    const sigPc = P.bytes(auth.sig, 64);
    if (!S2.same(P.bytes(auth.fin, 32), hs.finMac("pc", thH, sigPc)) || !P.verifyBytes(pc.pub, sigPc, S2.signed(S2.LABEL.pc, thH))) throw new Error("подпись ПК");
    if (stopAt === "pc-auth") return state;
    let tag = null;
    if (code !== null) {
      const sid = hs.th, ya = cpace.sampleScalar();
      const Ya = cpace.scalarMult(ya, S2.pakeGenerator(code, P.fromB64u(key.publicKey), P.fromB64u(pc.pub), sid));
      say("pake-a", { Y: P.b64u(Ya) });
      const thA = hs.th;
      await state.waitFor((f) => f.type === "pake-b" || f.type === "error", 3000, "pake-b");
      if (frames.some((f) => f.type === "error")) return state;
      const b = await bytesOf("pake-b");
      const Yb = P.bytes(b.Y, 32), keys = S2.pakeKeys(sid, cpace.scalarMultVfy(ya, Yb), Ya, Yb, thA);
      state.attemptsLeft = b.attemptsLeft;
      if (stopAt === "pake-b") return state;
      // Неверный код Mac видит первым — и ничего о себе не говорит.
      if (!S2.same(P.bytes(b.tag, 32), S2.tagPc(keys, thA, Yb))) { state.wrongCode = true; state.send("error", { code: "bad-code", message: "Неверный код" }); return state; }
      tag = S2.tagMac(keys, hs.th);
    }
    const th = hs.th, sig = key.sign2(S2.LABEL.mac, th);
    say("mac-auth", { sig: P.b64u(sig), fin: P.b64u(hs.finMac("mac", th, sig)), name, ...(tag ? { tag: P.b64u(tag) } : {}) });
    ch = hs.channel("ap", "mac");
    v2.recv = v2.send = ch;
    v2.thM = hs.th;
    return state;
  }
}

module.exports = { S2, cpace, sleep, until, makeServer, portOf, mac, P, fromSeed };
