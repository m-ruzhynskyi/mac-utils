"use strict";
// MU Link §7.3: файлы ПК → Mac — зеркало §7.2 (LinkFileSender на Mac). Один пакет за раз, файлы по очереди; sha256 первых
// `size` байт — до `file-offer`; куски вида 1 по 256 КиБ, следующий — когда предыдущий ушёл в сокет и без `file-ack` в полёте
// меньше 16 МиБ. Задержку `file-ack` (Mac бережёт стрим, §7.4) ошибкой не считаем: ждём, пока связь жива.
// Обрыв — ждём переподключения (пока человек не отменит) и предлагаем тот же файл снова: Mac отвечает, с какого байта
// докачать. Шлём только Mac с "files-in" в hello. Логика без Electron: тесты — node --test (tests/link/files-out.test.cjs).

const fs = require("fs");
const fsp = fs.promises;
const path = require("path");
const crypto = require("crypto");
const { EventEmitter } = require("events");
const P = require("./protocol");

const OUT = {
  chunk: 256 * 1024,
  window: 16 * 1024 * 1024,
  warnBytes: 2 * 1024 * 1024 * 1024, // больше — подтвердить на ПК до начала (§7.3)
  busyRetryMs: 5000, // Mac занят другим входящим пакетом (`busy`) — предложить снова
  progressMs: 200,
};
// Причины Mac, после которых пакет не продолжить.
const FATAL = ["not-paired", "disabled", "no-space", "io", "cancelled", "read"];

/** SHA-256 первых `size` байт (файл стал короче — null). */
async function sha256Prefix(file, size) {
  if (size === 0) return crypto.createHash("sha256").digest("hex");
  const hash = crypto.createHash("sha256");
  let got = 0;
  try {
    await new Promise((resolve, reject) => {
      fs.createReadStream(file, { start: 0, end: size - 1 }).on("data", (d) => { got += d.length; hash.update(d); }).on("end", resolve).on("error", reject);
    });
  } catch (_) { return null; }
  return got === size ? hash.digest("hex") : null;
}

/** «C:», «C:\», «C:/», «\\?\C:\», «/» — корень диска. */
function isDriveRoot(p) {
  const s = String(p).replace(/^\\\\\?\\/, "");
  return /^[A-Za-z]:[\\/]*$/.test(s) || /^[\\/]+$/.test(s);
}

/**
 * Пути (файлы и папки из Проводника) → файлы пакета: { items: [{ path, name, size }], total, missing }.
 * name — путь внутри пакета через «/» (папка — со структурой); ссылки и точки соединения не обходим (петли);
 * пустые папки не шлются.
 */
async function collect(paths, { lstat = fsp.lstat, readdir = fsp.readdir } = {}) {
  const items = [], missing = [];
  const seen = new Set();
  async function walk(full, name, depth) {
    let st;
    try { st = await lstat(full); } catch (_) { missing.push(full); return; }
    if (st.isSymbolicLink?.()) return;
    if (st.isDirectory()) {
      if (depth > 64) return;
      let list = [];
      try { list = await readdir(full); } catch (_) { missing.push(full); return; }
      list.sort((a, b) => a.localeCompare(b));
      for (const e of list) await walk(path.join(full, e), `${name}/${e}`, depth + 1);
      return;
    }
    if (!st.isFile()) return;
    const key = path.resolve(full).toLowerCase();
    if (seen.has(key)) return;
    seen.add(key);
    items.push({ path: full, name, size: Number(st.size) });
  }
  for (const p of paths || []) {
    if (typeof p !== "string" || !p) continue;
    // Корень диска («C:\», «D:») — не папка пакета: basename «C:», а lstat("C:") — текущая папка процесса на диске.
    if (isDriveRoot(p)) { missing.push(p); continue; }
    const base = path.basename(p.replace(/[\\/]+$/, ""));
    if (!base) continue;
    await walk(p, base, 0);
  }
  return { items, total: items.reduce((n, i) => n + i.size, 0), missing };
}

/**
 * Отправка на Mac. Связь даёт сервер: linkUp(port) / linkDown(); port — { send(type, fields, id), sendBinary(buf, sent),
 * caps: [...] } одного подключения. События (emit "event"): preparing { index }, progress { bytes, total, index }, waiting,
 * done { names, skipped }, cancelled, unsupported, failed { reason }.
 */
class FileSender extends EventEmitter {
  constructor({ log = () => {}, hash = sha256Prefix, open = (f) => fsp.open(f, "r"), now = () => Date.now(), timers = { setTimeout, clearTimeout } } = {}) {
    super();
    Object.assign(this, { log, hash, open, now, timers });
    this.port = null;
    this.batch = null;
    this.pendingCancels = []; // отменили без связи — сказать Mac после следующего подключения (§7.2 зеркально)
  }

  get busy() { return !!this.batch; }
  get connected() { return !!this.port; }
  /** Mac на связи принимает файлы. */
  get macAccepts() { return !!this.port && (this.port.caps || []).includes(P.MAC_CAPS.filesIn); }

  /** Начать пакет. false — уже идёт другой. */
  start(items, { mac = "" } = {}) {
    if (this.batch) return false;
    const list = (items || []).filter((i) => i && typeof i.path === "string" && typeof i.name === "string" && Number.isSafeInteger(i.size) && i.size >= 0);
    this.batch = { id: crypto.randomUUID(), items: list, index: 0, doneBytes: 0, names: [], skipped: [], mac, total: list.reduce((n, i) => n + i.size, 0),
      file: null, retriedHash: false, lastProgress: 0, finished: false };
    this.log(`files-out: пакет на Mac — ${list.length} файл(ов), ${this.batch.total} байт`);
    this.emitEvent({ type: "start", count: list.length, total: this.batch.total, mac });
    if (!list.length) { this.finish({ type: "done", names: [], skipped: [] }); return true; }
    if (!this.port) { this.emitEvent({ type: "waiting" }); return true; }
    if (!this.macAccepts) { this.finish({ type: "unsupported" }); return true; }
    this.offerCurrent();
    return true;
  }

  /** Отменить пакет: Mac узнаёт сейчас или после переподключения (ключ sha256 + size — убрать недокачанное). */
  cancel() {
    const b = this.batch;
    if (!b) return;
    const f = b.file;
    if (f && f.sha256) {
      const msg = { file: f.id, reason: "cancelled", sha256: f.sha256, size: f.size };
      if (this.port && f.offered) this.port.send("file-cancel", msg);
      else this.pendingCancels.push(msg);
    }
    this.finish({ type: "cancelled" });
  }

  /** Подключение Mac готово (после ready). */
  linkUp(port) {
    this.port = port;
    for (const m of this.pendingCancels.splice(0)) port.send("file-cancel", m);
    const b = this.batch;
    if (!b) return;
    if (!this.macAccepts) return this.finish({ type: "unsupported" });
    // Докачка: тот же file, sha256 и size — Mac ответит смещением.
    this.offerCurrent();
  }

  /** Связь пропала: ждём следующего подключения. */
  linkDown() {
    this.port = null;
    const b = this.batch;
    if (!b) return;
    if (b.file) { b.file.offered = false; b.file.sending = false; b.file.gen += 1; this.timers.clearTimeout(b.file.retryTimer); }
    this.emitEvent({ type: "waiting" });
  }

  /** Отвязали Mac: пакет больше не отправить. */
  abort(reason = "not-paired") {
    this.pendingCancels = [];
    if (this.batch) this.finish({ type: "failed", reason });
  }

  /** Знаем ли этот `file` (сообщение — про исходящую передачу). */
  knows(file) { return !!this.batch?.file && this.batch.file.id === String(file || "").toLowerCase(); }

  /** file-accept / file-ack / file-done / file-cancel от Mac. true — про нашу передачу. */
  received(f) {
    const b = this.batch;
    if (!b || !b.file || b.file.id !== String(f.file || "").toLowerCase()) return false;
    const cur = b.file;
    switch (f.type) {
      case "file-accept": {
        const offset = Number(f.offset);
        if (!Number.isSafeInteger(offset) || offset < 0 || offset > cur.size) { this.finish({ type: "failed", reason: "io" }); return true; }
        cur.sent = offset; cur.acked = offset; cur.offered = true;
        if (cur.size === 0) return true; // Mac ответит file-done сразу
        this.pump(cur);
        return true;
      }
      case "file-ack": {
        const offset = Number(f.offset);
        if (Number.isSafeInteger(offset) && offset > cur.acked && offset <= cur.size) cur.acked = offset;
        this.pump(cur);
        return true;
      }
      case "file-done": {
        b.names.push(typeof f.name === "string" && f.name ? f.name : cur.name);
        this.nextFile(cur.size);
        return true;
      }
      case "file-cancel": {
        const reason = String(f.reason || "io");
        cur.gen += 1; cur.sending = false; cur.offered = false;
        if (reason === "bad-hash" && !b.retriedHash) {
          // sha256 не сошёлся: один раз считаем заново и шлём с начала.
          b.retriedHash = true; cur.sha256 = null;
          this.offerCurrent();
        } else if (reason === "bad-name") {
          b.skipped.push(cur.name);
          this.nextFile(cur.size);
        } else if (reason === "busy") {
          cur.retryTimer = this.timers.setTimeout(() => { if (this.batch === b && b.file === cur && this.port) this.offerCurrent(); }, OUT.busyRetryMs);
          cur.retryTimer?.unref?.();
        } else {
          this.finish({ type: "failed", reason: FATAL.includes(reason) ? reason : reason || "io" });
        }
        return true;
      }
      default: return false;
    }
  }

  // ---------- внутреннее ----------

  emitEvent(e) { try { this.emit("event", e); } catch (_) {} }

  finish(e) {
    const b = this.batch;
    if (!b || b.finished) return;
    b.finished = true;
    if (b.file) { b.file.gen += 1; this.timers.clearTimeout(b.file.retryTimer); this.closeFile(b.file); }
    this.batch = null;
    this.log(`files-out: пакет закончен — ${e.type}${e.reason ? ` (${e.reason})` : ""}`);
    // mac — на какой Mac ушло (тост «Отправлено на «MacBook»…», §7.3).
    this.emitEvent(e.type === "done" ? { type: "done", names: b.names, skipped: b.skipped, count: b.names.length, bytes: b.doneBytes, mac: b.mac } : e);
  }

  nextFile(size) {
    const b = this.batch;
    if (!b) return;
    if (b.file) this.closeFile(b.file);
    b.doneBytes += size;
    b.index += 1;
    b.file = null;
    b.retriedHash = false;
    if (b.index >= b.items.length) return this.finish({ type: "done" });
    this.offerCurrent();
  }

  async offerCurrent() {
    const b = this.batch;
    if (!b || !this.port) return;
    const item = b.items[b.index];
    let cur = b.file;
    if (!cur || cur.path !== item.path) {
      cur = { id: crypto.randomUUID(), path: item.path, name: item.name, size: item.size, sha256: null, sent: 0, acked: 0, offered: false, sending: false, gen: 0, fh: null };
      b.file = cur;
    }
    const gen = ++cur.gen;
    // Новое предложение: прежний цикл кусков (старое подключение) больше не шлёт; ждём file-accept.
    cur.sending = false; cur.offered = false;
    if (!cur.sha256) {
      this.emitEvent({ type: "preparing", index: b.index });
      const sha = await this.hash(cur.path, cur.size);
      if (this.batch !== b || b.file !== cur || cur.gen !== gen) return;
      if (!sha) {
        // Файл не прочитать или он стал короче — пропустить его, остальные шлём (как Mac со «ставшим меньше»).
        this.log(`files-out: «${cur.name}» не прочитан — пропущен`);
        b.skipped.push(cur.name);
        return this.nextFile(0);
      }
      cur.sha256 = sha;
    }
    if (!this.port) return;
    const remaining = b.items.slice(b.index).reduce((n, i) => n + i.size, 0);
    this.port.send("file-offer", { file: cur.id, name: cur.name, size: cur.size, sha256: cur.sha256, batch: b.id, batchSize: remaining });
  }

  async closeFile(cur) {
    const fh = cur.fh; cur.fh = null;
    if (fh) { try { await fh.close(); } catch (_) {} }
  }

  /** Куски по одному: следующий — когда предыдущий ушёл в сокет и без подтверждения меньше окна. */
  async pump(cur) {
    if (cur.sending || !this.port || !cur.offered) return;
    cur.sending = true;
    const gen = cur.gen;
    const port = this.port;
    try {
      while (this.batch?.file === cur && cur.gen === gen && this.port === port && cur.sent < cur.size && cur.sent - cur.acked < OUT.window) {
        if (!cur.fh) cur.fh = await this.open(cur.path);
        const len = Math.min(OUT.chunk, cur.size - cur.sent);
        const buf = Buffer.alloc(len);
        const { bytesRead } = await cur.fh.read(buf, 0, len, cur.sent);
        if (this.batch?.file !== cur || cur.gen !== gen || this.port !== port) return;
        if (bytesRead !== len) { this.log(`files-out: «${cur.name}» стал короче при отправке`); this.cancelCurrent(cur, "read"); return; }
        const offset = cur.sent;
        const err = await new Promise((resolve) => port.sendBinary(P.encodeChunk(P.CHUNK.kindFile, cur.id, offset, buf), resolve));
        if (err) return; // связь ушла — докачка после переподключения
        if (this.batch?.file !== cur || cur.gen !== gen) return;
        cur.sent = offset + len;
        this.progress();
      }
    } catch (e) {
      this.log(`files-out: «${cur.name}»: ${e && e.message}`);
      if (this.batch?.file === cur && cur.gen === gen) this.cancelCurrent(cur, "read");
    } finally {
      if (cur.gen === gen) cur.sending = false;
    }
  }

  /** Файл на ПК не прочитать посреди отправки — сказать Mac и закончить пакет. */
  cancelCurrent(cur, reason) {
    if (this.port && cur.sha256) this.port.send("file-cancel", { file: cur.id, reason: "cancelled", sha256: cur.sha256, size: cur.size });
    this.finish({ type: "failed", reason });
  }

  progress(force = false) {
    const b = this.batch;
    if (!b || !b.file) return;
    const t = this.now();
    if (!force && t - b.lastProgress < OUT.progressMs && b.file.sent < b.file.size) return;
    b.lastProgress = t;
    this.emitEvent({ type: "progress", bytes: b.doneBytes + b.file.sent, total: b.total, index: b.index, name: b.file.name });
  }
}

module.exports = { OUT, FATAL, sha256Prefix, collect, isDriveRoot, FileSender };
