"use strict";
// Сервер ПК против двойника Mac на 127.0.0.1 (в продукте — только адреса Tailscale).
const test = require("node:test");
const assert = require("node:assert/strict");
const net = require("net");
const crypto = require("crypto");
const { until, sleep, makeServer, portOf, mac, P, fromSeed } = require("./helpers.cjs");
const ws = require("../../link/ws");

function setup(t, extra) {
  const s = makeServer(extra);
  t.after(() => s.server.stop());
  return s;
}

async function pairMac(server, key = fromSeed(crypto.randomBytes(32))) {
  const code = server.openPairing();
  const m = await mac(server, { key, code });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  return { m, key };
}

test("без связи порт закрыт; «Связать с Mac» открывает, закрытие окна — закрывает", async (t) => {
  const { server } = setup(t);
  assert.equal(server.servers.size, 0, "Share без связи ничего не слушает");
  assert.equal(server.state.fingerprint, null, "ключ ПК без нужды не создаётся");
  server.openPairing();
  assert.deepEqual([...server.servers.keys()], ["127.0.0.1"]);
  server.closePairing();
  assert.equal(server.servers.size, 0);
});

test("5 неверных кодов — код сгорает; верный после этого не принимается; новый код — связывание, ready, status", async (t) => {
  const { server, store } = setup(t);
  const code = server.openPairing();
  const wrong = code === "000000" ? "111111" : "000000";
  const answers = [];
  for (let i = 0; i < 5; i++) {
    const m = await mac(server, { code: wrong });
    const e = await m.waitFor((f) => f.type === "error", 3000, "error");
    answers.push(e.code === "bad-code" ? e.attemptsLeft : e.code);
    await until(() => m.closed !== null);
    assert.equal(m.closed, P.CLOSE.pairing);
  }
  assert.deepEqual(answers, [4, 3, 2, 1, "code-burned"]);
  assert.equal(server.state.pairing.ended, "burned");
  const late = await mac(server, { code }).catch(() => null);
  assert.equal(late, null, "после сгорания порт закрыт (связанных Mac нет)");

  const fresh = server.openPairing();
  const m = await mac(server, { code: fresh, name: "Mac для теста" });
  const paired = await m.waitFor((f) => f.type === "paired");
  assert.ok(P.proofMatches(paired.proof, fresh, P.message("pair-pc", m.key.publicKey, m.pc.pub, m.nonce, m.pc.nonce)), "ПК доказал код");
  await m.waitFor((f) => f.type === "ready");
  const st = await m.waitFor((f) => f.type === "status");
  assert.equal(st.name, "TEST-PC");
  assert.equal(st.uptime, 42);
  assert.deepEqual(st.power, { source: "unknown", percent: null, minutesLeft: null });
  assert.deepEqual(m.pc.caps, ["lock"]);
  assert.ok(store.isKnown(m.key.publicKey));
  assert.equal(store.nameOf(m.key.publicKey), "Mac для теста");
  assert.equal(server.pairing.isOpen, false, "код использован");
});

test("связанный Mac входит по подписи; чужой и с кривой подписью — отказ 4401", async (t) => {
  const { server } = setup(t);
  const { key } = await pairMac(server);
  const again = await mac(server, { key });
  const ready = await again.waitFor((f) => f.type === "ready");
  assert.equal(ready.name, "TEST-PC", "имя ПК — только в ready");
  assert.equal(again.pc.name, undefined, "в hello имени ПК нет");
  assert.equal(again.pc.paired, undefined, "в hello нет признака «знаю ли этот ключ»");

  const stranger = await mac(server);
  const e = await stranger.waitFor((f) => f.type === "error");
  assert.equal(e.code, "unknown-key");
  await until(() => stranger.closed !== null);
  assert.equal(stranger.closed, P.CLOSE.auth);
  assert.equal(stranger.frames.find((f) => f.type === "status"), undefined, "чужому — ни имени, ни статуса");

  const forged = await mac(server, { key, raw: true });
  forged.send("hello", { role: "mac", app: "Mac Utils", version: "1", pub: key.publicKey, nonce: P.newNonce() });
  await forged.waitFor((f) => f.type === "hello");
  forged.send("auth", { sig: key.sign("mu-link/1\nclient\nдругая строка") });
  assert.equal((await forged.waitFor((f) => f.type === "error")).code, "bad-signature");
});

test("lock: только связанному Mac после ready; ack с тем же id", async (t) => {
  const { server } = setup(t);
  // До ready (сопряжение открыто, но Mac не связан) — not-paired, Windows не блокируется.
  server.openPairing();
  const early = await mac(server, { raw: true });
  early.send("hello", { role: "mac", app: "Mac Utils", version: "1", pub: fromSeed(crypto.randomBytes(32)).publicKey, nonce: P.newNonce() });
  await early.waitFor((f) => f.type === "hello");
  early.send("lock", {}, "c0");
  assert.equal((await early.waitFor((f) => f.type === "error")).code, "not-paired");
  assert.equal(server.locks.length, 0);

  const { m } = await pairMac(server);
  m.send("lock", {}, "c1");
  const ack = await m.waitFor((f) => f.type === "ack");
  assert.deepEqual([ack.id, ack.ok], ["c1", true]);
  assert.equal(server.locks.length, 1);
});

test("lock не вышел — ack ok:false с причиной", async (t) => {
  const { server } = setup(t, { lockError: "access-denied" });
  const { m } = await pairMac(server);
  m.send("lock", {}, "c2");
  const ack = await m.waitFor((f) => f.type === "ack");
  assert.deepEqual([ack.ok, ack.error], [false, "access-denied"]);
});

test("незнакомый тип не рвёт связь; ping → pong", async (t) => {
  const { server } = setup(t);
  const { m } = await pairMac(server);
  m.conn.send(JSON.stringify({ v: 2, type: "clipboard", id: "f1", items: [] }));
  m.send("ping", { t: 7 }, "k1");
  const pong = await m.waitFor((f) => f.type === "pong");
  assert.deepEqual([pong.id, pong.t], ["k1", 7]);
  assert.equal(m.closed, null);
});

test("отвязка с Mac: ПК забывает Mac и закрывает порт", async (t) => {
  const { server, store } = setup(t);
  const { m } = await pairMac(server);
  m.send("unpair", {});
  await until(() => m.closed !== null);
  assert.equal(m.closed, P.CLOSE.normal);
  assert.equal(store.hasPairs, false);
  await until(() => server.servers.size === 0, 2000, "порт закрыт");
});

test("отвязка на ПК: Mac получает unpair, удалённые функции снова выключены", async (t) => {
  const { server, store } = setup(t);
  const { m, key } = await pairMac(server);
  server.unpair(key.publicKey);
  await m.waitFor((f) => f.type === "unpair");
  await until(() => m.closed !== null);
  assert.equal(store.hasPairs, false);
});

test("подключение не с адреса Tailscale закрывается сразу", async (t) => {
  const { server } = setup(t, { allowRemote: () => false });
  server.openPairing();
  const port = await portOf(server);
  await assert.rejects(ws.connect({ host: "127.0.0.1", port, path: P.PATH, timeoutMs: 1000 }));
});

test("нет адреса Tailscale — «жду Tailscale» и частые повторы первые 2 мин, потом редкие", async (t) => {
  let calls = 0, addrs = [];
  const { server } = setup(t, { addresses: () => { calls++; return addrs; }, scanDelays: { fast: 20, window: 300, slow: 5000 } });
  server.openPairing();
  assert.equal(server.state.problem, "tailscale");
  await sleep(150);
  assert.ok(calls >= 4, `частые проверки: ${calls}`);
  addrs = ["127.0.0.1"];
  await until(() => server.servers.size === 1, 2000, "адрес появился — слушает");
  assert.equal(server.state.problem, null);
  // После окна в 2 мин (здесь 300 мс) при пропавшем адресе — редкие проверки.
  addrs = [];
  await sleep(350);
  server.reconcile();
  const before = calls;
  await sleep(200);
  assert.ok(calls - before <= 1, `редкие проверки: ${calls - before}`);
});

test("порт занят — понятная причина для окна", async (t) => {
  const blocker = net.createServer().listen(0, "127.0.0.1");
  await new Promise((r) => blocker.on("listening", r));
  t.after(() => blocker.close());
  const { server } = setup(t, { port: blocker.address().port });
  server.openPairing();
  await until(() => server.state.problem && server.state.problem !== "tailscale", 2000, "причина");
  assert.match(server.state.problem, /^Порт \d+ занят другой программой$/);
});

test("переименование ПК сразу уходит связанному Mac; тишина — 4408; второе подключение заменяет первое", async (t) => {
  const { server } = setup(t, { timing: { silence: 300, ping: 100 } });
  const { m, key } = await pairMac(server);
  server.rename("Рабочий ПК");
  await m.waitFor((f) => f.type === "status" && f.name === "Рабочий ПК");
  assert.equal(server.state.name, "Рабочий ПК");

  const second = await mac(server, { key });
  await second.waitFor((f) => f.type === "ready");
  await until(() => m.closed !== null);
  assert.equal(m.closed, P.CLOSE.replaced);

  // Двойник Mac не отвечает на ping ПК — через тишину ПК закрывает соединение.
  await until(() => second.closed !== null, 3000, "тишина");
  assert.equal(second.closed, P.CLOSE.timeout);
});

test("не больше 16 соединений без рукопожатия; после ready место освобождается", async (t) => {
  const { server } = setup(t, { limits: { pending: 3 } });
  server.openPairing();
  const raw = [];
  for (let i = 0; i < 3; i++) raw.push(await mac(server, { raw: true }));
  await until(() => server.sessions.size === 3);
  const port = await portOf(server);
  await assert.rejects(ws.connect({ host: "127.0.0.1", port, path: P.PATH, timeoutMs: 1000 }), "четвёртое — сразу закрыто");
  for (const r of raw) r.conn.destroy();
  await until(() => server.sessions.size === 0);
  const { m } = await pairMac(server);
  await m.waitFor((f) => f.type === "ready");
  assert.equal(require("../../link/server").MAX_PENDING, 16);
});
