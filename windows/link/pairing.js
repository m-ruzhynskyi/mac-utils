"use strict";
// Окно «Связать с Mac»: код из 6 цифр на 2 минуты, 5 попыток — код сгорает (нужен новый), блокировки по времени нет.
// Попытка тратится, когда ПК отправляет `pake-b`, а не по итогу: иначе посредник обрывал бы связь бесплатно. С одного
// адреса — не больше 2 попыток на код (аудит F10), одновременно — одно сопряжение.
const P = require("./protocol");

const LIFETIME_MS = 120000;
const MAX_ATTEMPTS = 5;
const MAX_PER_ADDRESS = 2;

class Pairing {
  constructor({ now = () => Date.now(), newCode = P.newCode } = {}) {
    this.now = now;
    this.newCode = newCode;
    this.reset(null);
    this.expires = 0;
    /** Почему кода нет: null | "burned" | "expired" | "done". Для окна на ПК. */
    this.ended = null;
  }

  reset(code) {
    this.code = code;
    this.attempts = 0;
    this.byAddress = new Map();
    /** Идущее сопряжение: { address, left } — попытка уже потрачена. Новый или закрытый код его отменяет. */
    this.active = null;
    /** Последняя неудача для окна: { address, left }. */
    this.failed = null;
  }

  open() {
    this.reset(this.newCode());
    this.expires = this.now() + LIFETIME_MS;
    this.ended = null;
    return this.code;
  }

  close() { this.code = null; this.active = null; }

  get isOpen() {
    // Начатое до срока сопряжение (секунды) доводится до конца.
    if (this.code && !this.active && this.now() >= this.expires) { this.code = null; this.ended = "expired"; }
    return !!this.code;
  }

  /** Секунд до конца кода (для окна). */
  get secondsLeft() { return this.isOpen ? Math.max(0, Math.ceil((this.expires - this.now()) / 1000)) : 0; }

  /** Почему `pake-a` с этого адреса не принимается (код ошибки, В2.7) или null. */
  refusal(address) {
    if (!this.isOpen) return this.ended === "burned" ? "code-burned" : "pairing-closed";
    if (this.active) return "busy";
    if (this.now() >= this.expires) return "pairing-closed";
    if ((this.byAddress.get(address) || 0) >= MAX_PER_ADDRESS) return "rate-limited";
    return null;
  }

  /** Потратить попытку (перед отправкой `pake-b`). Возвращает билет: { address, left }. */
  begin(address) {
    this.attempts += 1;
    this.byAddress.set(address, (this.byAddress.get(address) || 0) + 1);
    this.active = { address, left: MAX_ATTEMPTS - this.attempts };
    return this.active;
  }

  /** Mac не доказал код, промолчал или оборвал связь. true — код сгорел. Чужой или старый билет — ничего. */
  fail(ticket) {
    if (!ticket || this.active !== ticket) return false;
    this.active = null;
    this.failed = { address: ticket.address, left: ticket.left };
    if (ticket.left > 0) return false;
    this.code = null;
    this.ended = "burned";
    return true;
  }

  /** Код доказан: больше не действует. false — билет уже не действует (окно закрыли, открыли новый код). */
  complete(ticket) {
    if (!ticket || this.active !== ticket) return false;
    this.reset(null);
    this.ended = "done";
    return true;
  }
}

module.exports = { Pairing, LIFETIME_MS, MAX_ATTEMPTS, MAX_PER_ADDRESS };
