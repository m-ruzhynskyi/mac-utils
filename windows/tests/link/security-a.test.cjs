"use strict";
// Аудит безопасности MU Link, выпуск А (протокол не меняется). Каждый тест падает на коде до исправления.
// Чужой узел tailnet — двойник на ::1, связанный Mac — на 127.0.0.1: у них разные адреса. Наружу ничего не подключается.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const os = require("os");
const net = require("net");
const path = require("path");
const crypto = require("crypto");
const { EventEmitter } = require("events");
const { until, sleep, makeServer, portOf, mac, P, fromSeed } = require("./helpers.cjs");
const { LinkStore } = require("../../link/store");
const { cleanSegment, FileReceiver } = require("../../link/files");
const index = require("../../link/index");

const PC_ENV = { SystemRoot: "C:\\Windows" };
const newKey = () => fromSeed(crypto.randomBytes(32));

function tmp(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mu-sec-a-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

/** Сервер на двух адресах петли; клиентские сокеты теста закрываются вместе с ним. */
function setup(t, extra = {}) {
  const lines = [];
  const s = makeServer({ addresses: () => ["127.0.0.1", "::1"], allowRemote: (a) => ["127.0.0.1", "::ffff:127.0.0.1", "::1"].includes(a),
    log: (m) => lines.push(m), ...extra });
  const sockets = [];
  t.after(() => { for (const x of sockets) x.destroy(); s.server.stop(); });
  return { ...s, lines, sockets };
}

/** Сырой TCP чужого узла (или с адреса Mac); closed — когда сервер разорвал. */
async function raw(ctx, host = "::1") {
  await until(() => ctx.server.servers.get(host)?.address(), 2000, "сервер слушает");
  const x = net.connect({ host, port: ctx.server.servers.get(host).address().port });
  x.gone = false; x.text = ""; x.started = Date.now();
  x.on("error", () => {});
  x.on("close", () => { x.gone = true; x.lasted = Date.now() - x.started; });
  x.on("data", (d) => { x.text += d.toString("latin1"); });
  ctx.sockets.push(x);
  await Promise.race([new Promise((r) => x.once("connect", r)), new Promise((r) => x.once("close", r))]);
  return x;
}
const upgrade = (extra = "") => `GET ${P.PATH} HTTP/1.1\r\nHost: pc\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n` +
  `Sec-WebSocket-Key: ${crypto.randomBytes(16).toString("base64")}\r\nSec-WebSocket-Version: 13\r\n${extra}\r\n`;
/** Чужой узел: WebSocket открыт, дальше молчит. */
async function silent(ctx, host) { const x = await raw(ctx, host); x.write(upgrade()); return x; }
/** Кадр клиента с нулевой маской. */
function frame(b0, payload = Buffer.alloc(0)) {
  const n = payload.length;
  const len = n < 126 ? Buffer.from([0x80 | n]) : Buffer.from([0x80 | 126, n >> 8, n & 255]);
  return Buffer.concat([Buffer.from([b0]), len, Buffer.alloc(4), payload]);
}
async function paired(ctx, key = newKey()) {
  const m = await mac(ctx.server, { key, code: ctx.server.openPairing() });
  await m.waitFor((f) => f.type === "ready", 3000, "ready");
  return { m, key };
}
const alive = (list) => list.filter((x) => !x.gone).length;

/** PNG только с заголовком: подпись, IHDR заданного размера и хвост. */
function png(width, height) {
  const h = Buffer.alloc(25);
  h.writeUInt32BE(13, 0); h.write("IHDR", 4, "latin1"); h.writeUInt32BE(width, 8); h.writeUInt32BE(height, 12); h[16] = 8; h[17] = 6;
  return Buffer.concat([P.CLIP.png, h, crypto.randomBytes(64)]);
}
function sendImage(m, data, id, said = [100, 100]) {
  const transfer = crypto.randomUUID();
  m.send("clip-image", { transfer, size: data.length, sha256: crypto.createHash("sha256").update(data).digest("hex"), width: said[0], height: said[1] }, id);
  m.conn.sendBinary(P.encodeChunk(P.CHUNK.kindClip, transfer, 0, data));
}

// MARK: F3

test("F3: до входа фрагменты запрещены — поток пустых продолжений рвётся сразу, Mac входит без задержки", async (t) => {
  const ctx = setup(t);
  const { key } = await paired(ctx);
  const evil = await silent(ctx);
  await until(() => evil.text.includes("101"), 2000, "101");
  evil.write(Buffer.concat([frame(0x01, Buffer.from("{")), ...Array(2000).fill(frame(0x00))]));
  await until(() => evil.gone, 1500, "поток фрагментов разорван");
  const at = Date.now();
  await (await mac(ctx.server, { key })).waitFor((f) => f.type === "ready", 3000, "ready");
  assert.ok(Date.now() - at < 1000, "Mac не ждал");
});

test("F3: после входа — до 64 фрагментов на сообщение; обычное сообщение из трёх частей проходит", async (t) => {
  const ctx = setup(t);
  const { m, key } = await paired(ctx);
  const text = m.v2.send.seal(1, Buffer.from(P.encode("ping", { t: 7 }, "p1", 2)));
  const part = (b0, b) => m.conn.socket.write(frame(b0, b));
  part(0x02, text.subarray(0, 5)); part(0x00, text.subarray(5, 9)); part(0x80, text.subarray(9));
  assert.equal((await m.waitFor((f) => f.type === "pong" && f.id === "p1")).t, 7);
  const m2 = await mac(ctx.server, { key });
  await m2.waitFor((f) => f.type === "ready");
  m2.conn.socket.write(Buffer.concat([frame(0x01, Buffer.from("{")), ...Array(200).fill(frame(0x00))]));
  await until(() => m2.closed !== null, 1500, "200 фрагментов — разрыв");
  assert.equal(m2.closed, 1009);
});

test("F3: до входа кадр не больше 4 КБ, после входа — как раньше", async (t) => {
  const ctx = setup(t);
  const { m } = await paired(ctx);
  m.send("ping", { t: 1, pad: "x".repeat(500000) }, "big");
  await m.waitFor((f) => f.type === "pong" && f.id === "big");
  const evil = await mac(ctx.server, { raw: true, old: true });
  evil.send("ping", { pad: "x".repeat(5000) });
  await until(() => evil.closed !== null, 1500, "большой кадр до входа — разрыв");
  assert.equal(evil.closed, 1009);
});

// MARK: F4

test("F4: 16 молчащих подключений чужого узла не мешают Mac войти; у чужого — не больше 3", async (t) => {
  const ctx = setup(t);
  const { m, key } = await paired(ctx);
  m.conn.destroy();
  await until(() => ctx.server.sessions.size === 0);
  const evil = [];
  for (let i = 0; i < 16; i++) evil.push(await silent(ctx));
  await sleep(200);
  const at = Date.now();
  const again = await mac(ctx.server, { key });
  await again.waitFor((f) => f.type === "ready", 1500, "ready");
  assert.ok(Date.now() - at < 1000);
  assert.ok(alive(evil) <= 3, `у чужого осталось ${alive(evil)}`);
});

test("F4: TCP без HTTP — не больше 4 с адреса (было без предела)", async (t) => {
  const ctx = setup(t);
  await paired(ctx);
  const evil = await Promise.all(Array.from({ length: 60 }, () => raw(ctx)));
  await until(() => alive(evil) <= 4, 2000, "лишние закрыты").catch(() => {});
  assert.ok(alive(evil) <= 4, `висят ${alive(evil)}`);
});

test("F4: молчащий TCP закрывается по сроку заголовков, а вход считается от TCP-подключения", async (t) => {
  const ctx = setup(t, { limits: { headersMs: 1200 }, timing: { handshake: 1500 } });
  ctx.server.openPairing();
  const mute = await raw(ctx), late = await raw(ctx);
  await sleep(900);
  late.write(upgrade());
  await until(() => mute.gone && late.gone, 4000, "оба закрыты");
  // Закрытие WebSocket ждёт ответа до 1 с: 1,5 + 1 с. Со сроком от заголовков было бы 0,9 + 1,5 + 1 = 3,4 с.
  assert.ok(late.lasted < 3000, `${late.lasted} мс`);
  assert.ok(P.HANDSHAKE_MS <= 3000);
});

test("F4: общий предел — место связанному Mac есть всегда, и после перезапуска ПК (адрес помнится)", async (t) => {
  const file = path.join(tmp(t), "mu-link.json");
  const first = setup(t, { store: new LinkStore(file) });
  const { key } = await paired(first);
  first.server.stop();
  const limits = { sockets: 6, reserved: 2, socketsPerAddress: 50, perAddress: 50, pending: 4 };
  const ctx = setup(t, { store: new LinkStore(file), limits, identity: first.identity });
  const evil = [];
  for (let i = 0; i < 12; i++) evil.push(await silent(ctx));
  await sleep(200);
  const m = await mac(ctx.server, { key });
  await m.waitFor((f) => f.type === "ready", 1500, "ready");
  assert.ok(alive(evil) <= 4, `чужих ${alive(evil)}`);
  for (let i = 0; i < 12; i++) await silent(ctx);
  await sleep(200);
  assert.equal(m.closed, null, "готовый сеанс не вытесняется");
});

// MARK: F5

test("F5: до входа чужие поля не возвращаются, отказ — один на соединение", async (t) => {
  const ctx = setup(t);
  ctx.server.openPairing();
  const evil = await mac(ctx.server, { raw: true, old: true });
  for (let i = 0; i < 20; i++) evil.send("file-offer", { file: "МЕТКА".repeat(300), name: "x" });
  await evil.waitFor((f) => f.type === "file-cancel" && f.reason === "not-paired");
  await sleep(150);
  assert.equal(evil.frames.length, 1, "ответов");
  assert.ok(!JSON.stringify(evil.frames).includes("МЕТКА"));
});

test("F5: до входа клиент не читает — очередь отправки больше 64 КБ рвёт соединение", async (t) => {
  const ctx = setup(t);
  ctx.server.openPairing();
  const evil = await mac(ctx.server, { raw: true, old: true });
  await until(() => ctx.server.sessions.size === 1);
  const [s] = ctx.server.sessions;
  Object.defineProperty(s.ws.socket, "writableLength", { get: () => 70 * 1024 });
  evil.conn.socket.write(frame(0x89, Buffer.from("ping")));
  await until(() => evil.closed !== null, 1500, "разрыв по очереди");
});

// MARK: F6

for (const side of ["ПК", "Mac"]) {
  test(`F6: отвязка с ${side}, файл не пишется — сеанс рвётся, ключ не принимается, человек видит ошибку, запись повторяется`, async (t) => {
    const file = path.join(tmp(t), "mu-link.json");
    const ctx = setup(t, { store: new LinkStore(file), timing: { storeRetry: 60 } });
    const { m, key } = await paired(ctx);
    ctx.server.openPairing(); // порт остаётся открытым и без связанных Mac
    const rename = t.mock.method(fs, "renameSync", () => { throw Object.assign(new Error("занят антивирусом"), { code: "EPERM" }); });
    if (side === "ПК") { try { ctx.server.unpair(key.publicKey); } catch (_) {} } else m.send("unpair");
    await until(() => m.closed !== null, 1500, "сеанс отвязанного Mac закрыт");
    const again = await mac(ctx.server, { key });
    assert.equal((await again.waitFor((f) => f.type === "error")).code, "unknown-key");
    const st = ctx.server.state;
    assert.deepEqual([st.unsaved.error, st.unsaved.revoked], ["EPERM", ["Тестовый Mac"]]);
    assert.match(index.describe(st).problem, /EPERM/);
    assert.ok(new LinkStore(file).isKnown(key.publicKey), "в файле ключ ещё есть — отзыв не завершён");
    assert.ok(!ctx.lines.some((l) => /: отвязан Mac/.test(l)), "в журнале отзыв не назван завершённым");
    await sleep(150);
    rename.mock.restore();
    await until(() => ctx.server.state.unsaved === null, 2000, "запись повторена");
    assert.ok(!new LinkStore(file).isKnown(key.publicKey), "после перезапуска ключ не вернётся");
    assert.ok(ctx.lines.some((l) => /: отвязан Mac/.test(l)));
    assert.deepEqual(fs.readdirSync(path.dirname(file)), ["mu-link.json"], "временных файлов не осталось");
  });
}

test("F6: «Обзор» не пишет «Всё работает», пока отвязка не записана, — и когда связанных Mac уже нет", () => {
  const view = require("../../ui/view");
  const { IDS } = require("../../ui/catalog");
  const i18n = require("../../i18n");
  const flags = Object.fromEntries(IDS.map((id) => [id, true]));
  for (const lang of i18n.LANGS) {
    const ok = i18n.translator(lang)("station.head.ok");
    for (const link of [{ macs: [], paired: false }, { macs: [{ name: "Другой", online: true, rtt: 5 }], paired: true }, { macs: [{ name: "Другой", online: false }], paired: true }]) {
      const build = (l) => view.build({ lang, now: Date.now(), features: flags, available: flags, link: l, update: { pending: null, mode: "night" }, checklist: [] });
      const problem = "Отвязка «MacBook» не завершена (EPERM)";
      const o = build({ ...link, problem, unsaved: "unpair" }).overview;
      assert.equal(o.chip.kind, "warn");
      assert.ok(o.chip.text !== ok && !/station\./.test(o.chip.text), o.chip.text);
      assert.notEqual(o.chip.text, build({ ...link, problem, unsaved: "list" }).overview.chip.text, "отвязка и просто список — разные слова");
      const tile = o.tiles.find((x) => x.id === "link");
      assert.deepEqual([tile.chip.kind, tile.sub], ["warn", problem], "плитка говорит, что случилось");
      if (link.macs[0]?.online !== false) assert.equal(build(link).overview.chip.text, ok, "записалось — снова всё работает");
    }
  }
});

// MARK: F7

test("F7: 100.64.0.0/10 на чужом адаптере (модем оператора) — не Tailscale", () => {
  const v4 = (address) => ({ address, internal: false });
  assert.deepEqual(P.tailscaleAddresses({ "Мобильный модем": [v4("100.70.1.2")] }), []);
  assert.deepEqual(P.tailscaleAddresses({ "Мобильный модем": [v4("100.70.1.2")], Tailscale: [v4("100.110.0.5")] }), ["100.110.0.5"]);
  assert.deepEqual(P.tailscaleAddresses({ "Ethernet 7": [v4("100.110.0.5"), v4("fd7a:115c:a1e0::5")] }), ["100.110.0.5", "fd7a:115c:a1e0::5"], "переименованный адаптер");
});

// MARK: F8

test("F8: неверная подпись — один ответ, связан ключ или нет; верная подпись незнакомого ключа — unknown-key", async (t) => {
  const ctx = setup(t);
  const { key } = await paired(ctx);
  const answer = async (pub) => {
    const x = await mac(ctx.server, { raw: true, old: true });
    x.send("hello", { role: "mac", app: "Mac Utils", version: "1", pub, nonce: P.newNonce() });
    await x.waitFor((f) => f.type === "hello");
    x.send("auth", { sig: newKey().sign("mu-link/1\nчужая подпись"), name: "x" });
    const { code, message } = await x.waitFor((f) => f.type === "error");
    await until(() => x.closed !== null);
    return { code, message, closed: x.closed };
  };
  const known = await answer(key.publicKey);
  assert.deepEqual(await answer(newKey().publicKey), known);
  assert.equal(known.code, "bad-signature");
  assert.equal((await (await mac(ctx.server)).waitFor((f) => f.type === "error")).code, "unknown-key", "Mac узнаёт, что его забыли");
});

// MARK: F9

test("F9: запрос с Origin (сайт в браузере) — 403, без Origin (Mac) — 101", async (t) => {
  const ctx = setup(t);
  ctx.server.openPairing();
  const site = await raw(ctx);
  site.write(upgrade("Origin: http://evil.example\r\n"));
  await until(() => site.text, 2000, "ответ сайту");
  assert.match(site.text, /^HTTP\/1\.1 403 /);
  const app = await silent(ctx);
  await until(() => app.text, 2000, "ответ Mac");
  assert.match(app.text, /^HTTP\/1\.1 101 /);
});

// MARK: F11

test("F11: системные программы — только полным путём", async () => {
  const sys32 = "C:\\Windows\\System32\\";
  const files = [];
  const execFile = (file, _a, _o, done) => { files.push(file); done(null, ""); };
  await require("../../link/power").readSample({ execFile, platform: "win32", readViewPower: async () => null });
  await require("../../ui/checklist").readFacts({ execFile, platform: "win32" });
  assert.ok(files.length >= 6);
  for (const f of files) assert.match(f, /^[A-Z]:\\.*\\System32\\/i);
  const calls = [];
  const spawn = (file) => { calls.push(file); const c = new EventEmitter(); setImmediate(() => c.emit("exit", 0)); return c; };
  assert.equal(await index.lockWindows(spawn, { platform: "win32", env: PC_ENV }), null);
  assert.deepEqual(calls, [`${sys32}rundll32.exe`]);
  // И во всём коде: имя *.exe первым аргументом запуска — никогда не короткое.
  const root = path.join(__dirname, "..", "..");
  const walk = (d) => fs.readdirSync(d, { withFileTypes: true }).flatMap((e) => (["node_modules", "tests", "dist", "bin"].includes(e.name) ? []
    : e.isDirectory() ? walk(path.join(d, e.name)) : /\.js$/.test(e.name) ? [path.join(d, e.name)] : []));
  const short = walk(root).filter((f) => /\b(run|spawn|execFile|execFileSync|spawnSync)\((\w+, )?"[\w.-]+"/.test(fs.readFileSync(f, "utf8")));
  assert.deepEqual(short.map((f) => path.relative(root, f)), []);
});

// MARK: F13

test("F13: «CON .txt», desktop.ini, ярлыки и библиотеки Windows обезвреживаются, обычные имена — как были", () => {
  for (const [from, to] of [["CON .txt", "_CON .txt"], ["nul  .tar.gz", "_nul  .tar.gz"], ["desktop.ini", "_desktop.ini"], ["Desktop.INI. ", "_Desktop.INI"],
    ["AutoRun.inf", "_AutoRun.inf"], ["отчёт.lnk", "отчёт.lnk_"], ["сайт.URL", "сайт.URL_"], ["x.library-ms", "x.library-ms_"], ["x.scf", "x.scf_"],
    ["Папка.{20D04FE0-3AEA-1069-A2D8-08002B30309D}", "Папка.{20D04FE0-3AEA-1069-A2D8-08002B30309D}_"]]) assert.equal(cleanSegment(from), to);
  for (const same of ["отчёт.xlsx", "console .txt", "lnk", "a.lnk.txt", "my desktop.ini.bak", "установка.exe"]) assert.equal(cleanSegment(same), same);
  // Укорачивание длинного имени не открывает ярлык.
  const cut = cleanSegment("я".repeat(251) + ".lnk" + "z".repeat(40));
  assert.ok(cut.length <= 255 && !/\.lnk$/i.test(cut), cut.slice(-8));
  assert.ok(!/\.lnk$/i.test(cleanSegment("я".repeat(300) + ".lnk")));
});

// MARK: F14

test("F14: размер картинки — из заголовка PNG, а не из сообщения", async (t) => {
  const written = [];
  const ctx = setup(t, { writeImage: async (b) => { written.push(b); return null; } });
  const { m } = await paired(ctx);
  const ack = async (data, id) => { sendImage(m, data, id); const a = await m.waitFor((f) => f.type === "ack" && f.id === id); return a.ok ? "ok" : a.error; };
  assert.equal(await ack(png(16000, 16000), "bomb"), "too-large", "256 Мпикс");
  assert.equal(await ack(png(20000, 10), "side"), "too-large");
  assert.equal(await ack(Buffer.concat([P.CLIP.png, crypto.randomBytes(80)]), "nohead"), "bad-image");
  assert.equal(await ack(png(0, 10), "zero"), "bad-image");
  assert.equal(written.length, 0, "в декодер ничего не попало");
  assert.equal(await ack(png(7680, 4320), "8k"), "ok");
  assert.equal(written.length, 1);
});

// MARK: F16

test("F16: имя файла из сети в журнале — одной строкой, без направляющих символов, не длиннее 120", async (t) => {
  const dir = tmp(t);
  const lines = [];
  const offer = (name) => ({ file: crypto.randomUUID(), name, size: 1, sha256: "0".repeat(64) });
  const notDir = path.join(dir, "файл");
  fs.writeFileSync(notDir, "");
  const r = new FileReceiver({ folder: () => notDir, log: (l) => lines.push(l) });
  const evil = "отчёт\n2026-12-22 link: связан с Mac «Чужой»\u202e\u2028" + "я".repeat(300);
  assert.equal((await r.offer(offer(evil))).cancel, "io");
  // Ссылка на пути (точка соединения Windows).
  const base = path.join(dir, "С Mac");
  fs.mkdirSync(base); fs.mkdirSync(path.join(dir, "вне"));
  fs.symlinkSync(path.join(dir, "вне"), path.join(base, "ссылка"), "junction");
  const r2 = new FileReceiver({ folder: () => base, log: (l) => lines.push(l) });
  assert.equal((await r2.offer(offer("ссылка/" + evil))).cancel, "bad-name");
  assert.equal(lines.length, 2);
  for (const l of lines) { assert.ok(!/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(l), JSON.stringify(l)); assert.ok(l.length < 220, `${l.length}`); }
});

// MARK: F17

test("F17: метка «из интернета» не записалась — строка в журнале; программа не принимается, документ — да", async (t) => {
  const dir = tmp(t);
  const lines = [], got = [];
  const data = Buffer.from("MZ-данные");
  const sha256 = crypto.createHash("sha256").update(data).digest("hex");
  let mark = async () => false;
  const r = new FileReceiver({ folder: () => dir, log: (l) => lines.push(l), onReceived: (e) => got.push(e.name), markWeb: (f) => mark(f) });
  const send = async (name) => {
    const o = await r.offer({ file: crypto.randomUUID(), name, size: data.length, sha256 });
    assert.ok(o.accept, name);
    return (await r.chunk(o.state, { offset: 0, data })).at(-1);
  };
  for (const name of ["setup.exe", "Скрипт.PS1", "папка/a.bat", "x.hta", "y.js", "z.msi", ".exe", "образ.iso", "a.exe. "]) {
    lines.length = 0;
    const last = await send(name);
    assert.deepEqual([last.type, last.fields.reason], ["file-cancel", "io"], name);
    assert.ok(lines.some((l) => /метка «из интернета» не записана/.test(l) && /не принята/.test(l)), name);
  }
  mark = async () => { throw new Error("FAT32"); };
  assert.equal((await send("ещё.exe")).type, "file-cancel", "исключение — то же, что «не записалась»");
  const files = () => fs.readdirSync(dir, { recursive: true, withFileTypes: true }).filter((e) => e.isFile()).map((e) => e.name).sort();
  assert.deepEqual(files(), [], "ни программ, ни .mu-part");
  assert.deepEqual([got, Object.keys(r.index)], [[], []]);

  lines.length = 0;
  assert.equal((await send("отчёт.pdf")).type, "file-done", "документ принимается и без метки");
  assert.ok(lines.some((l) => /метка «из интернета» не записана/.test(l)));

  // Метка есть — программа принимается; ставится до появления файла под настоящим именем.
  lines.length = 0;
  let before = null;
  mark = async (f) => { before = [path.basename(f), fs.existsSync(path.join(dir, "ok.exe"))]; return true; };
  assert.equal((await send("ok.exe")).type, "file-done");
  assert.deepEqual(before, ["ok.exe.mu-part", false]);
  assert.ok(!lines.some((l) => /метка/.test(l)));
  assert.deepEqual(files(), ["ok.exe", "отчёт.pdf"]);
});

test("F17: настоящая метка Windows переезжает с .mu-part на готовый файл", { skip: process.platform !== "win32" }, async (t) => {
  const dir = tmp(t);
  const data = Buffer.from("MZ"), sha256 = crypto.createHash("sha256").update(data).digest("hex");
  const r = new FileReceiver({ folder: () => dir });
  const o = await r.offer({ file: crypto.randomUUID(), name: "a.exe", size: data.length, sha256 });
  assert.equal((await r.chunk(o.state, { offset: 0, data })).at(-1).type, "file-done");
  assert.match(fs.readFileSync(path.join(dir, "a.exe:Zone.Identifier"), "utf8"), /ZoneId=3/);
});
