"use strict";
// MU Link, сторона ПК (docs/mu-link-protocol.md): слушает только на адресах Tailscale и только когда это нужно (есть
// связанный Mac или открыто «Связать с Mac»). Сопряжение кодом, подписи при каждом подключении, пульс, status, lock → ack.
// Удалённые функции — только связанному Mac после `ready` (§6.1). Логика без Electron: тесты — node --test с двойником Mac.
const http = require("http");
const os = require("os");
const { EventEmitter } = require("events");
const P = require("./protocol");
const { acceptUpgrade } = require("./ws");
const { Pairing } = require("./pairing");
const { cleanName } = require("./store");
const { FileReceiver } = require("./files");
const { FileSender } = require("./files-out");
const dropTarget = require("./drop-target");
const i18n = require("../i18n");

const STATUS_EVERY_MS = 30000;
// §7.2: проба того же `drag` — не раньше чем за 5 с до `file-target` с `batch`; проб — не больше 4 в секунду.
const TARGET = { dragMs: 5000, probesPerSec: 4 };
// Одновременно не больше 16 соединений без законченного рукопожатия (каждое держит сокет до 10 с).
const MAX_PENDING = 16;
const PING_EVERY_MS = 5000;
// Tailscale после загрузки ПК поднимается не сразу: раз в 5 с первые 2 мин после запуска, потом раз в 30 с.
const SCAN_FAST_MS = 5000, SCAN_FAST_WINDOW_MS = 120000, SCAN_SLOW_MS = 30000;

/** Понятная причина, почему порт не открылся. */
function portProblem(code, port) {
  // Причина для окна «Связать с Mac» (не протокол): на языке интерфейса.
  if (code === "EADDRINUSE") return i18n.t("link.port.busy", { port });
  return i18n.t("link.port.closed", { port });
}

class LinkServer extends EventEmitter {
  /**
   * identity: { publicKey, sign(message) }; store: LinkStore; version — версия Share.
   * lock(): Promise<null | string> — null: Windows заблокирована, строка — причина отказа.
   * powerControl(action, { force }): Promise<null | string> — `restart` / `shutdown` / `sleep` (§6.8): null — Windows приняла.
   * powerEnabled(): «Питание с Mac» включено в каталоге «Функции» (иначе `ack` `disabled`).
   * power(): объект `power` для `status` (§6.3); по умолчанию ДБЖ не найден.
   * clipText(text): Promise<null | string> — `clip-text` с Mac (§6.4): null — в буфере Windows.
   * onClipSync({ on, secrets }) — Mac включил или выключил общий буфер (§6.4).
   * dropTarget(): Promise<{ kind, dir, folder }> — папка под курсором (§7.2, drop-target.js); по умолчанию «С Mac».
   * sender: FileSender (§7.3, files-out.js) — файлы ПК → Mac.
   * addresses(): адреса, на которых слушать (по умолчанию — Tailscale из os.networkInterfaces()).
   * allowRemote(address): кого пускать (по умолчанию — только Tailscale).
   */
  constructor(options) {
    super();
    const o = options || {};
    this.identity = o.identity;
    this.store = o.store;
    this.version = o.version || "";
    // Имя приложения в hello и status (§4): Mac показывает его в своих строках. Ни одна сторона его не проверяет —
    // переименование «Mac Utils Share» → «MU Station» протокол не меняет.
    this.app = o.app || "MU Station";
    this.osName = o.osName || `Windows ${os.release()}`;
    this.uptime = o.uptime || (() => Math.round(os.uptime()));
    this.lockWindows = o.lock || (async () => "unsupported");
    this.powerControl = o.powerControl || (async () => "unsupported");
    this.powerEnabled = o.powerEnabled || (() => true);
    // Выключение или перезагрузка уже идут (§6.8): повтор без `force` — `busy`, а не второй shutdown.exe.
    this.powerBusyUntil = 0;
    this.powerNow = o.power || (() => ({ source: "unknown", percent: null, minutesLeft: null }));
    this.receiveClipText = o.clipText || (async () => "unsupported");
    // Ссылка с Mac (§6.5): null — передано браузеру по умолчанию, строка — код для ack.
    this.openUrl = o.openUrl || (async () => "unsupported");
    this.onClipSync = o.onClipSync || (() => {});
    // Этап «Сервер» (§6.6): добавочные поля status (session, load, update) — объект или null; сбой поставщика status не ломает.
    this.extraStatus = o.extraStatus || (() => null);
    // Буфер Mac → ПК сейчас не принимается (буфер переносит RDP с этого же Mac): код для ack (`off`, §6.4) или null.
    this.clipPaused = o.clipPaused || (() => null);
    // «Общий буфер» выключен в каталоге «Функции» MU Station: текст и картинки с Mac — ack `off` (§6.4), без записи.
    this.clipDisabled = o.clipDisabled || (() => false);
    this.ackTimeout = { text: 3000, image: 10000, ...(o.ackTimeout || {}) };
    // Картинка в буфер Windows (PNG): null — положено, строка — причина (`clipboard-busy`).
    this.writeClipboardImage = o.writeImage || (async () => "unsupported");
    // Файлы Mac → ПК (§7.2): папка «Рабочий стол\С Mac», индекс недокачанного, включён ли приём.
    this.files = o.files || new FileReceiver({ folder: o.filesFolder || (() => require("path").join(os.homedir(), "Desktop", "С Mac")),
      indexFile: o.filesIndex || null, batchFile: o.filesBatches || null, enabled: o.filesEnabled, onReceived: o.onFileReceived,
      placeOk: o.filesPlaceOk,
      onBatch: o.onFileBatch, markWeb: o.markWeb, log: (m) => this.log(`link: ${m}`) });
    // §7.2 «Папка под курсором»: куда лягут файлы, если бросить сейчас.
    this.dropTarget = o.dropTarget || (async () => dropTarget.DEFAULT);
    // §7.2: курсор спрашиваем, только пока идёт стрим Sunshine (помощник mu-drop.exe s). Не знаем — нет.
    this.streamActive = o.streamActive || (async () => false);
    // §7.3: файлы ПК → Mac — одно подключение Mac с "files-in" (последнее готовое).
    this.sender = o.sender || new FileSender({ log: (m) => this.log(`link: ${m}`) });
    this.senderSession = null;
    this.addresses = o.addresses || (() => P.tailscaleAddresses(os.networkInterfaces()));
    this.allowRemote = o.allowRemote || P.isTailscale;
    this.port = o.port ?? P.PORT;
    this.now = o.now || (() => Date.now());
    this.log = o.log || (() => {});
    this.limits = { pending: MAX_PENDING, ...(o.limits || {}) };
    this.timing = { handshake: P.HANDSHAKE_MS, silence: P.SILENCE_MS, ping: PING_EVERY_MS, status: STATUS_EVERY_MS, ...(o.timing || {}) };
    this.scanDelays = { fast: SCAN_FAST_MS, window: SCAN_FAST_WINDOW_MS, slow: SCAN_SLOW_MS, ...(o.scanDelays || {}) };
    this.pairing = new Pairing({ now: this.now, newCode: o.newCode });
    this.servers = new Map(); // адрес → http.Server
    this.sessions = new Set();
    this.problem = null; // причина для окна: порт закрыт, нет Tailscale
    this.running = false;
    this.scanTimer = null;
    this.pairTimer = null;
  }

  start() {
    if (this.running) return;
    this.running = true;
    this.startedAt = this.now();
    this.reconcile();
  }

  stop() {
    this.running = false;
    clearTimeout(this.scanTimer); this.scanTimer = null;
    clearTimeout(this.pairTimer); this.pairTimer = null;
    for (const s of this.sessions) { s.closeWhy = this.stopWhy || "Share выключает MU Link (выход)"; this.drop(s, P.CLOSE.normal); s.ws.close(P.CLOSE.normal); }
    this.sessions.clear();
    for (const srv of this.servers.values()) try { srv.close(); } catch (_) {}
    this.servers.clear();
  }

  /** Нужно ли слушать: есть связанный Mac или открыто окно связывания. Без этого порт закрыт, Share — как раньше. */
  get wanted() { return this.running && (this.store.hasPairs || this.pairing.isOpen); }

  /** Пересчитать сокеты и запланировать следующую проверку адресов. */
  reconcile() {
    clearTimeout(this.scanTimer); this.scanTimer = null;
    const want = this.wanted ? this.addresses() : [];
    for (const [addr, srv] of this.servers) {
      if (!want.includes(addr)) { try { srv.close(); } catch (_) {} this.servers.delete(addr); this.log(`link: не слушаю ${addr}`); }
    }
    if (!this.wanted) { this.problem = null; this.emitState(); return; }
    this.problem = want.length ? null : "tailscale";
    for (const addr of want) if (!this.servers.has(addr)) this.listen(addr);
    const fast = this.now() - this.startedAt < this.scanDelays.window;
    const delay = !want.length || this.problem ? (fast ? this.scanDelays.fast : this.scanDelays.slow) : this.scanDelays.slow;
    this.scanTimer = setTimeout(() => this.reconcile(), delay);
    this.scanTimer.unref?.();
    this.emitState();
  }

  listen(addr) {
    const srv = http.createServer((req, res) => { res.writeHead(426, { Connection: "close" }); res.end(); });
    srv.on("upgrade", (req, socket, head) => this.accept(req, socket, head));
    srv.on("error", (e) => {
      this.servers.delete(addr);
      this.problem = portProblem(e.code, this.port);
      this.log(`link: порт ${this.port} на ${addr}: ${e.code}`);
      this.emitState();
    });
    srv.listen(this.port, addr, () => this.log(`link: слушаю ${addr}:${this.port}`));
    this.servers.set(addr, srv);
  }

  accept(req, socket, head) {
    // Только узлы Tailscale (в тестах — петля). Остальных — сразу закрыть, без ответа.
    if (!this.allowRemote(socket.remoteAddress)) { socket.destroy(); return; }
    let pending = 0;
    for (const x of this.sessions) if (!x.ready) pending++;
    if (pending >= (this.limits?.pending ?? MAX_PENDING)) { this.log("link: слишком много соединений без рукопожатия — закрываю"); socket.destroy(); return; }
    const ws = acceptUpgrade(req, socket, head, { path: P.PATH, maxMessage: P.MAX_FRAME });
    if (!ws) return;
    const s = { ws, serverNonce: P.newNonce(), hello: null, ready: false, lastSeen: this.now(), rtt: null, pings: new Map(),
      clipSync: null, acks: new Map(), address: String(socket.remoteAddress || "") };
    this.sessions.add(s);
    s.handshakeTimer = setTimeout(() => { if (!s.ready) this.fail(s, "timeout", "Рукопожатие не закончилось", P.CLOSE.timeout); }, this.timing.handshake);
    s.handshakeTimer.unref?.();
    // Ошибка в обработчике кадра (запись в буфер, файл) — в журнал; связь и процесс Share живут дальше.
    const guarded = (what, p) => Promise.resolve(p).catch((e) => this.log(`link: ошибка обработки ${what}: ${String((e && e.message) || e).slice(0, 200)}`));
    ws.on("text", (text) => guarded("кадра", this.onText(s, text)));
    ws.on("binary", (buf) => { s.lastSeen = this.now(); guarded("куска", this.onBinary(s, buf)); });
    ws.on("close", (code) => this.drop(s, code));
  }

  drop(s, code) {
    clearTimeout(s.handshakeTimer); clearInterval(s.pulse); clearInterval(s.statusTimer);
    if (this.senderSession === s) this.detachSender(s);
    // Файл (§7.2): очередь закрытой сессии больше не пишет — докачку ведёт новая сессия того же Mac.
    s.closed = true;
    s.file = null;
    const was = this.sessions.delete(s);
    // Общий буфер (§6.4, ревью #236): Mac ушёл, не прислав «выкл», — ПК выключается сам и забывает неотправленное.
    // И при отвязке (ready уже false), если пересчёт ещё не сделан.
    if (was) this.endClipSync(s);
    if (was && s.ready) {
      // Причина в журнал (тест беты 1690345: Mac видел «код 1000», а на ПК не было видно, кто и почему закрыл).
      const who = s.closeWhy || (s.ws.peerCloseCode != null ? "закрыл Mac" : code === 1006 || code == null ? "обрыв сети" : "закрыл ПК");
      this.log(`link: Mac «${s.hello?.name || "?"}» отключился (код ${code ?? "—"}, ${who})`);
      this.emitState();
    }
  }

  send(s, type, fields, id) { s.ws.send(P.encode(type, fields, id)); }

  fail(s, code, message, close, extra = {}) {
    this.send(s, "error", { code, message, ...extra });
    s.closeWhy = `ошибка ${code}`;
    s.ws.close(close);
  }

  clientMessage(s) { return P.message("client", s.hello.pub, this.identity.publicKey, s.hello.nonce, s.serverNonce); }

  async onText(s, text) {
    s.lastSeen = this.now();
    let f;
    try { f = P.decode(text); } catch (e) { return this.fail(s, "protocol", `Кадр не разобран: ${e.message}`, P.CLOSE.protocol); }
    switch (f.type) {
      case "hello": {
        if (s.hello) return;
        if (f.v < 1) return this.fail(s, "bad-version", "Версия протокола не поддерживается", P.CLOSE.protocol);
        const pub = P.fromB64u(f.pub);
        if (!pub || pub.length !== 32 || !P.fromB64u(f.nonce)) return this.fail(s, "protocol", "Нет ключа или nonce", P.CLOSE.protocol);
        // Имя Mac придёт в auth/pair, после проверки подписи ПК. caps Mac (§7.3: "files-in") — до 32 строк.
        const caps = Array.isArray(f.caps) ? f.caps.filter((c) => typeof c === "string" && c.length <= 32).slice(0, 32) : [];
        s.hello = { pub: f.pub, nonce: f.nonce, name: "Mac", caps };
        const sig = this.identity.sign(P.message("server", f.pub, this.identity.publicKey, f.nonce, s.serverNonce));
        // Без имени ПК и без «знаю ли этот ключ»: до проверки Mac этого никому не отдаём (§4).
        return this.send(s, "hello", { role: "pc", app: this.app, version: this.version, caps: P.CAPS,
          pub: this.identity.publicKey, nonce: s.serverNonce, sig });
      }
      case "auth": {
        if (!s.hello || s.ready) return this.fail(s, "protocol", "auth до hello", P.CLOSE.protocol);
        if (!this.store.isKnown(s.hello.pub)) return this.fail(s, "unknown-key", "Этот Mac не связан с ПК", P.CLOSE.auth);
        if (!P.verify(s.hello.pub, f.sig, this.clientMessage(s))) return this.fail(s, "bad-signature", "Подпись Mac не сходится", P.CLOSE.auth);
        s.hello.name = cleanName(f.name) || this.store.nameOf(s.hello.pub) || "Mac";
        return this.becomeReady(s);
      }
      case "pair": {
        if (!s.hello || s.ready) return this.fail(s, "protocol", "pair до hello", P.CLOSE.protocol);
        const msg = P.message("pair-mac", s.hello.pub, this.identity.publicKey, s.hello.nonce, s.serverNonce);
        const r = this.pairing.check(f.proof, msg);
        if (r === "closed") return this.fail(s, "pairing-closed", "На ПК не открыто «Связать с Mac» или код истёк", P.CLOSE.pairing);
        if (r === "burned") {
          this.log("link: код сгорел после 5 неверных попыток");
          this.fail(s, "code-burned", "Код сгорел — откройте «Связать с Mac» заново", P.CLOSE.pairing, { attemptsLeft: 0 });
          this.reconcile();
          return;
        }
        if (r !== "ok") return this.fail(s, "bad-code", "Неверный код", P.CLOSE.pairing, { attemptsLeft: r.badCode });
        if (!P.verify(s.hello.pub, f.sig, this.clientMessage(s))) return this.fail(s, "bad-signature", "Подпись Mac не сходится", P.CLOSE.auth);
        s.hello.name = cleanName(f.name) || "Mac";
        const code = this.pairing.complete();
        this.store.add(s.hello.pub, s.hello.name);
        this.log(`link: связан с Mac «${s.hello.name}», ключ ${P.fingerprint(s.hello.pub)}`);
        this.send(s, "paired", { proof: P.proof(code, P.message("pair-pc", s.hello.pub, this.identity.publicKey, s.hello.nonce, s.serverNonce)) });
        this.emit("paired", { pub: s.hello.pub, name: s.hello.name });
        return this.becomeReady(s);
      }
      case "ping": return s.ready ? this.send(s, "pong", { t: f.t }, f.id) : undefined;
      case "pong": {
        const sent = s.pings.get(f.id);
        if (sent !== undefined) { s.pings.delete(f.id); s.rtt = Math.max(0, this.now() - sent); this.emitState(); }
        return;
      }
      case "lock": {
        // Удалённые функции — только связанному Mac после ready (§6.1).
        if (!this.remoteAllowed(s)) return this.send(s, "error", { code: "not-paired", message: "Команда только от связанного Mac" });
        let error = null;
        try { error = await this.lockWindows(); } catch (e) { error = String(e && e.message || e); }
        this.log(`link: lock от «${s.hello.name}»: ${error ? "не вышло (" + error + ")" : "Windows заблокирована"}`);
        return this.send(s, "ack", error ? { ok: false, error } : { ok: true }, f.id);
      }
      case "restart":
      case "shutdown":
      case "sleep": {
        // §6.8: перезагрузка, выключение и сон по команде человека с Mac — только связанному Mac после ready (§6.1).
        // Решение 29.11 отменено только для таких ручных команд; выключение при пропаже света — у ViewPower.
        if (!this.remoteAllowed(s)) return this.send(s, "error", { code: "not-paired", message: "Команда только от связанного Mac" });
        const force = f.force === true;
        const what = `${f.type}${force ? " (принудительно)" : ""} от «${s.hello.name}»`;
        if (!this.powerEnabled()) {
          this.log(`link: ${what} — «Питание с Mac» выключено в «Функциях»`);
          return this.send(s, "ack", { ok: false, error: "disabled" }, f.id);
        }
        if (f.type !== "sleep" && !force && this.now() < this.powerBusyUntil) {
          this.log(`link: ${what} — выключение уже идёт`);
          return this.send(s, "ack", { ok: false, error: "busy" }, f.id);
        }
        let error = null;
        try { error = await this.powerControl(f.type, { force }); } catch (e) { error = String(e && e.message || e); }
        if (!error && f.type !== "sleep") this.powerBusyUntil = this.now() + 120000;
        const done = { restart: "Windows перезагружается", shutdown: "Windows выключается", sleep: "ПК засыпает" }[f.type];
        this.log(`link: ${what}: ${error ? "не вышло (" + error + ")" : done}`);
        return this.send(s, "ack", error ? { ok: false, error } : { ok: true }, f.id);
      }
      case "open-url": {
        // Удалённая функция (§6.1): только связанный Mac после ready. Ссылку проверяет openUrl (links.js).
        if (!this.remoteAllowed(s)) return this.send(s, "error", { code: "not-paired", message: "Команда только от связанного Mac" });
        let error = null;
        try { error = await this.openUrl(f.url); } catch (e) { error = String(e && e.message || e); }
        return this.send(s, "ack", error ? { ok: false, error } : { ok: true }, f.id);
      }
      case "clip-sync": {
        // Общий буфер (§6.4): Mac говорит, когда синхронизировать. Без него ПК свой буфер не отправляет и не читает.
        if (!this.remoteAllowed(s)) return;
        s.clipSync = { on: f.on === true, secrets: f.secrets === true };
        this.log(`link: общий буфер с «${s.hello.name}»: ${s.clipSync.on ? "вкл" : "выкл"}`);
        return this.onClipSync(this.clipState());
      }
      case "clip-text": {
        if (!this.remoteAllowed(s)) return this.send(s, "error", { code: "not-paired", message: "Команда только от связанного Mac" });
        let error = null;
        if (typeof f.text !== "string" || Buffer.byteLength(f.text, "utf8") > P.CLIP.maxTextBytes) error = "too-large";
        else if (this.clipOff()) { error = "off"; this.log(`link: текст от «${s.hello.name}» не положен — общий буфер выключен в MU Station`); }
        else if ((error = this.pausedClip())) this.log(`link: текст от «${s.hello.name}» не положен — буфер сейчас переносит RDP`);
        else { try { error = await this.receiveClipText(f.text); } catch (e) { error = String(e && e.message || e); } }
        return this.send(s, "ack", error ? { ok: false, error } : { ok: true }, f.id);
      }
      case "ack": {
        // Ответ Mac на clip-text / clip-image от ПК (§6.4).
        const waiting = s.acks.get(f.id);
        if (waiting) { s.acks.delete(f.id); waiting(f.ok === true ? null : String(f.error || "failed")); }
        return;
      }
      case "clip-image": {
        // Удалённые функции — только связанному Mac после ready (§6.1).
        if (!this.remoteAllowed(s)) return this.send(s, "error", { code: "not-paired", message: "Команда только от связанного Mac" });
        s.clip = null;
        const size = f.size, w = f.width, h = f.height;
        const okNumbers = [size, w, h].every((n) => Number.isInteger(n) && n > 0);
        if (!okNumbers || size > P.CLIP.maxBytes || w > P.CLIP.maxSide || h > P.CLIP.maxSide || typeof f.transfer !== "string") {
          return this.send(s, "ack", { ok: false, error: "too-large" }, f.id);
        }
        // Общий буфер выключен в MU Station: куски картинки не принимаем (без s.clip они отбрасываются), сразу `off`.
        if (this.clipOff()) {
          this.log(`link: картинка от «${s.hello.name}» не принята — общий буфер выключен в MU Station`);
          return this.send(s, "ack", { ok: false, error: "off" }, f.id);
        }
        s.clip = { id: f.id, transfer: f.transfer.toLowerCase(), size, sha256: String(f.sha256 || "").toLowerCase(), parts: [], got: 0 };
        return;
      }
      case "file-offer": {
        // Приём файлов — удалённая функция: только связанному Mac после ready (§6.1).
        if (!this.remoteAllowed(s)) return this.send(s, "file-cancel", { file: f.file, reason: "not-paired" });
        // Новое предложение — прежний файл этой сессии остаётся недокачанным (докачка позже).
        s.file = null;
        s.fileChain = (s.fileChain || Promise.resolve()).then(async () => {
          if (s.closed) return;
          const r = await this.files.offer(f, { pub: s.hello.pub });
          if (s.closed) return;
          if (r.cancel) return this.send(s, "file-cancel", { file: f.file, reason: r.cancel });
          s.file = r.state;
          // §7.2: у ПК с "files-drop" — ещё kind и folder (куда на самом деле ляжет файл).
          this.send(s, "file-accept", { file: f.file, offset: r.accept.offset, name: r.accept.name, kind: r.accept.kind,
            ...(r.accept.folder ? { folder: r.accept.folder } : {}) });
          if (r.state.got === r.state.size) for (const m of await this.files.finish(r.state)) { s.file = null; this.send(s, m.type, m.fields); }
        }).catch((e) => this.log(`link: файл: ${e && e.message}`));
        return;
      }
      case "file-target": {
        // §7.2 «Папка под курсором»: проба (без batch) или «бросили» (с batch — ПК запоминает папку пакета, и file-offer этого
        // пакета обрабатывается только после ответа). Только связанному Mac после ready (§6.1).
        if (!this.remoteAllowed(s)) return this.send(s, "error", { code: "not-paired", message: "Команда только от связанного Mac" });
        const batch = typeof f.batch === "string" && f.batch ? f.batch : null;
        const gate = this.targetGate(s, f, batch);
        const work = (async () => {
          let t = dropTarget.DEFAULT;
          let why = gate;
          if (!why) { let on = false; try { on = !!(await this.streamActive(s.address)); } catch (_) { on = false; } if (!on) why = "нет стрима Sunshine с этого Mac"; }
          if (!why) { try { t = (await this.dropTarget()) || dropTarget.DEFAULT; } catch (_) { t = dropTarget.DEFAULT; } }
          if (!dropTarget.KINDS.includes(t.kind)) t = dropTarget.DEFAULT;
          if (why && batch) this.log(`link: папка под курсором не спрошена (${why}) — «С Mac»`);
          if (batch) {
            await this.files.setBatchTarget(batch, t, { pub: s.hello.pub });
            this.log(`link: файлы от «${s.hello.name}» лягут в ${t.kind === "folder" ? `«${t.folder}»` : t.kind === "desktop" ? "«Рабочий стол»" : "«С Mac»"}`);
          }
          if (!s.closed) this.send(s, "file-target", { kind: t.kind, ...(t.kind === "folder" ? { folder: t.folder } : {}) }, f.id);
        })();
        const logged = work.catch((e) => this.log(`link: file-target: ${e && e.message}`));
        if (batch) s.fileChain = (s.fileChain || Promise.resolve()).then(() => logged);
        return;
      }
      case "file-accept":
      case "file-ack":
      case "file-done": {
        // Ответы Mac на файлы ПК → Mac (§7.3).
        if (!this.remoteAllowed(s) || this.senderSession !== s) return;
        this.sender.received(f);
        return;
      }
      case "file-cancel": {
        if (!this.remoteAllowed(s)) return;
        // Отказ Mac на исходящий файл (§7.3): сообщения о файле — к той передаче, где этот `file` известен.
        if (this.senderSession === s && this.sender.knows(f.file)) { this.sender.received(f); return; }
        s.fileChain = (s.fileChain || Promise.resolve()).then(async () => {
          if (s.file && s.file.file === f.file) { await this.files.cancel(s.file); s.file = null; }
          // Отменили без связи — Mac говорит после переподключения: недокачанное по ключу (§7.2).
          else if (f.sha256 && Number.isSafeInteger(Number(f.size))) await this.files.cancelKey(f.sha256, f.size);
        }).catch((e) => this.log(`link: файл: ${e && e.message}`));
        return;
      }
      case "unpair": {
        if (!this.remoteAllowed(s)) return;
        this.log(`link: Mac «${s.hello.name}» отвязал этот ПК`);
        this.store.remove(s.hello.pub);
        s.ready = false;
        if (this.senderSession === s || !this.store.hasPairs) { if (this.senderSession === s) this.senderSession = null; this.sender.abort("not-paired"); this.emit("sender"); }
        // Общий буфер — выключить сразу, не дожидаясь закрытия (ревью #236b).
        this.endClipSync(s);
        s.closeWhy = "Mac отвязал ПК";
        s.ws.close(P.CLOSE.normal);
        this.emit("unpaired", { pub: s.hello.pub });
        return this.reconcile();
      }
      default:
        // Незнакомые типы (новая версия Mac) и не к месту пришедшие — молча мимо, связь не рвётся.
        return;
    }
  }

  /** Кусок картинки буфера (§6.2): по порядку и без пропусков; собрали size — sha256, подпись PNG, буфер Windows, ack. */
  async onBinary(s, buf) {
    const c = s.clip;
    const chunk = P.decodeChunk(buf);
    if (chunk && chunk.kind === P.CHUNK.kindFile) {
      if (!this.remoteAllowed(s)) return;
      // Куски файла — строго по очереди: запись на диск асинхронная.
      const data = Buffer.from(chunk.data);
      s.fileChain = (s.fileChain || Promise.resolve()).then(async () => {
        const st = s.file;
        if (s.closed || !st || st.file !== chunk.transfer) return;
        for (const m of await this.files.chunk(st, { offset: chunk.offset, data })) {
          if (m.type !== "file-ack") s.file = null;
          this.send(s, m.type, m.fields);
        }
      }).catch((e) => this.log(`link: файл: ${e && e.message}`));
      return;
    }
    if (!c || !chunk || chunk.kind !== P.CHUNK.kindClip || chunk.transfer !== c.transfer || !this.remoteAllowed(s)) return;
    if (chunk.offset !== c.got || c.got + chunk.data.length > c.size) {
      s.clip = null;
      return this.send(s, "ack", { ok: false, error: "bad-image" }, c.id);
    }
    c.parts.push(Buffer.from(chunk.data));
    c.got += chunk.data.length;
    if (c.got < c.size) return;
    s.clip = null;
    const png = Buffer.concat(c.parts);
    const sha = require("crypto").createHash("sha256").update(png).digest("hex");
    if (sha !== c.sha256 || !png.subarray(0, 8).equals(P.CLIP.png)) return this.send(s, "ack", { ok: false, error: "bad-image" }, c.id);
    // Буфер переносит RDP с этого Mac (§6.6): картинку принесёт RDP. Отвечаем ok, а не `off`: clip-image — это и
    // «снимок → в буфер ПК» (§6.2), и на `off` Mac показал бы «Снимок не попал в буфер ПК» на каждый снимок (ревью #273).
    if (this.pausedClip()) {
      this.log(`link: картинка от «${s.hello.name}» (${png.length} байт) — буфер переносит RDP, в буфер Windows не кладу`);
      return this.send(s, "ack", { ok: true }, c.id);
    }
    let error = null;
    try { error = await this.writeClipboardImage(png); } catch (e) { error = String(e && e.message || e); }
    this.log(`link: картинка от «${s.hello.name}» (${png.length} байт): ${error ? "не положена (" + error + ")" : "в буфере Windows"}`);
    this.send(s, "ack", error ? { ok: false, error } : { ok: true }, c.id);
  }

  remoteAllowed(s) { return !!(s.ready && s.hello && this.store.isKnown(s.hello.pub)); }

  /**
   * §7.2: можно ли спрашивать курсор. null — можно (дальше — идёт ли стрим); строка — почему нет (ответ «default» без
   * вопроса помощнику). Приём выключен; нет `drag`; проб больше 4 в секунду; `batch` без пробы этого `drag` за 5 с.
   */
  targetGate(s, f, batch) {
    const now = this.now();
    s.targetTimes = (s.targetTimes || []).filter((t) => now - t < 1000);
    s.drags = s.drags || new Map();
    for (const [k, t] of s.drags) if (now - t > TARGET.dragMs) s.drags.delete(k);
    const drag = typeof f.drag === "string" && /^[0-9a-f-]{8,64}$/i.test(f.drag) ? f.drag.toLowerCase() : null;
    let enabled = true;
    try { enabled = this.files.enabled(); } catch (_) { enabled = false; }
    if (!enabled) return "приём выключен";
    if (!drag) return "без drag";
    if (!batch) {
      if (s.targetTimes.length >= TARGET.probesPerSec) return "проб больше 4 в секунду";
      s.targetTimes.push(now);
      s.drags.set(drag, now);
      if (s.drags.size > 32) s.drags.delete(s.drags.keys().next().value);
      return null;
    }
    const seen = s.drags.get(drag);
    if (!(seen !== undefined && now - seen <= TARGET.dragMs)) return "нет свежей пробы этого перетаскивания";
    return null;
  }

  // MARK: файлы ПК → Mac (§7.3)

  /** Порт подключения для FileSender: отправка текста и кусков этого сеанса. */
  senderPort(s) {
    return { caps: s.hello?.caps || [], name: s.hello?.name || "Mac",
      send: (type, fields, id) => { if (!s.closed && s.ready) this.send(s, type, fields, id); },
      sendBinary: (buf, sent) => { if (s.closed || !s.ready) return setImmediate(() => sent(new Error("closed"))); s.ws.sendBinary(buf, sent); } };
  }

  /** Mac готов: отправка идёт через последнее готовое подключение (новое того же Mac заменяет старое). */
  attachSender(s) {
    this.senderSession = s;
    try { this.sender.linkUp(this.senderPort(s)); } catch (e) { this.log(`link: файлы на Mac: ${e && e.message}`); }
    this.emit("sender");
  }

  detachSender(s) {
    if (this.senderSession !== s) return;
    this.senderSession = null;
    // Другой готовый Mac на связи — дальше через него, иначе ждём переподключения.
    const other = [...this.sessions].find((x) => x !== s && x.ready && !x.closed && this.remoteAllowed(x));
    if (other) this.attachSender(other);
    else { try { this.sender.linkDown(); } catch (_) {} this.emit("sender"); }
  }

  /** Состояние отправки для окна: Mac на связи, принимает ли файлы, идёт ли пакет. */
  senderState() {
    const s = this.senderSession;
    return { online: !!s, name: s?.hello?.name || "", accepts: this.sender.macAccepts, busy: this.sender.busy };
  }

  /** Отправить файлы (уже собранные collect) на Mac. Строка — почему нельзя: "busy", "not-paired". */
  sendFiles(items) {
    if (!this.store.hasPairs) return "not-paired";
    if (this.sender.busy) return "busy";
    this.sender.start(items, { mac: this.senderSession?.hello?.name || "" });
    return null;
  }

  becomeReady(s) {
    s.ready = true;
    clearTimeout(s.handshakeTimer);
    // Новое подключение того же Mac заменяет старое.
    for (const other of this.sessions) {
      if (other !== s && other.ready && other.hello?.pub === s.hello.pub) { other.ready = false; other.closeWhy = "новое соединение того же Mac"; other.ws.close(P.CLOSE.replaced); }
    }
    this.send(s, "ready", { name: this.store.name });
    this.send(s, "status", this.status());
    s.pulse = setInterval(() => {
      if (this.now() - s.lastSeen > this.timing.silence) { s.closeWhy = "Mac молчит"; s.ws.close(P.CLOSE.timeout); return; }
      const id = P.newId();
      s.pings.set(id, this.now());
      if (s.pings.size > 8) s.pings.delete(s.pings.keys().next().value);
      this.send(s, "ping", { t: this.now() }, id);
    }, this.timing.ping);
    s.pulse.unref?.();
    s.statusTimer = setInterval(() => this.send(s, "status", this.status()), this.timing.status);
    s.statusTimer.unref?.();
    this.attachSender(s);
    this.log(`link: на связи с Mac «${s.hello.name}»`);
    this.emitState();
  }

  status() {
    let power, extra = null;
    try { power = this.powerNow(); } catch (_) { power = null; }
    try { extra = this.extraStatus(); } catch (_) { extra = null; }
    const out = { name: this.store.name, os: this.osName, uptime: this.uptime(), app: this.app, version: this.version,
      power: power || { source: "unknown", percent: null, minutesLeft: null } };
    // Только новые поля (§6.6): поставщик не может подменить имя, версию или питание.
    for (const key of P.SERVER_STATUS_FIELDS) if (extra && extra[key] && typeof extra[key] === "object") out[key] = extra[key];
    return out;
  }

  pausedClip() { try { return this.clipPaused() || null; } catch (_) { return null; } }
  clipOff() { try { return !!this.clipDisabled(); } catch (_) { return false; } }

  /** Mac на связи (для правил RDP, server/rules.js): имя и адрес Tailscale. */
  peers() {
    return [...this.sessions].filter((s) => s.ready && s.hello).map((s) => ({ name: String(s.hello.name || ""), address: s.address }));
  }

  // MARK: общий буфер ПК → Mac (§6.4)

  /** Общий буфер включён хотя бы у одного Mac на связи: { on, secrets }. */
  clipState() {
    const on = [...this.sessions].filter((s) => s.ready && s.clipSync?.on && this.remoteAllowed(s));
    return { on: on.length > 0, secrets: on.some((s) => s.clipSync.secrets) };
  }

  /** Сеанс больше не участвует в общем буфере (закрыт или отвязан): если он был «вкл» — пересчитать и сообщить. */
  endClipSync(s) {
    if (!s.clipSync?.on) return;
    s.clipSync = null;
    this.onClipSync(this.clipState());
  }

  clipTargets() { return [...this.sessions].filter((s) => s.ready && s.clipSync?.on && this.remoteAllowed(s)); }

  waitAck(s, id, ms) {
    return new Promise((resolve) => {
      const timer = setTimeout(() => { s.acks.delete(id); resolve("no-answer"); }, ms);
      timer.unref?.();
      s.acks.set(id, (error) => { clearTimeout(timer); resolve(error); });
    });
  }

  /** Текст из буфера Windows → Mac. null — Mac положил; "not-connected" — Mac не на связи (уйдёт последнее после возвращения). */
  async sendClipText(text) {
    const targets = this.clipTargets();
    if (!targets.length) return "not-connected";
    const results = await Promise.all(targets.map((s) => {
      const id = P.newId();
      const wait = this.waitAck(s, id, this.ackTimeout.text);
      this.send(s, "clip-text", { text }, id);
      return wait;
    }));
    return results.find((r) => r) || null;
  }

  /** Картинка (PNG) из буфера Windows → Mac: clip-image и куски вида 2, как Mac → ПК (§6.2). */
  async sendClipImage(png, width = 0, height = 0) {
    const targets = this.clipTargets();
    if (!targets.length) return "not-connected";
    if (!png.subarray(0, 8).equals(P.CLIP.png) || png.length > P.CLIP.maxBytes) return "bad-image";
    const sha = require("crypto").createHash("sha256").update(png).digest("hex");
    const results = await Promise.all(targets.map(async (s) => {
      const id = P.newId();
      const transfer = require("crypto").randomUUID();
      const wait = this.waitAck(s, id, this.ackTimeout.image);
      this.send(s, "clip-image", { transfer, size: png.length, sha256: sha, width, height }, id);
      for (let off = 0; off < png.length; off += P.CHUNK.maxData) {
        if (!s.ready) break;
        s.ws.sendBinary(P.encodeChunk(P.CHUNK.kindClip, transfer, off, png.subarray(off, off + P.CHUNK.maxData)));
      }
      return wait;
    }));
    return results.find((r) => r) || null;
  }

  /** `status` всем Mac на связи сразу (смена питания ДБЖ, §6.3). */
  pushStatus() {
    for (const s of this.sessions) if (s.ready) this.send(s, "status", this.status());
  }

  // MARK: управление из окна и трея

  openPairing() {
    const code = this.pairing.open();
    clearTimeout(this.pairTimer);
    this.pairTimer = setTimeout(() => this.reconcile(), this.pairing.expires - this.now() + 50);
    this.pairTimer.unref?.();
    this.log("link: открыто «Связать с Mac»");
    this.reconcile();
    return code;
  }

  closePairing() { this.pairing.close(); this.reconcile(); }

  /** «Отвязать» на ПК: Mac на связи получает unpair, ключ забывается, удалённые функции снова выключены. */
  unpair(pub) {
    this.store.remove(pub);
    // Пакет этому Mac (или ждущий связи, а связанных Mac больше нет) — не отправить.
    if (this.senderSession?.hello?.pub === pub || !this.store.hasPairs) {
      if (this.senderSession?.hello?.pub === pub) this.senderSession = null;
      this.sender.abort("not-paired"); this.emit("sender");
    }
    this.emit("unpaired", { pub });
    for (const s of this.sessions) {
      if (s.hello?.pub === pub) {
        if (s.ready) this.send(s, "unpair", {});
        s.ready = false;
        this.endClipSync(s);
        s.closeWhy = "отвязан на ПК";
        s.ws.close(P.CLOSE.normal);
      }
    }
    this.log(`link: отвязан Mac ${P.fingerprint(pub)}`);
    this.reconcile();
  }

  /** «Имя этого ПК» в настройках: связанные Mac получают новое имя сразу. */
  rename(name) {
    const n = this.store.setName(name);
    this.pushStatus();
    this.emitState();
    return n;
  }

  get state() {
    const online = new Map();
    for (const s of this.sessions) if (s.ready) online.set(s.hello.pub, s.rtt);
    return {
      name: this.store.name,
      // Ключ ПК создаётся лениво: без связи и без окна связывания его не трогаем.
      fingerprint: this.wanted || this.store.hasPairs ? P.fingerprint(this.identity.publicKey) : null,
      port: this.port,
      listening: [...this.servers.keys()],
      problem: this.problem,
      pairing: { open: this.pairing.isOpen, code: this.pairing.isOpen ? this.pairing.code : null, secondsLeft: this.pairing.secondsLeft,
        ended: this.pairing.ended },
      macs: this.store.macs.map((m) => ({ ...m, fingerprint: P.fingerprint(m.pub), online: online.has(m.pub), rtt: online.get(m.pub) ?? null })),
    };
  }

  emitState() { this.emit("state", this.state); }
}

module.exports = { LinkServer, portProblem, MAX_PENDING, SCAN_FAST_MS, SCAN_FAST_WINDOW_MS, SCAN_SLOW_MS };
