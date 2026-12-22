"use strict";
// CPace, CPACE-RISTR255-SHA512, «инициатор-ответчик» — прямое исполнение draft-irtf-cfrg-cpace-21 (имена функций — оттуда).
// Группа ristretto255 — @noble/curves. Правильность подтверждают векторы черновика B.3 (Tests/Fixtures/mu-link/vectors-v2.json).
const crypto = require("crypto");
const { ristretto255 } = require("@noble/curves/ed25519");

const Point = ristretto255.Point;
const DSI = Buffer.from("CPaceRistretto255"), DSI_ISK = Buffer.from("CPaceRistretto255_ISK");
const SHA512_BLOCK = 128;
const sha512 = (b) => crypto.createHash("sha512").update(b).digest();

/** Длина LEB128 ‖ данные. */
function prependLen(data) {
  const n = [];
  let l = data.length;
  do { n.push(l < 128 ? l : (l & 0x7f) | 0x80); l >>= 7; } while (l);
  return Buffer.concat([Buffer.from(n), data]);
}
const lvCat = (...args) => Buffer.concat(args.map(prependLen));

function generatorString(prs, ci, sid) {
  const zpad = Math.max(0, SHA512_BLOCK - 1 - prependLen(prs).length - prependLen(DSI).length);
  return lvCat(DSI, prs, Buffer.alloc(zpad), ci, sid);
}

/** Точка g. В noble 1.9 `Point.hashToCurve(64 байта)` — «байты → точка» RFC 9496 §4.3.4 (не hash_to_curve RFC 9380; ловит B.3.1). */
function calculateGenerator(prs, ci, sid) { return Point.hashToCurve(sha512(generatorString(prs, ci, sid))); }

/** 32 случайных байта, старшие биты сверх 252 сняты (рекомендация черновика §8.3). */
function sampleScalar() {
  for (;;) {
    const s = crypto.randomBytes(32);
    s[31] &= 0x0f;
    if (s.some((b) => b !== 0)) return s;
  }
}
const toScalar = (le) => Point.Fn.create(BigInt("0x" + Buffer.from(le).reverse().toString("hex")));

function scalarMult(y, point) { return Buffer.from(point.multiply(toScalar(y)).toBytes()); }

/** null — неканоническое кодирование или нейтральный элемент: протокол обязан прерваться (B.3.11). */
function scalarMultVfy(y, encoded) {
  let p;
  try { p = Point.fromBytes(encoded); } catch (_) { return null; }
  return p.equals(Point.ZERO) ? null : scalarMult(y, p);
}

/** ISK = SHA-512(lv_cat(DSI_ISK, sid, K) ‖ transcript_ir(Ya, ADa, Yb, ADb)). */
function isk(sid, K, Ya, ADa, Yb, ADb) { return sha512(Buffer.concat([lvCat(DSI_ISK, sid, K), lvCat(Ya, ADa), lvCat(Yb, ADb)])); }

module.exports = { lvCat, generatorString, calculateGenerator, sampleScalar, scalarMult, scalarMultVfy, isk };
