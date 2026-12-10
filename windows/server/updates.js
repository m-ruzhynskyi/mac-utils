"use strict";
// Тихие обновления (этап «Сервер»): никаких окон «Перезапустить?» — на ПК без монитора их некому нажать, а «сейчас»
// посреди работы рвёт связь с Mac. Скачанная версия ставится сама, когда никто не работает:
//   night  — ночью 03:00–06:00 (по часам ПК), если нет активного RDP и трансляции (по умолчанию);
//   idle   — когда никто не работает 5 мин подряд;
//   manual — только «Обновить сейчас» в трее.
// «Никто не работает»: нет трансляции и нет активного сеанса — RDP отключён или заблокирован; консоль без ввода 10 мин.
// Установка — тихая (NSIS без окон) с перезапуском Share; связь с Mac прерывается на ~10 с.

const MODES = ["night", "idle", "manual"];
const NIGHT = { from: 3, to: 6 };
const IDLE_MS = 5 * 60 * 1000;
const CONSOLE_IDLE_SEC = 10 * 60;

/** Кто-то работает: идёт трансляция или сеанс активен (консоль — пока был ввод за 10 мин). */
function busy({ session, broadcasting = false, idleSec = null } = {}) {
  if (broadcasting) return true;
  if (!session) return true; // сеанс ещё неизвестен — не рискуем
  if (session.state === "disconnected" || session.state === "locked") return false;
  if (session.kind === "rdp" && session.state === "active") return true;
  return !(Number.isFinite(idleSec) && idleSec >= CONSOLE_IDLE_SEC);
}

const inNight = (date) => { const h = date.getHours(); return h >= NIGHT.from && h < NIGHT.to; };

class UpdatePlanner {
  constructor({ mode = "night", now = () => Date.now() } = {}) {
    this.mode = MODES.includes(mode) ? mode : "night";
    this.now = now;
    this.pending = null; // { version }
    this.lastBusyAt = this.now();
  }

  setMode(mode) { if (MODES.includes(mode)) this.mode = mode; }
  setPending(info) { this.pending = info && info.version ? { version: String(info.version) } : null; }

  /** Раз в минуту: true — пора ставить. */
  tick(conditions) {
    const t = this.now();
    const b = busy(conditions);
    if (b) this.lastBusyAt = t;
    if (!this.pending || this.mode === "manual" || b) return false;
    if (this.mode === "night") return inNight(new Date(t));
    return t - this.lastBusyAt >= IDLE_MS;
  }

  /** Строка для трея: null — нечего ставить. */
  line() {
    if (!this.pending) return null;
    const when = { night: "поставлю ночью (03:00–06:00)", idle: "поставлю, когда никто не работает", manual: "ждёт «Обновить сейчас»" }[this.mode];
    return `Обновление ${this.pending.version} скачано — ${when}`;
  }

  /** Поле `status.update` (MU Link §6.6). */
  status() { return { pending: this.pending ? this.pending.version : null, when: this.mode }; }
}

module.exports = { UpdatePlanner, busy, inNight, MODES, NIGHT, IDLE_MS, CONSOLE_IDLE_SEC };
