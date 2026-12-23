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
    Object.assign(this, { file, sealer, log });
    this.load(false);
  }

  /**
   * Прочитать ключ. Запечатанный файл есть, но не открылся (DPAPI недоступна или не расшифровала) — файл не затирать: сбой
   * может пройти, а с новым ключом все Mac пришлось бы связывать заново. До тех пор ключ временный.
   * replace — человек сам открыл «Связать с Mac»: нерасшифрованный ключ заменить новым (копия рядом).
   */
  load(replace) {
    const { data, state, sealed } = sealedFile.read(this.file, this.sealer);
    const s = P.fromB64u(data?.seed);
    let seed = s && s.length === 32 ? s : null;
    const fresh = !seed, undecrypted = fresh && (state === "sealed" || (state === "broken" && sealed));
    this.temporary = fresh && (state === "locked" || (undecrypted && !replace));
    /** Для предупреждения в окне и трее: null | "locked" | "broken". */
    this.problem = !fresh || state === "missing" ? null : state === "locked" ? "locked" : "broken";
    if (this.problem) this.log(`link: ключ ПК не прочитан (${state}) — ${this.temporary ? "файл не тронут, временный ключ" : "создан новый, Mac нужно связать заново"}`);
    if (fresh) seed = crypto.randomBytes(32);
    if (!this.temporary && (fresh || (this.sealer && state === "plain"))) {
      try { sealedFile.write(this.file, { v: 1, seed: P.b64u(seed) }, this.sealer); } catch (e) { if (fresh) throw e; }
    }
    Object.assign(this, signer(P.privateKeyFromSeed(seed)));
  }

  /** Человек открыл «Связать с Mac»: временный ключ — ещё раз прочитать прежний, не вышло — создать постоянный. */
  prepareForPairing() {
    if (!this.temporary) return;
    // Новый не записался — ключ всё ещё временный: при следующем открытии окна попробовать снова.
    try { this.load(true); } catch (e) { this.temporary = true; throw e; }
  }
}

/** Ключ из seed (тесты и двойник). */
function fromSeed(seed) { return signer(P.privateKeyFromSeed(seed)); }

module.exports = { Identity, fromSeed, writeAtomic: sealedFile.writeAtomic };
