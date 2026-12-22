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
  assert.deepEqual(m.pc.caps, ["lock", "clip-image", "files", "clip-text", "open-url", "session", "load", "wol", "power-ctl", "files-drop", "files-out"]);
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

test("соединений без рукопожатия не больше предела: новое с того же адреса вытесняет старое; после ready место освобождается", async (t) => {
  const { server } = setup(t, { limits: { pending: 3 } });
  server.openPairing();
  const raw = [];
  for (let i = 0; i < 3; i++) raw.push(await mac(server, { raw: true }));
  await until(() => server.sessions.size === 3);
  const fourth = await mac(server, { raw: true });
  await until(() => raw[0].closed !== null, 2000, "самое старое закрыто");
  assert.equal(server.sessions.size, 3);
  for (const r of [...raw, fourth]) r.conn.destroy();
  await until(() => server.sessions.size === 0);
  const { m } = await pairMac(server);
  await m.waitFor((f) => f.type === "ready");
  assert.equal(require("../../link/server").MAX_PENDING, 16);
});

// MARK: картинка в буфер ПК (§6.2)

function fakePNG(size) {
  // Подпись и заголовок IHDR 100×100, дальше — случайные байты: размер ПК читает из заголовка (аудит F14).
  const ihdr = Buffer.from("0000000d4948445200000064000000640806000000", "hex");
  return Buffer.concat([P.CLIP.png, ihdr, crypto.randomBytes(size - 8 - ihdr.length)]);
}

function sendClip(m, png, { id = "c9", transfer = crypto.randomUUID(), width = 100, height = 100, sha = null, chunks = null } = {}) {
  m.send("clip-image", { transfer, size: png.length, sha256: sha || crypto.createHash("sha256").update(png).digest("hex"), width, height }, id);
  const parts = chunks || [];
  if (!chunks) for (let off = 0; off < png.length; off += P.CHUNK.maxData) parts.push([off, png.subarray(off, off + P.CHUNK.maxData)]);
  for (const [off, data] of parts) m.conn.sendBinary(P.encodeChunk(P.CHUNK.kindClip, transfer, off, data));
}

test("картинка кусками → буфер Windows (PNG как есть) → ack с id команды", async (t) => {
  const written = [];
  const { server } = setup(t, { writeImage: async (png) => { written.push(png); return null; } });
  const { m } = await pairMac(server);
  const png = fakePNG(700000);
  sendClip(m, png, { id: "c1" });
  const ack = await m.waitFor((f) => f.type === "ack" && f.id === "c1", 5000, "ack");
  assert.equal(ack.ok, true);
  assert.equal(written.length, 1);
  assert.ok(written[0].equals(png), "собрано байт в байт");
});

test("картинка: не тот sha256 или не PNG — bad-image; не по порядку — bad-image; велика — too-large; буфер занят — clipboard-busy", async (t) => {
  let busy = false;
  const { server } = setup(t, { writeImage: async () => (busy ? "clipboard-busy" : null) });
  const { m } = await pairMac(server);
  sendClip(m, fakePNG(1000), { id: "s1", sha: "00".repeat(32) });
  assert.equal((await m.waitFor((f) => f.id === "s1")).error, "bad-image");
  const notPng = crypto.randomBytes(1000);
  sendClip(m, notPng, { id: "s2" });
  assert.equal((await m.waitFor((f) => f.id === "s2")).error, "bad-image");
  const png = fakePNG(600000);
  sendClip(m, png, { id: "s3", chunks: [[262144, png.subarray(262144, 524288)]] });
  assert.equal((await m.waitFor((f) => f.id === "s3")).error, "bad-image");
  m.send("clip-image", { transfer: crypto.randomUUID(), size: P.CLIP.maxBytes + 1, sha256: "", width: 10, height: 10 }, "s4");
  assert.equal((await m.waitFor((f) => f.id === "s4")).error, "too-large");
  m.send("clip-image", { transfer: crypto.randomUUID(), size: 10, sha256: "", width: 20000, height: 10 }, "s5");
  assert.equal((await m.waitFor((f) => f.id === "s5")).error, "too-large");
  busy = true;
  sendClip(m, fakePNG(500), { id: "s6" });
  assert.equal((await m.waitFor((f) => f.id === "s6")).error, "clipboard-busy");
  assert.equal(m.closed, null, "связь не рвётся");
});

test("картинка — только связанному Mac после ready", async (t) => {
  const written = [];
  const { server } = setup(t, { writeImage: async (png) => { written.push(png); return null; } });
  server.openPairing();
  const early = await mac(server, { raw: true });
  early.send("hello", { role: "mac", app: "Mac Utils", version: "1", pub: fromSeed(crypto.randomBytes(32)).publicKey, nonce: P.newNonce() });
  await early.waitFor((f) => f.type === "hello");
  sendClip(early, fakePNG(100), { id: "e1" });
  assert.equal((await early.waitFor((f) => f.type === "error")).code, "not-paired");
  await sleep(100);
  assert.equal(written.length, 0);
});

test("ДБЖ (§6.3): status несёт power только для чтения; \"shutdown\" ранних бет — не в caps, без выключателя — ack unsupported", async (t) => {
  const power = { source: "battery", percent: 64, minutesLeft: 9, via: "nut", onBatterySec: 30 };
  const { server } = setup(t, { power: () => power });
  server.openPairing();
  const early = await mac(server, { raw: true });
  early.send("hello", { role: "mac", app: "Mac Utils", version: "1", pub: fromSeed(crypto.randomBytes(32)).publicKey, nonce: P.newNonce() });
  await early.waitFor((f) => f.type === "hello");
  early.send("shutdown", {}, "c0");
  assert.equal((await early.waitFor((f) => f.type === "error")).code, "not-paired");

  const { m } = await pairMac(server);
  assert.ok(!m.pc.caps.includes("shutdown"));
  const st = await m.waitFor((f) => f.type === "status");
  assert.deepEqual(st.power, power);
  m.send("shutdown", {}, "c9");
  const ack = await m.waitFor((f) => f.type === "ack" && f.id === "c9");
  assert.deepEqual([ack.ok, ack.error], [false, "unsupported"], "без powerControl ПК не выключается");
});

// §6.8: перезагрузка, выключение и сон по команде человека с Mac.
function powerSetup(t, extra = {}) {
  const calls = [];
  let enabled = true, answer = null, now = 1_000_000;
  const s = setup(t, { powerControl: async (action, o) => { calls.push([action, o.force]); return answer; },
    powerEnabled: () => enabled, now: () => now, ...extra });
  return { ...s, calls, set: (o) => { if ("enabled" in o) enabled = o.enabled; if ("answer" in o) answer = o.answer; if ("now" in o) now = o.now; } };
}

test("§6.8: \"power-ctl\" в caps; restart, shutdown, sleep — powerControl и ack; force — только true", async (t) => {
  const { server, calls } = powerSetup(t);
  const { m } = await pairMac(server);
  assert.ok(m.pc.caps.includes("power-ctl"));
  m.send("sleep", {}, "p1");
  assert.equal((await m.waitFor((f) => f.type === "ack" && f.id === "p1")).ok, true);
  m.send("restart", { force: "yes" }, "p2");
  assert.equal((await m.waitFor((f) => f.type === "ack" && f.id === "p2")).ok, true);
  assert.deepEqual(calls, [["sleep", false], ["restart", false]], "force — только булево true");
});

test("§6.8: выключено в «Функциях» — ack disabled, команда не выполняется", async (t) => {
  const { server, calls, set } = powerSetup(t);
  set({ enabled: false });
  const { m } = await pairMac(server);
  m.send("shutdown", { force: false }, "p1");
  const ack = await m.waitFor((f) => f.type === "ack" && f.id === "p1");
  assert.deepEqual([ack.ok, ack.error], [false, "disabled"]);
  assert.equal(calls.length, 0);
});

test("§6.8: выключение уже идёт — повтор без force — busy; force и сон проходят; через 2 мин — снова можно", async (t) => {
  const { server, calls, set } = powerSetup(t);
  const { m } = await pairMac(server);
  m.send("shutdown", { force: false }, "p1");
  assert.equal((await m.waitFor((f) => f.type === "ack" && f.id === "p1")).ok, true);
  m.send("restart", { force: false }, "p2");
  assert.equal((await m.waitFor((f) => f.type === "ack" && f.id === "p2")).error, "busy");
  m.send("shutdown", { force: true }, "p3");
  assert.equal((await m.waitFor((f) => f.type === "ack" && f.id === "p3")).ok, true, "«Выключить принудительно» после мягкой попытки");
  set({ now: 1_000_000 + 121_000 });
  m.send("restart", {}, "p4");
  assert.equal((await m.waitFor((f) => f.type === "ack" && f.id === "p4")).ok, true);
  assert.deepEqual(calls.map((c) => c.join(":")), ["shutdown:false", "shutdown:true", "restart:false"]);
});

test("§6.8: Windows отказала — ack с кодом, busy не ставится", async (t) => {
  const { server, calls, set } = powerSetup(t);
  set({ answer: "win-5" });
  const { m } = await pairMac(server);
  m.send("restart", {}, "p1");
  assert.equal((await m.waitFor((f) => f.type === "ack" && f.id === "p1")).error, "win-5");
  set({ answer: null });
  m.send("restart", {}, "p2");
  assert.equal((await m.waitFor((f) => f.type === "ack" && f.id === "p2")).ok, true);
  assert.equal(calls.length, 2);
});

test("без ДБЖ power как в первой версии", async (t) => {
  const { server } = setup(t);
  const { m } = await pairMac(server);
  assert.deepEqual((await m.waitFor((f) => f.type === "status")).power, { source: "unknown", percent: null, minutesLeft: null });
});

test("общий буфер (§6.4): clip-sync включает; clip-text с Mac → буфер, ack; ПК → Mac текст и картинка кусками с ack", async (t) => {
  const got = [];
  const syncs = [];
  const { server } = setup(t, { clipText: async (text) => { got.push(text); return null; }, onClipSync: (s) => syncs.push(s) });
  assert.equal(await server.sendClipText("до включения"), "not-connected");
  const { m } = await pairMac(server);
  assert.equal(await server.sendClipText("ещё не включено"), "not-connected", "без clip-sync ПК ничего не шлёт");
  m.send("clip-sync", { on: true, secrets: false });
  await until(() => syncs.length === 1);
  assert.deepEqual(syncs[0], { on: true, secrets: false });

  m.send("clip-text", { text: "с Mac" }, "t1");
  const ack = await m.waitFor((f) => f.type === "ack" && f.id === "t1");
  assert.equal(ack.ok, true);
  assert.deepEqual(got, ["с Mac"]);
  m.send("clip-text", { text: "a".repeat(P.CLIP.maxTextBytes + 1) }, "t2");
  assert.equal((await m.waitFor((f) => f.type === "ack" && f.id === "t2")).error, "too-large");

  // ПК → Mac: Mac (тестовый двойник) отвечает ack.
  m.conn.on("text", (raw) => { const f = JSON.parse(raw); if (f.type === "clip-text") m.send("ack", { ok: true }, f.id); });
  assert.equal(await server.sendClipText("с ПК"), null);
  assert.equal((await m.waitFor((f) => f.type === "clip-text")).text, "с ПК");

  const png = Buffer.concat([P.CLIP.png, crypto.randomBytes(300 * 1024)]);
  const chunks = [];
  m.conn.on("binary", (b) => chunks.push(P.decodeChunk(b)));
  let header = null;
  m.conn.on("text", (raw) => { const f = JSON.parse(raw); if (f.type === "clip-image") header = f; });
  const sending = server.sendClipImage(png, 640, 480);
  await until(() => header && chunks.reduce((n, c) => n + c.data.length, 0) === png.length, 3000, "куски картинки");
  assert.deepEqual([header.size, header.width, header.height], [png.length, 640, 480]);
  assert.equal(header.sha256, crypto.createHash("sha256").update(png).digest("hex"));
  assert.equal(chunks.length, 2);
  assert.ok(chunks.every((c) => c.transfer === header.transfer && c.kind === P.CHUNK.kindClip));
  m.send("ack", { ok: true }, header.id);
  assert.equal(await sending, null);

  m.send("clip-sync", { on: false });
  await until(() => syncs.length === 2);
  assert.equal(syncs[1].on, false);
  assert.equal(await server.sendClipText("после выключения"), "not-connected");
});

test("ревью #236: сеанс Mac с общим буфером закрыт — ПК выключает общий буфер сам", async (t) => {
  const syncs = [];
  const { server } = setup(t, { onClipSync: (s) => syncs.push(s) });
  const { m } = await pairMac(server);
  m.send("clip-sync", { on: true, secrets: false });
  await until(() => syncs.length === 1);
  m.conn.close?.() ?? m.conn.destroy?.();
  await until(() => syncs.length === 2, 3000, "выкл после закрытия");
  assert.deepEqual(syncs[1], { on: false, secrets: false });
});

test("open-url (§6.5): только связанному Mac после ready; ack с причиной", async (t) => {
  const asked = [];
  const { server } = setup(t, { openUrl: async (url) => { asked.push(url); return url.startsWith("https:") ? null : "bad-url"; } });
  server.openPairing();
  const early = await mac(server, { raw: true });
  early.send("hello", { role: "mac", app: "Mac Utils", version: "1", pub: fromSeed(crypto.randomBytes(32)).publicKey, nonce: P.newNonce() });
  await early.waitFor((f) => f.type === "hello");
  early.send("open-url", { url: "https://e.com" }, "u0");
  assert.equal((await early.waitFor((f) => f.type === "error")).code, "not-paired");
  assert.deepEqual(asked, []);
  const { m } = await pairMac(server);
  m.send("open-url", { url: "https://e.com" }, "u1");
  assert.deepEqual([(await m.waitFor((f) => f.type === "ack" && f.id === "u1")).ok], [true]);
  m.send("open-url", { url: "file:///C:/x" }, "u2");
  assert.equal((await m.waitFor((f) => f.type === "ack" && f.id === "u2")).error, "bad-url");
});

test("ревью #236b: отвязка с Mac (unpair) — общий буфер выключается сразу", async (t) => {
  const syncs = [];
  const { server } = setup(t, { onClipSync: (s) => syncs.push(s) });
  const { m } = await pairMac(server);
  m.send("clip-sync", { on: true, secrets: false });
  await until(() => syncs.length === 1);
  m.send("unpair", {});
  await until(() => syncs.length >= 2, 3000, "выкл после unpair с Mac");
  assert.deepEqual(syncs[1], { on: false, secrets: false });
  await sleep(200);
  assert.equal(syncs.length, 2, "закрытие после отвязки второй раз не сообщает");
});

test("ревью #236b: «Отвязать» на ПК — общий буфер выключается сразу", async (t) => {
  const syncs = [];
  const { server } = setup(t, { onClipSync: (s) => syncs.push(s) });
  const { m, key } = await pairMac(server);
  m.send("clip-sync", { on: true, secrets: false });
  await until(() => syncs.length === 1);
  server.unpair(key.publicKey);
  assert.deepEqual(syncs[1], { on: false, secrets: false }, "сразу, до закрытия соединения");
  await sleep(200);
  assert.equal(syncs.length, 2);
});

test("бета 1690345: причина закрытия связи — в журнале ПК (выход Share — код 1000 с причиной; закрыл Mac; отвязка)", async (t) => {
  const logs = [];
  const { server } = setup(t, { log: (l) => logs.push(l) });
  const { m } = await pairMac(server);
  m.conn.close(1000);
  await until(() => logs.some((l) => /отключился \(код 1000, закрыл Mac\)/.test(l)), 2000, logs.join("\n"));
  const again = await pairMac(server);
  server.stopWhy = "Share выходит: закрыто главное окно";
  server.stop();
  await until(() => again.m.closed !== null);
  assert.equal(again.m.closed, P.CLOSE.normal, "Mac видит штатный 1000");
  assert.ok(logs.some((l) => l.includes("отключился (код 1000, Share выходит: закрыто главное окно)")), logs.join("\n"));
  assert.equal(logs.filter((l) => /отключился/.test(l)).length, 2, "без двойных строк");
});

test("журнал ПК 29.11: запись картинки бросила исключение — в журнал, Mac получает отказ, связь и сервер живы", async (t) => {
  const logs = [];
  const { server } = setup(t, { log: (l) => logs.push(l), writeImage: async () => { throw new TypeError("clipboard.writeImage is not a function"); } });
  const { m } = await pairMac(server);
  sendClip(m, fakePNG(1000), { id: "img1" });
  await until(() => logs.some((l) => /writeImage is not a function/.test(l)), 3000, logs.join("\n"));
  m.send("ping", {}, "p1");
  await m.waitFor((f) => f.type === "pong", 3000, "связь жива");
  assert.equal(m.closed, null);
});

// Этап «Сервер» (§6.6): добавочные поля status, пауза общего буфера, пока буфер переносит RDP с этого Mac.
test("status §6.6: session, load, update — добавочно; поставщик не подменяет имя, версию и питание; сбой поставщика status не ломает", async (t) => {
  let extra = { session: { kind: "rdp", state: "active", client: "MACBOOKAIR", fromLinkedMac: true, clipboardViaRdp: true, idleSec: 3 },
    load: { cpu: 7, mem: 41, diskFreeGB: 212, uptime: 100 }, update: { pending: null, when: "night" }, name: "чужое", version: "0", power: { source: "battery" } };
  const { server } = setup(t, { extraStatus: () => { if (extra === "boom") throw new Error("boom"); return extra; } });
  const { m } = await pairMac(server);
  const st = await m.waitFor((f) => f.type === "status");
  assert.deepEqual(st.session, extra.session);
  assert.deepEqual(st.load, extra.load);
  assert.deepEqual(st.update, extra.update);
  assert.notEqual(st.name, "чужое");
  assert.notEqual(st.version, "0");
  assert.equal(st.power.source, "unknown");
  extra = "boom";
  const plain = server.status();
  assert.ok(!("session" in plain) && !("load" in plain) && !("update" in plain), "без поставщика — кадр как раньше");
  assert.deepEqual(server.peers().map((p) => p.address), ["127.0.0.1"], "Mac на связи — с адресом соединения");
});

test("буфер через RDP (§6.6): clip-text — ack off; clip-image (и снимок §6.2) — ack ok без записи, картинку несёт RDP; пауза снята — снова кладёт", async (t) => {
  const got = [], written = [];
  let paused = "off";
  const { server } = setup(t, { clipText: async (text) => { got.push(text); return null; }, clipPaused: () => paused,
    writeImage: async (png) => { written.push(png); return null; } });
  const { m } = await pairMac(server);
  m.send("clip-sync", { on: true, secrets: false }, "y1");
  m.send("clip-text", { text: "через RDP" }, "t1");
  assert.deepEqual(await m.waitFor((f) => f.type === "ack" && f.id === "t1").then((a) => [a.ok, a.error]), [false, "off"]);
  sendClip(m, fakePNG(2000), { id: "i1" });
  const ack = await m.waitFor((f) => f.type === "ack" && f.id === "i1");
  assert.deepEqual([ack.ok, ack.error], [true, undefined], "Mac не покажет «Снимок не попал в буфер ПК»");
  assert.deepEqual([got.length, written.length], [0, 0], "в буфер Windows ничего — его наполняет RDP");
  paused = null;
  m.send("clip-text", { text: "после RDP" }, "t2");
  assert.equal((await m.waitFor((f) => f.type === "ack" && f.id === "t2")).ok, true);
  assert.deepEqual(got, ["после RDP"]);
  sendClip(m, fakePNG(2000), { id: "i2" });
  assert.equal((await m.waitFor((f) => f.type === "ack" && f.id === "i2")).ok, true);
  assert.equal(written.length, 1);
});
