"use strict";
// ДБЖ на ПК: опрос источника, машина автовыключения (power.js), status Mac при смене, окно «Выключение через 60 с» и выключение.
// Работает и без Mac: защита ПК от связи не зависит. Настройки — %APPDATA%\Mac Utils Share\power.json.
const fs = require("fs");
const { PowerGuard, readSample, shutdownWindows, describePower, DEFAULTS, THRESHOLDS, WINDOW_SEC } = require("./power");

const POLL_AC_MS = 15000;
const POLL_BATTERY_MS = 5000;
/** На батарее status уходит Mac раз в 10 с, отсчёт между кадрами Mac ведёт сам. */
const BATTERY_STATUS_MS = 10000;

function loadSettings(file) {
  try {
    const d = JSON.parse(fs.readFileSync(file, "utf8"));
    return { auto: d.auto !== false, thresholdMin: THRESHOLDS.includes(d.thresholdMin) ? d.thresholdMin : DEFAULTS.thresholdMin };
  } catch (_) { return { ...DEFAULTS }; }
}

class PowerMonitor {
  /**
   * options: { file?, read?, shutdown?, now?, log?, onChange?(), pushStatus?(), openWindow?(), closeWindow?(), windowState?(s) }.
   * В тестах read/shutdown/now и окна подменяются; таймеры не ставятся без start().
   */
  constructor(options = {}) {
    this.file = options.file || null;
    this.read = options.read || (() => readSample());
    this.shutdown = options.shutdown || (() => shutdownWindows());
    this.now = options.now || (() => Date.now());
    this.log = options.log || (() => {});
    this.onChange = options.onChange || (() => {});
    this.pushStatus = options.pushStatus || (() => {});
    this.ui = { open: options.openWindow || (() => {}), close: options.closeWindow || (() => {}), update: options.windowState || (() => {}) };
    this.guard = new PowerGuard(this.file ? loadSettings(this.file) : {});
    this.lastKey = this.guard.key();
    this.lastPush = 0;
    this.timer = null;
    this.tick = null;
    this.reading = false;
  }

  get settings() { return { ...this.guard.settings }; }

  setSettings(patch) {
    this.guard.settings = { ...this.guard.settings, ...patch };
    if (!THRESHOLDS.includes(this.guard.settings.thresholdMin)) this.guard.settings.thresholdMin = DEFAULTS.thresholdMin;
    if (this.file) { try { fs.writeFileSync(this.file, JSON.stringify(this.guard.settings)); } catch (_) {} }
    this.log(`power: автовыключение ${this.guard.settings.auto ? "вкл" : "выкл"}, порог ${this.guard.settings.thresholdMin} мин`);
    this.changed(true);
  }

  power() { return this.guard.power(this.now()); }

  line() { return describePower(this.power()); }

  start() {
    const loop = async () => {
      await this.poll();
      this.timer = setTimeout(loop, this.guard.sample.source === "battery" ? POLL_BATTERY_MS : POLL_AC_MS);
      this.timer.unref?.();
    };
    loop();
    // Раз в секунду: отсчёт окна и порог автовыключения между опросами.
    this.tick = setInterval(() => this.step(), 1000);
    this.tick.unref?.();
  }

  stop() { clearTimeout(this.timer); clearInterval(this.tick); this.timer = this.tick = null; }

  async poll() {
    if (this.reading) return;
    this.reading = true;
    let sample;
    try { sample = await this.read(); } catch (_) { sample = null; } finally { this.reading = false; }
    if (!sample) return;
    const before = this.guard.sample;
    const action = this.guard.observe(sample, this.now(), { poll: true });
    if (before.source !== sample.source || before.via !== sample.via) {
      // Кто выключит ПК при пропаже света — уже после этого показания (раньше писалось прежнее: «выключает share» при
      // найденном ViewPower, журнал ПК 29.11). Это настройка, а не действие: Share выключает Windows только на батарее,
      // после окна «Выключение через 60 с»; при unknown — никогда, и сам Share/MU Link не останавливает ни при каком источнике.
      const by = { viewpower: "ViewPower", share: "Share (на батарее, после окна 60 с)", off: "никто" }[this.guard.shutdownBy] || this.guard.shutdownBy;
      this.log(`power: ${sample.source}${sample.low ? " (низкий заряд)" : ""}, источник ${sample.via || "нет"}, при пропаже света выключит ${by}`);
    }
    this.apply(action);
    this.changed();
  }

  /** Секундный шаг: порог автовыключения, отсчёт окна, выключение. */
  step() {
    const now = this.now();
    this.apply(this.guard.observe(this.guard.sample, now));
    if (this.guard.window) this.ui.update(this.windowView());
    if (this.guard.due(now)) this.fire();
    this.changed();
  }

  apply(action) {
    if (action === "open") {
      this.log(`power: окно «Выключение через ${WINDOW_SEC} с» (${this.guard.window.reason === "auto" ? "автовыключение" : "команда Mac"})`);
      this.ui.open(this.windowView());
    } else if (action === "close") {
      this.log("power: свет вернулся — выключение отменено");
      this.ui.close();
    }
  }

  windowView() {
    const w = this.guard.window;
    if (!w) return null;
    const why = w.reason === "mac" ? `Команда с ${w.by ? "«" + w.by + "»" : "Mac"}. Сохраните работу.` : "Пропал свет: ПК на батарее ДБЖ. Сохраните работу.";
    return { left: this.guard.windowLeft(this.now()), total: WINDOW_SEC, why };
  }

  /** Команда `shutdown` от связанного Mac (§6.3). null — окно показано. */
  async requestFromMac(macName) {
    const action = this.guard.request(macName, this.now());
    this.apply(action);
    this.changed(true);
    return null;
  }

  /** «Отменить» в окне. */
  cancel() {
    if (!this.guard.window) return;
    this.log("power: выключение отменено на ПК");
    this.guard.cancel();
    this.ui.close();
    this.changed(true);
  }

  /** «Выключить сейчас» в окне. */
  shutdownNow() { if (this.guard.window) { this.guard.window.endsAt = this.now(); this.step(); } }

  async fire() {
    this.guard.fire();
    this.guard.window = null;
    this.ui.close();
    this.log("power: выключаю Windows");
    this.changed(true);
    const error = await this.shutdown();
    if (error) {
      // Не выключилось — Mac не должен навсегда видеть «выключается»; повторять сами не будем.
      this.log(`power: выключение не запустилось: ${error}`);
      this.guard.failed();
      this.changed(true);
    }
  }

  /** status Mac: сразу при смене важного, на батарее — раз в 10 с. */
  changed(force = false) {
    const key = this.guard.key();
    const now = this.now();
    const battery = this.guard.sample.source === "battery";
    if (force || key !== this.lastKey || (battery && now - this.lastPush >= BATTERY_STATUS_MS)) {
      this.lastKey = key;
      this.lastPush = now;
      this.pushStatus();
      this.onChange();
    }
  }
}

module.exports = { PowerMonitor, loadSettings, POLL_AC_MS, POLL_BATTERY_MS, BATTERY_STATUS_MS };
