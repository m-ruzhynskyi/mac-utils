"use strict";
// Окно «Связать с Mac»: код из 6 цифр на 2 минуты, 5 неверных попыток — код сгорает (нужен новый), блокировки по времени нет.
const P = require("./protocol");

const LIFETIME_MS = 120000;
const MAX_ATTEMPTS = 5;

class Pairing {
  constructor({ now = () => Date.now(), newCode = P.newCode } = {}) {
    this.now = now;
    this.newCode = newCode;
    this.code = null;
    this.expires = 0;
    this.attempts = 0;
    /** Почему кода нет: null | "burned" | "expired" | "done". Для окна на ПК. */
    this.ended = null;
  }

  open() {
    this.code = this.newCode();
    this.expires = this.now() + LIFETIME_MS;
    this.attempts = 0;
    this.ended = null;
    return this.code;
  }

  close() { this.code = null; }

  get isOpen() {
    if (this.code && this.now() >= this.expires) { this.code = null; this.ended = "expired"; }
    return !!this.code;
  }

  /** Секунд до конца кода (для окна). */
  get secondsLeft() { return this.isOpen ? Math.max(0, Math.ceil((this.expires - this.now()) / 1000)) : 0; }

  /** "ok" | "closed" | "burned" | { badCode: attemptsLeft }. */
  check(proof, msg) {
    if (!this.isOpen) return "closed";
    if (P.proofMatches(proof, this.code, msg)) return "ok";
    this.attempts += 1;
    if (this.attempts >= MAX_ATTEMPTS) { this.code = null; this.ended = "burned"; return "burned"; }
    return { badCode: MAX_ATTEMPTS - this.attempts };
  }

  /** Сопряжение прошло: код больше не действует, возвращается для ответа `paired`. */
  complete() {
    const code = this.code;
    this.code = null;
    this.ended = "done";
    return code;
  }
}

module.exports = { Pairing, LIFETIME_MS, MAX_ATTEMPTS };
