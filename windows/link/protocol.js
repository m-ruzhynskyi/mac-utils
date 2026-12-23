"use strict";
// MU Link: общие для версий 1 и 2 константы, ключи, кадры (версия 2 — session2.js, cpace.js, aead.js) — сторона ПК. Описание: docs/mu-link-protocol.md (одинаковый файл в ветках Mac и Windows),
// общие векторы: Tests/Fixtures/mu-link/vectors.json. Строки подписи и кодирование совпадают с Sources/MULink байт в байт.
const crypto = require("crypto");

// 2 — защищённый сеанс; 1 — наследие для Mac, которые ещё не обновились.
const VERSION = 1, VERSION_2 = 2;
// Новый ПК отвечает по v1: конец подписанного nonce — «я умею v2» (как в TLS 1.3, RFC 8446 §4.1.3). Новый Mac рвёт связь.
const DOWNGRADE_MARK = Buffer.from("MUL2DNGR");
const PORT = 47130;
const PATH = "/mu-link";
const MAX_FRAME = 1 << 20;
const CLOSE = { normal: 1000, protocol: 4400, auth: 4401, pairing: 4403, timeout: 4408, replaced: 4409, upgrade: 4426 };
// Что умеет ПК версии 1 (§6): блокировка и картинка в буфер (§6.2).
// §6.8: перезагрузка, выключение и сон по команде человека с Mac — "power-ctl" (не "shutdown": так ранние беты объявляли
// удалённое автовыключение, Mac эту строку не читает). Объявляется и когда «Питание с Mac» выключено: Mac получит `ack`
// `disabled` и скажет, где включить.
// pc-files (§7.2, §7.3): "files-drop" — папка под курсором (`file-target`), "files-out" — ПК шлёт файлы Mac.
const CAPS = ["lock", "clip-image", "files", "clip-text", "open-url", "session", "load", "wol", "power-ctl", "files-drop", "files-out"];
// Только в сеансе v2 (В2.8): Mac может сменить ключ пары без пересвязывания.
const CAPS_V2 = [...CAPS, "key-update"];
// Что умеет Mac (его hello, §7.3): "files-in" — принимает файлы с ПК. Без него ПК файлы не шлёт.
const MAC_CAPS = { filesIn: "files-in" };
// Этап «Сервер» (§6.6): добавочные поля status — session (сеанс Windows), load (нагрузка), update (скачанное обновление).
// Этап ④ (§6.7): wol — MAC-адрес и адрес ПК в его сети, чтобы Mac из той же сети мог разбудить ПК.
const SERVER_STATUS_FIELDS = ["session", "load", "update", "wol"];
// Картинка в буфер ПК (§6.2).
const CLIP = { maxBytes: 32 * 1024 * 1024, maxSide: 16384, maxTextBytes: 512 * 1024, png: Buffer.from("89504e470d0a1a0a", "hex") };
// Двоичный кадр (§7): «ML», версия 1, вид (1 — файл, 2 — кусок картинки буфера), UUID (16 байт), смещение uint64 BE, данные.
const CHUNK = { header: 28, maxData: 256 * 1024, kindFile: 1, kindClip: 2 };

/** Разбор двоичного кадра; null — не наш (подпись, версия, вид, длина). */
function decodeChunk(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < CHUNK.header || buf.length - CHUNK.header > CHUNK.maxData) return null;
  if (buf[0] !== 0x4d || buf[1] !== 0x4c || buf[2] !== 1 || (buf[3] !== CHUNK.kindFile && buf[3] !== CHUNK.kindClip)) return null;
  const hex = buf.subarray(4, 20).toString("hex");
  const transfer = `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
  return { kind: buf[3], transfer, offset: Number(buf.readBigUInt64BE(20)), data: buf.subarray(CHUNK.header) };
}

/** Двоичный кадр (двойник Mac в тестах). */
function encodeChunk(kind, transfer, offset, data) {
  const head = Buffer.alloc(CHUNK.header);
  head[0] = 0x4d; head[1] = 0x4c; head[2] = 1; head[3] = kind;
  Buffer.from(transfer.replace(/-/g, ""), "hex").copy(head, 4);
  head.writeBigUInt64BE(BigInt(offset), 20);
  return Buffer.concat([head, Buffer.from(data)]);
}
const SILENCE_MS = 15000;
// Вход (от TCP до ready) — не дольше 3 с (аудит F4): Mac шлёт pair/auth сразу после hello ПК, код введён до подключения.
const HANDSHAKE_MS = 3000;
// Сопряжение v2 (CPace) — до 5 с от TCP.
const PAIRING_MS = 5000;

// MARK: base64url (строго, как ShareIdentity и relay/src/auth.js)

const B64U = /^[A-Za-z0-9_-]*$/;
function b64u(buf) { return Buffer.from(buf).toString("base64url"); }
/** Строго: только алфавит base64url, без `=`, длина не 4k+1, канонические хвостовые биты. null — не подходит. */
function fromB64u(text) {
  if (typeof text !== "string" || !text || !B64U.test(text) || text.length % 4 === 1) return null;
  const buf = Buffer.from(text, "base64url");
  return b64u(buf) === text ? buf : null;
}

// MARK: ключи и подписи (Ed25519)

const PKCS8_ED25519 = Buffer.from("302e020100300506032b657004220420", "hex");
function privateKeyFromSeed(seed) {
  return crypto.createPrivateKey({ key: Buffer.concat([PKCS8_ED25519, Buffer.from(seed)]), format: "der", type: "pkcs8" });
}
function publicKeyOf(privateKey) { return crypto.createPublicKey(privateKey).export({ format: "jwk" }).x; }

/** Подпись устройства: ключ — `crypto.KeyObject`, строка — UTF-8. */
function sign(privateKey, message) { return b64u(crypto.sign(null, Buffer.from(message, "utf8"), privateKey)); }

/** Проверка подписи Ed25519; любая ошибка — false. */
function verify(pub, sig, message) {
  try {
    const p = fromB64u(pub), s = fromB64u(sig);
    if (!p || p.length !== 32 || !s || s.length !== 64) return false;
    const key = crypto.createPublicKey({ key: { kty: "OKP", crv: "Ed25519", x: pub }, format: "jwk" });
    return crypto.verify(null, Buffer.from(message, "utf8"), key, s);
  } catch (_) {
    return false;
  }
}

/** Подпись Ed25519 над байтами (v2): pub — base64url, sig — Buffer. Любая ошибка — false. */
function verifyBytes(pub, sig, message) {
  try {
    if (fromB64u(pub)?.length !== 32 || sig?.length !== 64) return false;
    return crypto.verify(null, message, crypto.createPublicKey({ key: { kty: "OKP", crv: "Ed25519", x: pub }, format: "jwk" }), sig);
  } catch (_) { return false; }
}
/** Поле base64url ровно из n байт; null — не подходит. */
function bytes(text, n) { const b = fromB64u(text); return b && b.length === n ? b : null; }

/** `mu-link/1\n<kind>\n<macPub>\n<pcPub>\n<clientNonce>\n<serverNonce>`; kind: server | client | pair-mac | pair-pc. */
function message(kind, macPub, pcPub, clientNonce, serverNonce) {
  return `mu-link/1\n${kind}\n${macPub}\n${pcPub}\n${clientNonce}\n${serverNonce}`;
}

/** Доказательство кода: HMAC-SHA256 строки ключом «6 цифр кода» (UTF-8). */
function proof(code, msg) { return b64u(crypto.createHmac("sha256", Buffer.from(String(code), "utf8")).update(msg, "utf8").digest()); }
function proofMatches(given, code, msg) {
  const a = fromB64u(given);
  if (!a || a.length !== 32) return false;
  return crypto.timingSafeEqual(a, Buffer.from(proof(code, msg), "base64url"));
}

function newNonce() { return b64u(crypto.randomBytes(32)); }
/** Nonce ответа v1 от ПК, который умеет v2. */
function newMarkedNonce() { return b64u(Buffer.concat([crypto.randomBytes(24), DOWNGRADE_MARK])); }
function newCode() { return String(crypto.randomInt(0, 1000000)).padStart(6, "0"); }
function newId() { return crypto.randomBytes(8).toString("hex"); }

/** Отпечаток `a1b2-c3d4-e5f6-0718`: первые 8 байт SHA-256 ключа. */
function fingerprint(pub) {
  const raw = fromB64u(pub);
  if (!raw || raw.length !== 32) return null;
  const hex = crypto.createHash("sha256").update(raw).digest("hex").slice(0, 16);
  return hex.match(/.{4}/g).join("-");
}

// MARK: кадры

/** Разбор текстового кадра. Бросает Error с понятным текстом; незнакомый type — не ошибка (вызывающий его пропускает). */
function decode(text) {
  if (typeof text !== "string" || Buffer.byteLength(text) > MAX_FRAME) throw new Error("слишком большой кадр");
  let o;
  try { o = JSON.parse(text); } catch (_) { throw new Error("не JSON"); }
  if (!o || typeof o !== "object" || Array.isArray(o)) throw new Error("не JSON-объект");
  if (typeof o.type !== "string" || !o.type) throw new Error("нет type");
  if (!Number.isInteger(o.v)) throw new Error("нет v");
  if (o.type === "hello" && (typeof o.pub !== "string" || typeof o.nonce !== "string" || typeof o.role !== "string")) throw new Error("hello: нет pub, nonce или role");
  if ((o.type === "auth") && typeof o.sig !== "string") throw new Error("auth: нет sig");
  if (o.type === "pair" && (typeof o.proof !== "string" || typeof o.sig !== "string")) throw new Error("pair: нет proof или sig");
  if (o.type === "paired" && typeof o.proof !== "string") throw new Error("paired: нет proof");
  o.id = typeof o.id === "string" ? o.id.slice(0, 64) : "";
  return o;
}

function encode(type, fields = {}, id = newId(), v = VERSION) {
  return JSON.stringify({ v, type, id, ...fields });
}

// MARK: адреса Tailscale

/** 100.64.0.0/10 (в том числе `::ffff:100.x` — IPv4 в IPv6-сокете) или fd7a:115c:a1e0::/48. */
function isTailscale(address) {
  if (typeof address !== "string") return false;
  let a = address.toLowerCase();
  if (a.startsWith("::ffff:")) a = a.slice(7);
  if (a.startsWith("fd7a:115c:a1e0:")) return true;
  const p = a.split(".");
  if (p.length !== 4 || p.some((x) => !/^\d{1,3}$/.test(x))) return false;
  const [x, y] = p.map(Number);
  return x === 100 && y >= 64 && y <= 127;
}

/**
 * Адреса Tailscale этого ПК из `os.networkInterfaces()` (без «внутренних»). Только адаптер Tailscale (аудит F7):
 * 100.64.0.0/10 — общий диапазон CGNAT, его же раздают операторы. Адаптер — по имени («Tailscale») или по адресу
 * fd7a:115c:a1e0::/48 на нём же (адаптер переименован).
 */
function tailscaleAddresses(interfaces) {
  const out = [];
  for (const [name, all] of Object.entries(interfaces || {})) {
    const list = (all || []).filter((i) => !i.internal && isTailscale(i.address));
    if (!/^tailscale/i.test(name) && !list.some((i) => i.address.toLowerCase().startsWith("fd7a:115c:a1e0:"))) continue;
    for (const i of list) out.push(i.address);
  }
  return [...new Set(out)].sort();
}

module.exports = {
  VERSION, VERSION_2, DOWNGRADE_MARK, CAPS_V2, PAIRING_MS, verifyBytes, bytes, newMarkedNonce, PORT, PATH, MAX_FRAME, CLOSE, CAPS, MAC_CAPS, CLIP, CHUNK, decodeChunk, encodeChunk, SILENCE_MS, HANDSHAKE_MS,
  b64u, fromB64u, privateKeyFromSeed, publicKeyOf, sign, verify, message, proof, proofMatches,
  newNonce, newCode, newId, fingerprint, decode, encode, isTailscale, tailscaleAddresses, SERVER_STATUS_FIELDS,
};
