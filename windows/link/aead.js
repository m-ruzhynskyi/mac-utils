"use strict";
// ChaCha20-Poly1305 (RFC 8439) для записей MU Link v2 — узкий интерфейс, единственное место с @noble/ciphers.
// Почему не node:crypto: в Electron он собран на BoringSSL и `chacha20-poly1305` не знает («Unknown cipher»), хотя в Node
// работает. Поэтому же тесты гоняют этот файл и в самом Electron (tests/link/electron-crypto.test.cjs).
const { chacha20poly1305 } = require("@noble/ciphers/chacha");

const TAG = 16;

/** Шифротекст ‖ тег. key — 32 байта, nonce — 12. */
function seal(key, nonce, aad, plain) { return Buffer.from(chacha20poly1305(key, nonce, aad).encrypt(plain)); }

/** Открытый текст; null — тег не сошёлся (или данных меньше тега). */
function open(key, nonce, aad, sealed) {
  if (sealed.length < TAG) return null;
  try { return Buffer.from(chacha20poly1305(key, nonce, aad).decrypt(sealed)); } catch (_) { return null; }
}

module.exports = { seal, open, TAG };
