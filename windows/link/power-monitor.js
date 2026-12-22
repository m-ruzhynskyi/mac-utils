"use strict";
// ДБЖ на ПК: опрос источника (power.js) и `status` связанному Mac при смене. Только чтение: при пропаже света Share ПК не
// выключает (решение 29.11 — выключает приложение ДБЖ по своим настройкам). Ручные команды с Mac — power-control.js (§6.8).
// Опрос (tasklist, powershell) — только когда связан Mac: он показывает ДБЖ и уведомляет. Без Mac — только редкий поиск ДБЖ
// (UpsSearch) у новой установки, пока ДБЖ не найден и человек не решил сам.
// ДБЖ не найден — раз в 5 мин; найден — 15 с, на батарее 5 с; Windows сменила питание (powerMonitor on-battery/on-ac) — сразу.
const { PowerState, readSample, describePower } = require("./power");

const POLL_AC_MS = 15000;
const POLL_BATTERY_MS = 5000;
/** Ни ViewPower, ни NUT, ни ДБЖ как батареи Windows — проверяем, не появился ли, раз в 5 мин. */
const POLL_NONE_MS = 5 * 60 * 1000;
/** На батарее status уходит Mac раз в 10 с, время на батарее между кадрами Mac считает сам. */
const BATTERY_STATUS_MS = 10000;

/** Пауза до следующего опроса: на батарее 5 с, источник есть — 15 с, источника нет — 5 мин. */
function pollDelay(sample) {
  if (sample?.source === "battery") return POLL_BATTERY_MS;
  return sample?.via ? POLL_AC_MS : POLL_NONE_MS;
}

/** Поиск ДБЖ: первый раз — когда вход в Windows улёгся, второй — через 5 мин (ViewPower мог запуститься позже), дальше раз в час. */
const SEARCH_MS = [5000, POLL_NONE_MS, 60 * 60 * 1000];

/**
 * Есть ли на ПК ДБЖ (новая установка MU Station, «ДБЖ для Mac» ещё выключен): нашёлся — found(), и поиск окончен. Только чтение,
 * Mac не нужен. Нашёлся — значит ответил «от сети» или «от батареи»: ViewPower без ДБЖ на USB и батарея ноутбука не считаются.
 * options: { wanted() → искать ли ещё, found(), read?, log?, delays? }.
 */
class UpsSearch {
  constructor(options) {
    this.wanted = options.wanted;
    this.found = options.found;
    this.read = options.read || (() => readSample());
    this.log = options.log || (() => {});
    this.delays = options.delays || SEARCH_MS;
    this.reads = 0;
    this.timer = null;
    this.reading = false;
    this.stopped = false;
  }

  start() { this.schedule(); }

  schedule() {
    clearTimeout(this.timer);
    this.timer = null;
    if (this.stopped || !this.wanted()) return;
    this.timer = setTimeout(() => this.look(), this.delays[Math.min(this.reads, this.delays.length - 1)]);
    this.timer.unref?.();
  }

  /** Посмотреть сейчас: по таймеру или когда Windows сменила питание. */
  async look() {
    if (this.stopped || this.reading || !this.wanted()) return;
    clearTimeout(this.timer);
    this.reading = true;
    this.reads++;
    let sample = null;
    try { sample = await this.read(); } catch (_) {} finally { this.reading = false; }
    // Пока читали, человек мог решить сам — тогда ничего не меняем.
    if (this.stopped || !this.wanted()) return;
    if (sample && sample.source !== "unknown") {
      this.log(`power: найден ДБЖ, источник ${sample.via}`);
      // Включение сорвалось (настройки, окно) — не падаем и ищем дальше: пока wanted(), следующая попытка — по расписанию.
      try { this.found(); } catch (e) { this.log(`power: ДБЖ найден, но не включён: ${e && e.message}`); }
    }
    this.schedule();
  }

  stop() { this.stopped = true; clearTimeout(this.timer); this.timer = null; }
}

class PowerMonitor {
  /**
   * options: { read?, now?, log?, paired?() → связан ли Mac, onChange?(), pushStatus?() }.
   * В тестах read/now подменяются; таймеры не ставятся без start().
   */
  constructor(options = {}) {
    this.read = options.read || (() => readSample());
    this.now = options.now || (() => Date.now());
    this.log = options.log || (() => {});
    this.paired = options.paired || (() => false);
    this.onChange = options.onChange || (() => {});
    this.pushStatus = options.pushStatus || (() => {});
    this.state = new PowerState();
    this.lastKey = this.state.key();
    this.lastPush = 0;
    this.timer = null;
    this.tick = null;
    this.reading = false;
    this.running = false;
    this.gen = 0;
    /** Сколько раз опрашивали (tasklist/powershell) — для тестов. */
    this.polls = 0;
  }

  /** Опрос нужен, только когда связан Mac. */
  get pollWanted() { return !!this.paired(); }

  power() { return this.state.power(this.now()); }

  line() { return describePower(this.power()); }

  start() {
    if (this.running) return; // выключатель «ДБЖ для Mac» в MU Station: повторное включение — без второго таймера
    this.running = true;
    this.gen++;
    this.schedule(0);
    // Раз в секунду: поднять опрос, когда Mac связали, и status на батарее.
    this.tick = setInterval(() => this.step(), 1000);
    this.tick.unref?.();
  }

  stop() { this.running = false; this.gen++; clearTimeout(this.timer); clearInterval(this.tick); this.timer = this.tick = null; }

  /** Следующий опрос через ms; старые цепочки (до wake/stop) дальше не планируются. */
  schedule(ms) {
    clearTimeout(this.timer);
    const gen = this.gen;
    this.timer = setTimeout(async () => {
      this.timer = null;
      // Mac не связан — цепочка встаёт (step() поднимет её после связывания), старое показание забываем.
      if (!this.pollWanted) { this.forget(); return; }
      await this.poll();
      if (!this.running || gen !== this.gen) return;
      this.schedule(pollDelay(this.state.sample));
    }, ms);
    this.timer.unref?.();
  }

  /** Связали Mac или Windows сменила питание — опросить сразу, не дожидаясь редкого опроса. */
  wake() {
    if (this.running && this.pollWanted) { this.gen++; this.schedule(0); }
  }

  /** Опрос остановлен: устаревшее показание не держим. */
  forget() {
    if (this.state.sample.via || this.state.sample.source !== "unknown") { this.state.reset(); this.changed(); }
  }

  async poll() {
    if (this.reading) return;
    this.polls++;
    this.reading = true;
    let sample;
    try { sample = await this.read(); } catch (_) { sample = null; } finally { this.reading = false; }
    if (!sample) return;
    const before = this.state.sample;
    this.state.observe(sample, this.now(), { poll: true });
    if (before.source !== sample.source || before.via !== sample.via) {
      this.log(`power: ${sample.source}${sample.low ? " (низкий заряд)" : ""}, источник ${sample.via || "нет"}`);
    }
    this.changed();
  }

  step() {
    if (this.running && !this.timer && !this.reading && this.pollWanted) this.schedule(0);
    this.changed();
  }

  /** status Mac: сразу при смене важного, на батарее — раз в 10 с. */
  changed(force = false) {
    const key = this.state.key();
    const now = this.now();
    const battery = this.state.sample.source === "battery";
    if (force || key !== this.lastKey || (battery && now - this.lastPush >= BATTERY_STATUS_MS)) {
      this.lastKey = key;
      this.lastPush = now;
      this.pushStatus();
      this.onChange();
    }
  }
}

module.exports = { PowerMonitor, UpsSearch, SEARCH_MS, pollDelay, POLL_AC_MS, POLL_BATTERY_MS, POLL_NONE_MS, BATTERY_STATUS_MS };
