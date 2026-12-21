"use strict";
// Двойник Mac для тестов MU Link: подключается к серверу ПК на 127.0.0.1 и проходит рукопожатие по docs/mu-link-protocol.md.
const crypto = require("crypto");
const P = require("../../link/protocol");
const ws = require("../../link/ws");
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

/** Mac: hello → (pair | auth) → ready. Возвращает { conn, frames, pc, closed, send, waitFor }. */
async function mac(server, { key = fromSeed(crypto.randomBytes(32)), code = null, name = "Тестовый Mac", raw = false, caps = [] } = {}) {
  const port = await portOf(server);
  const conn = await ws.connect({ host: "127.0.0.1", port, path: P.PATH });
  const frames = [];
  const state = { conn, frames, key, closed: null, pc: null };
  conn.on("text", (t) => frames.push(JSON.parse(t)));
  // Двоичные кадры от ПК (§7.3: куски файлов ПК → Mac).
  state.chunks = [];
  conn.on("binary", (b) => state.chunks.push(P.decodeChunk(b)));
  conn.on("close", (code) => { state.closed = code; });
  state.send = (type, fields = {}, id) => conn.send(P.encode(type, fields, id));
  state.waitFor = async (pred, ms = 3000, what) => {
    await until(() => frames.find(pred), ms, what).catch(() => {});
    const f = frames.find(pred);
    if (!f) throw new Error(`нет кадра: ${what || pred}; пришло: ${frames.map((x) => x.type).join(",")}; закрыто ${state.closed}`);
    return f;
  };
  if (raw) return state;
  const nonce = P.newNonce();
  state.nonce = nonce;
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
}

module.exports = { sleep, until, makeServer, portOf, mac, P, fromSeed };
