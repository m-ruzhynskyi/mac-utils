// Генератор общих векторов MU Link: node Tests/Fixtures/mu-link/gen-vectors.cjs > Tests/Fixtures/mu-link/vectors.json. Ключи — только для тестов.
const crypto = require("crypto");
const b64u = (b) => Buffer.from(b).toString("base64url");
const seed = (label) => crypto.createHash("sha256").update(label).digest();
const PKCS8 = Buffer.from("302e020100300506032b657004220420", "hex");
function keyPair(s) {
  const priv = crypto.createPrivateKey({ key: Buffer.concat([PKCS8, s]), format: "der", type: "pkcs8" });
  const pub = crypto.createPublicKey(priv).export({ format: "jwk" }).x;
  return { priv, pub };
}
const mac = keyPair(seed("mu-link test mac")), pc = keyPair(seed("mu-link test pc"));
const clientNonce = b64u(seed("mu-link test client nonce")), serverNonce = b64u(seed("mu-link test server nonce"));
const code = "042917";
const fields = `${mac.pub}\n${pc.pub}\n${clientNonce}\n${serverNonce}`;
const msg = (kind) => `mu-link/1\n${kind}\n${fields}`;
const sign = (k, m) => b64u(crypto.sign(null, Buffer.from(m), k.priv));
const hmac = (m) => b64u(crypto.createHmac("sha256", Buffer.from(code)).update(m).digest());
const out = {
  comment: "MU Link v1: общие тестовые векторы Mac и Windows. Ключи только для тестов. Описание — docs/mu-link-protocol.md.",
  macSeed: b64u(seed("mu-link test mac")), macPub: mac.pub,
  pcSeed: b64u(seed("mu-link test pc")), pcPub: pc.pub,
  clientNonce, serverNonce, code,
  serverMessage: msg("server"), clientMessage: msg("client"),
  serverSig: sign(pc, msg("server")), clientSig: sign(mac, msg("client")),
  pairMacMessage: msg("pair-mac"), pairPcMessage: msg("pair-pc"),
  pairMacProof: hmac(msg("pair-mac")), pairPcProof: hmac(msg("pair-pc")),
  // Двоичный кадр §7 (вид 2 — кусок картинки буфера): заголовок 28 байт + данные.
  chunk: (() => {
    const transfer = "3f2504e0-4f89-11d3-9a0c-0305e82c3301", offset = 262144, payload = Buffer.from("89504e47", "hex");
    const head = Buffer.alloc(28);
    head[0] = 0x4d; head[1] = 0x4c; head[2] = 1; head[3] = 2;
    Buffer.from(transfer.replace(/-/g, ""), "hex").copy(head, 4);
    head.writeBigUInt64BE(BigInt(offset), 20);
    return { transfer, offset, payloadHex: payload.toString("hex"), frameHex: Buffer.concat([head, payload]).toString("hex") };
  })(),
  frames: {
    helloMac: { v: 1, type: "hello", id: "h1", role: "mac", app: "Mac Utils", version: "1.0.0", caps: [], pub: mac.pub, nonce: clientNonce },
    helloPc: { v: 1, type: "hello", id: "h2", role: "pc", app: "Mac Utils Share", version: "1.3.0", caps: ["lock", "clip-image"], pub: pc.pub, nonce: serverNonce, sig: sign(pc, msg("server")) },
    pair: { v: 1, type: "pair", id: "p1", proof: hmac(msg("pair-mac")), sig: sign(mac, msg("client")), name: "MacBook Air" },
    paired: { v: 1, type: "paired", id: "p2", proof: hmac(msg("pair-pc")) },
    auth: { v: 1, type: "auth", id: "a1", sig: sign(mac, msg("client")), name: "MacBook Air" },
    ready: { v: 1, type: "ready", id: "r1", name: "Рабочий ПК" },
    ping: { v: 1, type: "ping", id: "k7", t: 1763900000000 },
    pong: { v: 1, type: "pong", id: "k7", t: 1763900000000 },
    status: { v: 1, type: "status", id: "s1", name: "Рабочий ПК", os: "Windows 10.0.26100", uptime: 11520, app: "Mac Utils Share", version: "1.3.0",
      power: { source: "unknown", percent: null, minutesLeft: null } },
    // §6.3: ДБЖ на батарее (только чтение); поля после первых трёх добавлены позже (старый Share их не шлёт). Поля выключения
    // (shutdownBy, shutdownInSec, shuttingDown) и команда shutdown удалены — Share ПК не выключает.
    statusPower: { v: 1, type: "status", id: "s2", name: "Рабочий ПК", os: "Windows 10.0.26100", uptime: 11640, app: "Mac Utils Share", version: "1.3.0",
      power: { source: "battery", percent: null, minutesLeft: null, via: "nut", onBatterySec: 105, low: false } },
    error: { v: 1, type: "error", id: "e1", code: "bad-code", message: "Неверный код", attemptsLeft: 3 },
    burned: { v: 1, type: "error", id: "e2", code: "code-burned", message: "Код сгорел — откройте «Связать с Mac» заново", attemptsLeft: 0 },
    lock: { v: 1, type: "lock", id: "c1" },
    ack: { v: 1, type: "ack", id: "c1", ok: true },
    ackFailed: { v: 1, type: "ack", id: "c2", ok: false, error: "unsupported" },
    unpair: { v: 1, type: "unpair", id: "u1" },
    clipImage: { v: 1, type: "clip-image", id: "c3", transfer: "3f2504e0-4f89-11d3-9a0c-0305e82c3301", size: 1234, sha256: "ab".repeat(32), width: 1920, height: 1080 },
    future: { v: 2, type: "clipboard", id: "f1", items: [{ kind: "text", text: "привет" }], extra: { nested: true } },
  },
};
addFiles(out);
addClip(out);
addLinks(out);
addServer(out);
addWol(out);
addPower(out);
addFiles2(out);
process.stdout.write(JSON.stringify(out, null, 2) + "\n");

// MOON-4: файлы Mac → ПК (§7). Своя функция — см. .audit/mu-link-protocol-plan.md.
function addFiles(o) {
  const file = "6ba7b810-9dad-11d1-80b4-00c04fd430c8", batch = "6ba7b811-9dad-11d1-80b4-00c04fd430c8";
  const sha = crypto.createHash("sha256").update(Buffer.from("привет, ПК\n")).digest("hex");
  // ПК с приёмом файлов объявляет "files" (добавочно к чужим caps — строку helloPc не трогаем).
  o.frames.helloPc.caps.push("files");
  Object.assign(o.frames, {
    fileOffer: { v: 1, type: "file-offer", id: "f2", file, name: "Отчёты/март.xlsx", size: 19, sha256: sha, batch, batchSize: 19 },
    fileAccept: { v: 1, type: "file-accept", id: "f3", file, offset: 0, name: "Отчёты/март.xlsx" },
    fileAck: { v: 1, type: "file-ack", id: "f4", file, offset: 19 },
    fileDone: { v: 1, type: "file-done", id: "f5", file, name: "Отчёты/март (2).xlsx" },
    fileCancel: { v: 1, type: "file-cancel", id: "f6", file, reason: "no-space" },
    // Отмена без связи — после переподключения, по ключу недокачанного (§7.2).
    fileCancelKey: { v: 1, type: "file-cancel", id: "f7", file, reason: "cancelled", sha256: sha, size: 19 },
  });
  // Двоичный кадр §7, вид 1 — кусок файла.
  const payload = Buffer.from("привет, ПК\n"), offset = 0;
  const head = Buffer.alloc(28);
  head[0] = 0x4d; head[1] = 0x4c; head[2] = 1; head[3] = 1;
  Buffer.from(file.replace(/-/g, ""), "hex").copy(head, 4);
  head.writeBigUInt64BE(BigInt(offset), 20);
  o.chunkFile = { transfer: file, offset, payloadHex: payload.toString("hex"), frameHex: Buffer.concat([head, payload]).toString("hex"), sha256: sha };
}

// MOON-1: общий буфер Mac ↔ ПК (§6.4). Своя функция — см. .audit/mu-link-protocol-plan.md.
function addClip(o) {
  o.frames.helloPc.caps.push("clip-text");
  Object.assign(o.frames, {
    clipSync: { v: 1, type: "clip-sync", id: "b1", on: true, secrets: false },
    clipText: { v: 1, type: "clip-text", id: "b2", text: "SELECT * FROM orders;\nпривет 👋" },
    clipTextBusy: { v: 1, type: "ack", id: "b2", ok: false, error: "clipboard-busy" },
  });
}

// MOON-5: ссылки Mac → ПК (§6.5). Своя функция — см. .audit/mu-link-protocol-plan.md.
function addLinks(o) {
  o.frames.helloPc.caps.push("open-url");
  Object.assign(o.frames, {
    openUrl: { v: 1, type: "open-url", id: "l1", url: "https://example.com/orders/224?tab=files#diff" },
    openUrlBad: { v: 1, type: "ack", id: "l2", ok: false, error: "bad-url" },
  });
}

// Этап «Сервер» (§6.6): ПК как сервер 24/7 — сеанс Windows, нагрузка, скачанное обновление в `status`. Поля добавочные:
// status и statusPower (без них) остаются — старый Share их не шлёт, Mac без поддержки их пропускает.
// helloPc не меняется (его caps сверяет двойник ПК на Mac): ПК со «Сервером» — отдельный кадр helloPcServer.
function addServer(o) {
  Object.assign(o.frames, {
    helloPcServer: { ...o.frames.helloPc, caps: [...o.frames.helloPc.caps, "session", "load"] },
    statusServer: { v: 1, type: "status", id: "s3", name: "Рабочий ПК", os: "Windows 10.0.26100", uptime: 93784, app: "Mac Utils Share", version: "1.3.0",
      power: { source: "ac", percent: null, minutesLeft: null },
      session: { kind: "rdp", state: "active", client: "MACBOOKAIR", fromLinkedMac: true, clipboardViaRdp: true, idleSec: 4 },
      load: { cpu: 7, mem: 41, diskFreeGB: 212, uptime: 93784 },
      update: { pending: "1.3.40", when: "night" } },
    statusServerAway: { v: 1, type: "status", id: "s4", name: "Рабочий ПК", os: "Windows 10.0.26100", uptime: 93800, app: "Mac Utils Share", version: "1.3.0",
      power: { source: "ac", percent: null, minutesLeft: null },
      session: { kind: "rdp", state: "disconnected", client: "MACBOOKAIR", fromLinkedMac: true, clipboardViaRdp: false, idleSec: null },
      load: { cpu: null, mem: 38, diskFreeGB: 212, uptime: 93800 },
      update: { pending: null, when: "night" } },
  });
}

// Этап ④ (§6.7): «Разбудить ПК» — MAC-адрес и адрес ПК в его сети в `status.wol`. Поле добавочное: прежние кадры
// не меняются, ПК с «Разбудить» — отдельные helloPcWol и statusWol.
function addWol(o) {
  Object.assign(o.frames, {
    helloPcWol: { ...o.frames.helloPcServer, caps: [...o.frames.helloPcServer.caps, "wol"] },
    statusWol: { v: 1, type: "status", id: "s5", name: "Рабочий ПК", os: "Windows 10.0.26100", uptime: 120, app: "MU Station", version: "1.5.0",
      power: { source: "ac", percent: null, minutesLeft: null },
      wol: { mac: "0A:1B:2C:3D:4E:5F", ip: "192.168.1.20", prefix: 24 } },
  });
}

// §6.8: перезагрузка, выключение и сон ПК по команде человека с Mac. ПК объявляет "power-ctl" (не "shutdown" ранних бет):
// прежние кадры не меняются, ПК с этой функцией — отдельный helloPcPower. `shutdown` теперь снова команда — с `force`.
function addPower(o) {
  Object.assign(o.frames, {
    helloPcPower: { ...o.frames.helloPcWol, caps: [...o.frames.helloPcWol.caps, "power-ctl"] },
    restart: { v: 1, type: "restart", id: "c5", force: false },
    shutdown: { v: 1, type: "shutdown", id: "c6", force: false },
    shutdownForce: { v: 1, type: "shutdown", id: "c7", force: true },
    sleep: { v: 1, type: "sleep", id: "c8" },
    ackDisabled: { v: 1, type: "ack", id: "c5", ok: false, error: "disabled" },
    ackWinError: { v: 1, type: "ack", id: "c6", ok: false, error: "win-5" },
  });
}

// pc-files (§7.2 «папка под курсором», §7.3 файлы ПК → Mac). Поля и типы добавочные: прежние кадры не меняются.
// ПК с этими функциями — helloPcFiles2, Mac с приёмом — helloMacFiles. Кусок ПК → Mac — тот же chunkFile (вид 1).
function addFiles2(o) {
  const file = "6ba7b812-9dad-11d1-80b4-00c04fd430c8", batch = "6ba7b813-9dad-11d1-80b4-00c04fd430c8";
  const drag = "6ba7b814-9dad-11d1-80b4-00c04fd430c8";
  const sha = crypto.createHash("sha256").update(Buffer.from("привет, Mac\n")).digest("hex");
  Object.assign(o.frames, {
    helloPcFiles2: { ...o.frames.helloPcPower, caps: [...o.frames.helloPcPower.caps, "files-drop", "files-out"] },
    helloMacFiles: { ...o.frames.helloMac, caps: ["files-in"] },
    fileTarget: { v: 1, type: "file-target", id: "t1", at: "cursor", drag },
    fileTargetBatch: { v: 1, type: "file-target", id: "t2", at: "cursor", drag, batch },
    fileTargetReply: { v: 1, type: "file-target", id: "t2", kind: "folder", folder: "Отчёты" },
    fileAcceptFolder: { v: 1, type: "file-accept", id: "t3", file: o.frames.fileOffer.file, offset: 0, name: "март.xlsx", kind: "folder", folder: "Отчёты" },
    fileOfferToMac: { v: 1, type: "file-offer", id: "t4", file, name: "Смета/v3.pdf", size: 18, sha256: sha, batch, batchSize: 18 },
    fileAcceptOnMac: { v: 1, type: "file-accept", id: "t5", file, offset: 0, name: "Смета/v3.pdf" },
    fileCancelDisabled: { v: 1, type: "file-cancel", id: "t6", file, reason: "disabled" },
    fileCancelOnMac: { v: 1, type: "file-cancel", id: "t7", file, reason: "cancelled", sha256: sha, size: 18 },
  });
}
