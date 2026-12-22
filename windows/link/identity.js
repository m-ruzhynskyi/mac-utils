"use strict";
// Ключ устройства ПК для MU Link (Ed25519). Создаётся при первом запуске канала, лежит в профиле пользователя:
// %APPDATA%\Mac Utils Share\mu-link-identity.json. Приватный ключ наружу не отдаётся: подписываются только строки `mu-link/1`.
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const P = require("./protocol");

function writeAtomic(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.${process.pid}.${Date.now()}.tmp`;
  try {
    // На диск — до замены: после сбоя питания на месте либо старый файл, либо новый целиком.
    const fd = fs.openSync(tmp, "w", 0o600);
    try { fs.writeFileSync(fd, text); fs.fsyncSync(fd); } finally { fs.closeSync(fd); }
    fs.renameSync(tmp, file);
  } catch (e) {
    try { fs.rmSync(tmp, { force: true }); } catch (_) {}
    throw e;
  }
}

class Identity {
  constructor(file) {
    this.file = file;
    let seed = null;
    try {
      const data = JSON.parse(fs.readFileSync(file, "utf8"));
      const s = P.fromB64u(data.seed);
      if (s && s.length === 32) seed = s;
    } catch (_) {}
    if (!seed) {
      seed = crypto.randomBytes(32);
      writeAtomic(file, JSON.stringify({ v: 1, seed: P.b64u(seed) }, null, 2));
    }
    this.key = P.privateKeyFromSeed(seed);
    this.publicKey = P.publicKeyOf(this.key);
  }

  sign(message) {
    if (!String(message).startsWith("mu-link/1\n")) return "";
    return P.sign(this.key, message);
  }

  get fingerprint() { return P.fingerprint(this.publicKey); }
}

/** Ключ из seed (тесты и двойник). */
function fromSeed(seed) {
  const key = P.privateKeyFromSeed(seed);
  const pub = P.publicKeyOf(key);
  return { publicKey: pub, sign: (m) => (String(m).startsWith("mu-link/1\n") ? P.sign(key, m) : ""), fingerprint: P.fingerprint(pub) };
}

module.exports = { Identity, fromSeed, writeAtomic };
