"use strict";
// Общий буфер ПК ↔ Mac (MOON-1, docs/mu-link-protocol.md §6.4). Включает Mac (`clip-sync`): по умолчанию — пока открыт стрим.
// Буфер не держим: изменения узнаём по уведомлению Windows (clip-watch.ps1, без OpenClipboard), читаем один раз и сразу отпускаем;
// запись — короткая, 3 попытки с паузой 100 мс. Никаких циклов опроса буфера.
// Петля: только что записанное с Mac обратно не уходит (хэш текста и «своя запись» по времени). Много копий подряд — уходит
// последнее за 300 мс. Скрытое (пароли: ExcludeClipboardContentFromMonitorProcessing и т. п.) не уходит. Файлы — не через буфер.
const crypto = require("crypto");
const path = require("path");

// Текст — до 512 КиБ UTF-8: кадр MU Link не больше 1 МиБ, с запасом на экранирование JSON.
const MAX_TEXT_BYTES = 512 * 1024;
const MAX_IMAGE_BYTES = 32 * 1024 * 1024;
const DEBOUNCE_MS = 300;
/** Изменение буфера в пределах этого окна после своей записи — своё (уведомление Windows приходит сразу). */
const OWN_WRITE_MS = 700;
const WRITE_ATTEMPTS = 3;
const WRITE_PAUSE_MS = 100;

const WATCH_SCRIPT = path.join(__dirname, "clip-watch.ps1").replace(/([\\/])app\.asar([\\/])/, "$1app.asar.unpacked$2");
const POWERSHELL = "powershell.exe";

const sha256 = (data) => crypto.createHash("sha256").update(data).digest("hex");
const reason = (e) => String((e && (e.message || e)) ?? "unknown").slice(0, 200);

/** Строка наблюдателя → событие. `change <seq> <text> <image> <files> <concealed>` (`ours` — необязательное, на будущее). */
function parseWatchLine(line) {
  const p = String(line || "").trim().split(/\s+/);
  if (p[0] !== "change" || p.length < 6) return null;
  const b = (s) => s === "1";
  return { seq: Number(p[1]), text: b(p[2]), image: b(p[3]), files: b(p[4]), concealed: b(p[5]), ours: b(p[6]) };
}

/** Что делать с изменением буфера (чистая функция). */
function classify(change, { secrets = false } = {}) {
  if (!change) return "skip";
  if (change.ours) return "skip";
  if (change.concealed && !secrets) return "concealed";
  if (change.text) return "text";
  if (change.image) return "image";
  return "skip"; // файлы и прочее — не через буфер (функция 4)
}

class ClipSync {
  /**
   * options: { readText(), readImagePng() → Buffer|null, writeText(text) → Promise, writeImagePng(buf) → Promise<null|string>,
   *   sendText(text) → Promise<null|string>, sendImage(png) → Promise<null|string>, now?, log?, timers? }.
   */
  constructor(o) {
    this.o = o;
    this.now = o.now || (() => Date.now());
    this.log = o.log || (() => {});
    this.timers = o.timers || { set: setTimeout, clear: clearTimeout };
    this.on = false;
    this.secrets = false;
    this.lastWritten = null; // sha256 текста, записанного с Mac
    this.lastWrittenImage = null; // sha256 PNG, прочитанного из буфера сразу после записи картинки с Mac
    this.ownWriteAt = -Infinity;
    this.debounce = null;
    this.pendingChange = null;
    /** Последнее неотправленное (нет связи) — уйдёт после возвращения Mac. */
    this.pending = null;
    this.sending = false;
  }

  /** `clip-sync` от Mac. */
  setSync({ on, secrets }) {
    const was = this.on;
    this.on = !!on;
    this.secrets = !!secrets;
    if (was !== this.on) this.log(`clip: синхронизация ${this.on ? "вкл" : "выкл"}`);
    if (!this.on) { this.timers.clear(this.debounce); this.debounce = null; this.pending = null; }
    else if (this.pending) this.flush();
  }

  /** Изменение буфера Windows (строка наблюдателя). */
  noteChange(change) {
    if (!this.on || !change) return;
    if (this.now() - this.ownWriteAt < OWN_WRITE_MS) return; // своя запись с Mac
    const kind = classify(change, { secrets: this.secrets });
    if (kind === "concealed") { this.log("clip: скрытое (пароль) — на Mac не уходит"); return; }
    if (kind === "skip") return;
    this.pendingChange = kind;
    this.timers.clear(this.debounce);
    this.debounce = this.timers.set(() => { this.debounce = null; this.capture(); }, DEBOUNCE_MS);
  }

  /**
   * Прочитать буфер один раз (после 300 мс тишины) и отправить. Чтение в Electron 44 асинхронное (Promise); любая ошибка —
   * в журнал, наружу не уходит (иначе исключение в таймере main process — окно ошибки Electron поверх всего).
   */
  async capture() {
    const kind = this.pendingChange;
    this.pendingChange = null;
    if (!this.on) return;
    try {
      if (kind === "text") {
        let text;
        try { text = await this.o.readText(); } catch (e) { this.log(`clip: текст из буфера Windows не прочитан: ${reason(e)}`); return; }
        if (typeof text !== "string" || !text) return;
        if (Buffer.byteLength(text, "utf8") > MAX_TEXT_BYTES) { this.log("clip: текст больше 512 КиБ — на Mac не уходит"); return; }
        const hash = sha256(text);
        if (hash === this.lastWritten) return; // пришло с Mac — обратно не шлём
        if (!this.on) return;
        this.pending = { kind: "text", text, hash };
      } else if (kind === "image") {
        let png;
        try { png = await this.o.readImagePng(); } catch (e) { this.log(`clip: картинка из буфера Windows не прочитана: ${reason(e)}`); return; }
        if (!png || !png.length) return;
        if (png.length > MAX_IMAGE_BYTES) { this.log("clip: картинка больше 32 МиБ — на Mac не уходит"); return; }
        // Картинка с Mac, уведомление о которой пришло позже окна своей записи, — обратно не шлём (ревью #236, п. 4).
        if (this.lastWrittenImage && sha256(png) === this.lastWrittenImage) return;
        if (!this.on) return;
        this.pending = { kind: "image", png };
      } else return;
      await this.flush();
    } catch (e) { this.log(`clip: ПК → Mac: ${reason(e)}`); }
  }

  /** Отправить последнее неотправленное. Нет связи — останется до возвращения Mac (только последнее). */
  async flush() {
    if (this.sending || !this.pending || !this.on) return;
    const item = this.pending;
    this.sending = true;
    let error;
    try { error = item.kind === "text" ? await this.o.sendText(item.text) : await this.o.sendImage(item.png); } catch (e) { error = String(e && e.message || e); }
    this.sending = false;
    if (this.pending === item && error !== "not-connected") this.pending = null;
    this.log(`clip: ${item.kind === "text" ? "текст" : "картинка"} → Mac: ${error || "ок"}`);
    if (this.pending && this.pending !== item) this.flush();
  }

  /** Mac вернулся (ready) — уходит только последнее скопированное. */
  reconnected() { if (this.on && this.pending) this.flush(); }

  /** `clip-text` с Mac: записать в буфер Windows. null — записано, строка — причина. */
  async receiveText(text) {
    if (!this.on) return "off";
    if (typeof text !== "string" || Buffer.byteLength(text, "utf8") > MAX_TEXT_BYTES) return "too-large";
    this.lastWritten = sha256(text);
    let last = null;
    for (let i = 0; i < WRITE_ATTEMPTS; i++) {
      this.ownWriteAt = this.now();
      try {
        await this.o.writeText(text);
        this.ownWriteAt = this.now();
        if (i > 0) this.log(`clip: текст с Mac записан с попытки ${i + 1} (до этого: ${last})`);
        return null;
      } catch (e) {
        last = reason(e);
        if (i + 1 < WRITE_ATTEMPTS) await new Promise((r) => this.timers.set(r, WRITE_PAUSE_MS));
      }
    }
    // Настоящая причина — в журнал: «буфер занят» Mac видит кодом, а здесь видно, что именно ответил Windows/Electron.
    this.log(`clip: текст с Mac не записан после ${WRITE_ATTEMPTS} попыток: ${last}`);
    return "clipboard-busy";
  }

  /** Картинка с Mac (§6.2) записана — изменение буфера от неё своё. */
  /** Картинка с Mac (§6.2) записана — изменение буфера от неё своё; `readBackPng` — она же, как её отдаёт буфер Windows. */
  noteOwnImageWrite(readBackPng) {
    this.ownWriteAt = this.now();
    if (readBackPng && readBackPng.length) this.lastWrittenImage = sha256(readBackPng);
  }
}

/**
 * Наблюдатель буфера (clip-watch.ps1): живёт, пока синхронизация включена. spawn — child_process.spawn (в тестах двойник).
 * onChange(change) — на каждую строку `change …`.
 */
/** Наблюдатель упал (антивирус, сбой PowerShell) — перезапуск через паузу, не больше стольких раз за включение. */
const WATCH_RESTARTS = 3;
const WATCH_RESTART_MS = 2000;

function startWatcher(spawn, onChange, { script = WATCH_SCRIPT, powershell = POWERSHELL, log = () => {}, timers = { set: setTimeout, clear: clearTimeout },
  restarts = WATCH_RESTARTS, onGiveUp = () => {} } = {}) {
  let child = null;
  let stopped = false;
  let left = restarts;
  let retry = null;
  const launch = () => {
    try {
      child = spawn(powershell, ["-NoProfile", "-NonInteractive", "-Sta", "-ExecutionPolicy", "Bypass", "-File", script],
        { stdio: ["pipe", "pipe", "pipe"], windowsHide: true });
    } catch (e) { log(`clip: наблюдатель не запустился: ${e.message || e}`); return false; }
    let buf = "";
    child.stdout?.on("data", (d) => {
      buf += d.toString("utf8");
      let i;
      while ((i = buf.indexOf("\n")) >= 0) {
        const line = buf.slice(0, i); buf = buf.slice(i + 1);
        const change = parseWatchLine(line);
        if (change) onChange(change);
        else if (/^ready\b/.test(line.trim())) log("clip: наблюдатель буфера запущен");
      }
    });
    // Ошибки PowerShell (политика, Add-Type, антивирус) — в журнал, коротко: первые строки, не больше 2 КиБ за запуск.
    let errLeft = 2048;
    child.stderr?.on("data", (d) => {
      if (errLeft <= 0) return;
      const text = d.toString("utf8").replace(/\s+/g, " ").trim().slice(0, errLeft);
      errLeft -= text.length;
      if (text) log(`clip: наблюдатель: ${text}`);
    });
    child.on("error", (e) => log(`clip: наблюдатель: ${e.message || e}`));
    // Упал сам (ревью #236, п. 7) — в журнал код выхода и перезапуск; иначе ПК → Mac молча перестанет работать.
    child.on("exit", (code, signal) => {
      if (stopped) return;
      log(`clip: наблюдатель вышел (код ${code ?? "—"}${signal ? ", " + signal : ""})`);
      if (left-- > 0) { retry = timers.set(() => { retry = null; if (!stopped) launch(); }, WATCH_RESTART_MS); retry?.unref?.(); }
      else { log("clip: наблюдатель не держится — ПК → Mac выключено до следующего включения"); onGiveUp(); }
    });
    return true;
  };
  if (!launch()) return null;
  return {
    stop() {
      stopped = true;
      timers.clear(retry);
      try { child?.stdin?.end("\n"); } catch (_) {}
      const c = child;
      setTimeout(() => { try { c?.kill(); } catch (_) {} }, 2000).unref?.();
    },
  };
}

module.exports = { ClipSync, parseWatchLine, classify, startWatcher, sha256, MAX_TEXT_BYTES, MAX_IMAGE_BYTES, DEBOUNCE_MS, OWN_WRITE_MS };
