"use strict";
// Ключ устройства ПК для MU Link (Ed25519). Создаётся при первой нужде, лежит в профиле пользователя:
// %APPDATA%\Mac Utils Share\mu-link-identity.json, запечатан DPAPI (sealed-file.js). Приватный ключ наружу не отдаётся:
// подписываются только строки `mu-link/1` и сообщения `mu-link/2 <метка>` ‖ 00 ‖ TH (32 байта).
const crypto = require("crypto");
const P = require("./protocol");
const sealedFile = require("./sealed-file");

function signer(key) {
  const publicKey = P.publicKeyOf(key);
  return {
    publicKey, fingerprint: P.fingerprint(publicKey),
    sign: (m) => (String(m).startsWith("mu-link/1\n") ? P.sign(key, m) : ""),
    /** v2: подпись над «метка ‖ 00 ‖ TH»; null — метка не наша или TH не 32 байта. */
    sign2: (label, th) => (/^mu-link\/2 [a-z-]+$/.test(label) && Buffer.isBuffer(th) && th.length === 32
      ? crypto.sign(null, Buffer.concat([Buffer.from(label, "ascii"), Buffer.from([0]), th]), key) : null),
  };
}

class Identity {
  constructor(file, { sealer = null, log = () => {} } = {}) {
    this.file = file;
    const { data, state } = sealedFile.read(file, sealer);
    const s = P.fromB64u(data?.seed);
    let seed = s && s.length === 32 ? s : null;
    // Прежний ключ запечатан, а DPAPI сейчас нет: файл не затирать, ключ на этот запуск — временный.
    this.temporary = !seed && state === "locked";
    const fresh = !seed;
    if (state === "broken" || this.temporary) log(`link: ключ ПК не прочитан (${state}) — ${this.temporary ? "временный ключ до перезапуска" : "создан новый, Mac нужно связать заново"}`);
    if (fresh) seed = crypto.randomBytes(32);
    if (!this.temporary && (fresh || (sealer && state === "plain"))) {
      try { sealedFile.write(file, { v: 1, seed: P.b64u(seed) }, sealer); } catch (e) { if (fresh) throw e; }
    }
    Object.assign(this, signer(P.privateKeyFromSeed(seed)));
  }
}

/** Ключ из seed (тесты и двойник). */
function fromSeed(seed) { return signer(P.privateKeyFromSeed(seed)); }

module.exports = { Identity, fromSeed, writeAtomic: sealedFile.writeAtomic };
