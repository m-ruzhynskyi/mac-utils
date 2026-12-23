"use strict";
// MU Link v2: журнал рукопожатия, вывод ключей и защищённые записи (docs/mu-link-protocol.md, «Версия 2»). Без сети и без
// состояния сервера: сервер (server.js) и двойник Mac в тестах берут отсюда одно и то же, векторы — vectors-v2.json.
const crypto = require("crypto");
const aead = require("./aead");
const cpace = require("./cpace");
const P = require("./protocol");

const ZERO = Buffer.from([0]);
const A = (s) => Buffer.from(s, "ascii");
const hmac = (key, data) => crypto.createHmac("sha256", key).update(data).digest();
/** Сравнение за постоянное время; длины другие или не Buffer — false. */
const same = (a, b) => Buffer.isBuffer(a) && Buffer.isBuffer(b) && a.length === b.length && crypto.timingSafeEqual(a, b);
const expand = (prk, label, th, len) => {
  // Длины до 32 байт — один блок HKDF-Expand (RFC 5869 §2.3): T(1) = HMAC(PRK, info ‖ 01).
  return hmac(prk, Buffer.concat([A(label), ZERO, th, Buffer.from([1])])).subarray(0, len);
};

// MARK: X25519

const PKCS8_X25519 = Buffer.from("302e020100300506032b656e04220420", "hex");
/** Одноразовая пара; seed — только для тестов с векторами. */
function newKx(seed = null) {
  const privateKey = seed ? crypto.createPrivateKey({ key: Buffer.concat([PKCS8_X25519, seed]), format: "der", type: "pkcs8" })
    : crypto.generateKeyPairSync("x25519").privateKey;
  return { privateKey, publicKey: Buffer.from(crypto.createPublicKey(privateKey).export({ format: "jwk" }).x, "base64url") };
}
/** Общий секрет; null — точка малого порядка (секрет из нулей). */
function dh(privateKey, peer) {
  try {
    const publicKey = crypto.createPublicKey({ key: { kty: "OKP", crv: "X25519", x: P.b64u(peer) }, format: "jwk" });
    const out = crypto.diffieHellman({ privateKey, publicKey });
    return out.length === 32 && out.some((b) => b !== 0) ? out : null;
  } catch (_) { return null; }
}

// MARK: рукопожатие

class Handshake {
  constructor() { this.hash = crypto.createHash("sha256").update("mu-link/2 transcript\0"); this.th = null; this.prk = null; }

  /** Добавить сообщение в журнал — точные байты JSON с провода; возвращает (и помнит) TH. */
  add(bytes) {
    const b = Buffer.from(bytes);
    const len = Buffer.alloc(4);
    len.writeUInt32BE(b.length);
    this.hash.update(len).update(b);
    this.th = this.hash.copy().digest();
    return this.th;
  }

  /** После обоих hello: PRK и ключи fin. */
  begin(secret) {
    this.prk = hmac(A("mu-link/2 hs"), secret);
    secret.fill(0);
    this.fin = { pc: expand(this.prk, "mu-link/2 fin pc", this.th, 32), mac: expand(this.prk, "mu-link/2 fin mac", this.th, 32) };
  }

  /** Ключи фазы («hs» | «ap») над текущим TH: по направлениям. */
  keys(phase) {
    const dir = (d) => ({ key: expand(this.prk, `mu-link/2 ${phase} key ${d}`, this.th, 32), iv: expand(this.prk, `mu-link/2 ${phase} iv ${d}`, this.th, 12) });
    return { m2p: dir("mac>pc"), p2m: dir("pc>mac") };
  }

  /** Канал стороны: role "pc" шлёт p2m, "mac" — m2p. */
  channel(phase, role) {
    const k = this.keys(phase);
    return role === "pc" ? new Channel(k.p2m, k.m2p) : new Channel(k.m2p, k.p2m);
  }

  finMac(who, th, sig) { return hmac(this.fin[who], Buffer.concat([th, sig])); }

  /** Ключи ap выведены — общий секрет и ключи fin больше не нужны. */
  wipe() { this.prk?.fill(0); this.fin?.pc.fill(0); this.fin?.mac.fill(0); this.prk = this.fin = null; }
}

/** Байты под подпись: метка ‖ 00 ‖ TH. */
const signed = (label, th) => Buffer.concat([A(label), ZERO, th]);
const LABEL = { pc: "mu-link/2 pc-auth", mac: "mu-link/2 mac-auth", keyUpdate: "mu-link/2 key-update" };
const keyUpdateMessage = (th, oldPub, newPub) => Buffer.concat([A(LABEL.keyUpdate), ZERO, th, oldPub, newPub]);

// MARK: CPace внутри канала

/** Генератор пары: код, личности обеих сторон, sid = TH_pc. */
function pakeGenerator(code, macPub, pcPub, sid) { return cpace.calculateGenerator(A(code), cpace.lvCat(A("mu-link/2 pair"), macPub, pcPub), sid); }
/** Ключи подтверждения из ISK над TH_a. */
function pakeKeys(sid, K, Ya, Yb, thA) {
  const prk = hmac(A("mu-link/2 pake"), cpace.isk(sid, K, Ya, A("mac"), Yb, A("pc")));
  return { pc: expand(prk, "mu-link/2 pake pc", thA, 32), mac: expand(prk, "mu-link/2 pake mac", thA, 32) };
}
const tagPc = (keys, thA, Yb) => hmac(keys.pc, Buffer.concat([thA, Yb]));
const tagMac = (keys, thB) => hmac(keys.mac, thB);

// MARK: защищённая запись

const RECORD = { header: 12, overhead: 12 + aead.TAG, text: 1, chunk: 2, maxSeq: 2 ** 32,
  max: { 1: P.MAX_FRAME, 2: P.CHUNK.header + P.CHUNK.maxData } };

function nonceOf(iv, header) {
  const n = Buffer.from(iv);
  for (let i = 0; i < 8; i++) n[4 + i] ^= header[4 + i];
  return n;
}

class Channel {
  constructor(send, recv) { this.sendKey = send; this.recvKey = recv; this.sendSeq = 0; this.recvSeq = 0; }

  get exhausted() { return this.sendSeq >= RECORD.maxSeq || this.recvSeq >= RECORD.maxSeq; }

  seal(kind, plain) {
    if (this.sendSeq >= RECORD.maxSeq) throw new Error("счётчик записей исчерпан");
    const head = Buffer.alloc(RECORD.header);
    head[0] = 0x4d; head[1] = 0x4c; head[2] = 2; head[3] = kind;
    head.writeBigUInt64BE(BigInt(this.sendSeq), 4);
    this.sendSeq += 1;
    return Buffer.concat([head, aead.seal(this.sendKey.key, nonceOf(this.sendKey.iv, head), head, plain)]);
  }

  /** { kind, data }; null — запись не наша, не по порядку, испорчена или больше предела: соединение закрыть. */
  open(buf) {
    if (buf.length < RECORD.overhead || buf[0] !== 0x4d || buf[1] !== 0x4c || buf[2] !== 2) return null;
    const kind = buf[3], max = RECORD.max[kind];
    if (!max || buf.length - RECORD.overhead > max || this.recvSeq >= RECORD.maxSeq) return null;
    if (buf.readBigUInt64BE(4) !== BigInt(this.recvSeq)) return null;
    const head = buf.subarray(0, RECORD.header);
    const data = aead.open(this.recvKey.key, nonceOf(this.recvKey.iv, head), head, buf.subarray(RECORD.header));
    if (!data) return null;
    this.recvSeq += 1;
    return { kind, data };
  }
}

module.exports = { newKx, dh, Handshake, Channel, RECORD, LABEL, signed, keyUpdateMessage, pakeGenerator, pakeKeys, tagPc, tagMac, same };
