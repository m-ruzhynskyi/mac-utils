"use strict";
// MU Link, сторона ПК (docs/mu-link-protocol.md): слушает только на адресах Tailscale и только когда это нужно (есть
// связанный Mac или открыто «Связать с Mac»). Сопряжение кодом, подписи при каждом подключении, пульс, status, lock → ack.
// Удалённые функции — только связанному Mac после `ready` (§6.1). Логика без Electron: тесты — node --test с двойником Mac.
const http = require("http");
const os = require("os");
const { isUtf8 } = require("buffer");
const { EventEmitter } = require("events");
const P = require("./protocol");
const { acceptUpgrade } = require("./ws");
const { Pairing } = require("./pairing");
const S2 = require("./session2");
const cpace = require("./cpace");
const { cleanName } = require("./store");
const { FileReceiver } = require("./files");
const { FileSender } = require("./files-out");
const dropTarget = require("./drop-target");
const i18n = require("../i18n");

const STATUS_EVERY_MS = 30000;
// §7.2: проба того же `drag` — не раньше чем за 5 с до `file-target` с `batch`; проб — не больше 4 в секунду.
const TARGET = { dragMs: 5000, probesPerSec: 4 };
// Одновременно не больше 16 соединений без законченного рукопожатия (каждое держит сокет до 3 с).
const MAX_PENDING = 16;
// Аудит F3–F5: до входа (ready) кадр не больше 4 КБ (hello/auth/pair — сотни байт), очередь отправки — 64 КБ;
// после входа — кадр 1 МиБ, очередь до 80 МиБ (картинка буфера до 32 МиБ уходит кусками разом; две — с запасом).
const PRE_AUTH = { maxFrame: 4096, maxQueued: 64 * 1024 };
const READY_QUEUE = 2 * P.CLIP.maxBytes + 16 * 1024 * 1024;
// Аудит F4: с одного адреса не больше 3 соединений без входа (новое вытесняет самое старое), сокетов (и без HTTP) —
// не больше 4 (адресу, с которого уже входил связанный Mac, — 8); всего 64, из них 8 — только для адресов связанных Mac.
// Заголовки HTTP — за 3 с.
const CONN = { perAddress: 3, socketsPerAddress: 4, socketsPerKnown: 8, sockets: 64, reserved: 8, headersMs: 3000 };
// Аудит F14: картинка в буфер Windows — размер из заголовка PNG (IHDR), не из сообщения: не больше 16384 по стороне и
// 64 Мпикс (иначе «бомба» до 32 МиБ раздуется в гигабайты).
const MAX_PIXELS = 64 * 1000 * 1000;
// Аудит F6: файл пар не записался — повтор раз в 5 с, пока не выйдет.
const STORE_RETRY_MS = 5000;
/** Тексты отказов сопряжения (В2.7): Mac показывает свои строки по коду, эти — для старых версий и журнала. */
const PAIRING_TEXT = {
  "pairing-closed": "На ПК не открыто «Связать с Mac» или код истёк",
  "code-burned": "Код сгорел — откройте «Связать с Mac» заново",
  "rate-limited": "Слишком много попыток с этого адреса — откройте «Связать с Mac» заново",
  busy: "Уже идёт другое сопряжение",
};
const OLD_MAC_TEXT = "ПК не принимает старую Mac Utils — обновите Mac Utils";
/** caps Mac (§7.3: "files-in") — до 32 строк. */
function macCaps(f) { return Array.isArray(f.caps) ? f.caps.filter((c) => typeof c === "string" && c.length <= 32).slice(0, 32) : []; }
// До входа обрабатываются только эти кадры (аудит F3, F5).
const PRE_AUTH_TYPES = new Set(["hello", "auth", "pair"]);
// Команды до входа: один отказ `not-paired` (§6.1) на соединение, без чужих полей; остальное — молча мимо.
const COMMANDS = new Set(["lock", "restart", "shutdown", "sleep", "open-url", "clip-text", "clip-image", "file-target", "file-offer"]);

/** `::ffff:100.1.2.3` → `100.1.2.3`, нижний регистр: один адрес — один счётчик. */
function addrKey(a) { let x = String(a || "").toLowerCase(); if (x.startsWith("::ffff:")) x = x.slice(7); return x; }

/** Ширина и высота из IHDR PNG (он всегда первый, 13 байт); null — не PNG. */
function pngSize(png) {
  if (png.length < 33 || !png.subarray(0, 8).equals(P.CLIP.png) || png.readUInt32BE(8) !== 13
    || png.subarray(12, 16).toString("latin1") !== "IHDR") return null;
  const width = png.readUInt32BE(16), height = png.readUInt32BE(20);
  return width > 0 && height > 0 ? { width, height } : null;
}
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
    // Файлы ключа и пар (аудит F12): null | "plain" | "locked" | "broken" — предупреждение в окне и трее.
    this.storage = typeof o.storage === "function" ? o.storage : () => o.storage || null;
    // Старые Mac, которым отказано: ключ → "downgrade" (пара уже была на v2) | "refused" (старые не пускаются).
    this.oldMacs = new Map();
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
    this.limits = { pending: MAX_PENDING, ...CONN, ...(o.limits || {}) };
    this.timing = { handshake: P.HANDSHAKE_MS, pairing: P.PAIRING_MS, silence: P.SILENCE_MS, ping: PING_EVERY_MS, status: STATUS_EVERY_MS, storeRetry: STORE_RETRY_MS,
      ...(o.timing || {}) };
    // Все принятые сокеты (и до HTTP, аудит F4): сокет → { key, at } в порядке прихода.
    this.sockets = new Map();
    // Аудит F6: повтор записи файла пар.
    this.storeTimer = null;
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
    clearTimeout(this.storeTimer); this.storeTimer = null;
    for (const s of this.sessions) { s.closeWhy = this.stopWhy || "Share выключает MU Link (выход)"; this.drop(s, P.CLOSE.normal); s.ws.close(P.CLOSE.normal); }
    this.sessions.clear();
    for (const srv of this.servers.values()) try { srv.close(); } catch (_) {}
    this.servers.clear();
    // Выход: последняя попытка записать отвязку (аудит F6), иначе после запуска ключ снова был бы известен.
    if (this.store.dirty && !this.store.save()) this.log(`link: файл пар не записан и при выходе (${this.store.error})`);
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
    // Аудит F4: заголовки HTTP — за 3 с (проверка раз в 0,5 с, а не раз в 30 с по умолчанию), сокетов — не больше 64.
    const srv = http.createServer({ headersTimeout: this.limits.headersMs, requestTimeout: this.limits.headersMs,
      connectionsCheckingInterval: 500 }, (req, res) => { res.writeHead(426, { Connection: "close" }); res.end(); });
    // Общий предел держит admitSocket (вытесняет чужих); этот — запасной, с местом на ещё не закрытые вытесненные.
    srv.maxConnections = this.limits.sockets + this.limits.reserved;
    srv.on("connection", (socket) => this.admitSocket(socket));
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

  /** Адрес связанного Mac (с него он входил)? Таким — больше сокетов и зарезервированные места. */
  isKnownAddress(key) { return this.store.knowsAddress(key); }

  /**
   * Новый TCP-сокет (ещё до HTTP, аудит F4). С адреса — не больше 4 (связанному Mac — 8), всего 64, последние 8 — только
   * адресам связанных Mac. Мест нет — вытесняется самый старый сокет без входа: с этого же адреса или, если занято
   * всё, чужой. Готовые сеансы не вытесняются.
   */
  admitSocket(socket) {
    if (!this.allowRemote(socket.remoteAddress)) { socket.destroy(); return; }
    const key = addrKey(socket.remoteAddress);
    const known = this.isKnownAddress(key);
    const ready = new Set([...this.sessions].filter((s) => s.ready).map((s) => s.ws.socket));
    const waiting = [...this.sockets].filter(([x]) => !ready.has(x));
    const mine = [...this.sockets.values()].filter((x) => x.key === key).length;
    const crowdedHere = mine >= (known ? this.limits.socketsPerKnown : this.limits.socketsPerAddress);
    const crowded = this.sockets.size >= this.limits.sockets - (known ? 0 : this.limits.reserved);
    if (crowdedHere || crowded) {
      this.noteCrowd(key);
      const victim = waiting.find(([, x]) => (crowdedHere ? x.key === key : !this.isKnownAddress(x.key)));
      if (!victim) { socket.destroy(); return; }
      this.sockets.delete(victim[0]);
      victim[0].destroy();
    }
    this.sockets.set(socket, { key, at: this.now() });
    socket.once("close", () => this.sockets.delete(socket));
  }

  /** В журнал — не чаще раза в минуту: поток подключений не должен забить и его. */
  noteCrowd(key) {
    if (this.crowdAt !== undefined && this.now() - this.crowdAt < 60000) return;
    this.crowdAt = this.now();
    this.log(`link: слишком много подключений без входа (последнее — ${key}) — закрываю лишние`);
  }

  accept(req, socket, head) {
    // Только узлы Tailscale (в тестах — петля). Остальных — сразу закрыть, без ответа.
    if (!this.allowRemote(socket.remoteAddress)) { socket.destroy(); return; }
    const key = addrKey(socket.remoteAddress);
    // Аудит F4: с этого адреса уже 3 соединения без входа — вытесняется самое старое из них (новое — скорее настоящий
    // Mac, который переподключается). Всего 16 — вытесняется самое старое с адреса, где связанный Mac не входил;
    // таких нет, а новый адрес тоже чужой — новое закрыть.
    const pending = [...this.sessions].filter((x) => !x.ready && !x.closed);
    const fromHere = pending.filter((x) => addrKey(x.address) === key);
    if (fromHere.length >= this.limits.perAddress) this.evict(fromHere[0]);
    else if (pending.length >= this.limits.pending) {
      const stranger = pending.find((x) => !this.isKnownAddress(addrKey(x.address)));
      if (stranger) this.evict(stranger);
      else if (this.isKnownAddress(key)) this.evict(pending[0]);
      else { this.noteCrowd(key); socket.destroy(); return; }
    }
    const ws = acceptUpgrade(req, socket, head, { path: P.PATH, maxMessage: PRE_AUTH.maxFrame,
      setup: (c) => { c.allowFragments = false; c.maxQueued = PRE_AUTH.maxQueued; } });
    if (!ws) return;
    const s = { ws, serverNonce: null, hello: null, v2: null, ready: false, lastSeen: this.now(), rtt: null, pings: new Map(),
      clipSync: null, acks: new Map(), address: String(socket.remoteAddress || "") };
    this.sessions.add(s);
    s.since = this.sockets.get(socket)?.at ?? this.now();
    this.armHandshake(s, this.timing.handshake);
    // Ошибка в обработчике кадра (запись в буфер, файл) — в журнал; связь и процесс Share живут дальше.
    const guarded = (what, p) => Promise.resolve(p).catch((e) => this.log(`link: ошибка обработки ${what}: ${String((e && e.message) || e).slice(0, 200)}`));
    ws.on("text", (text, raw) => guarded("кадра", this.onText(s, text, raw)));
    ws.on("binary", (buf) => {
      if (s.v2) return guarded("записи", this.onRecord(s, buf));
      s.lastSeen = this.now();
      guarded("куска", this.onBinary(s, buf));
    });
    ws.on("close", (code) => this.drop(s, code));
  }

  /** Срок входа — от TCP-подключения, а не заново после заголовков HTTP. */
  armHandshake(s, ms) {
    clearTimeout(s.handshakeTimer);
    s.handshakeTimer = setTimeout(() => { if (!s.ready) this.fail(s, "timeout", "Рукопожатие не закончилось", P.CLOSE.timeout); },
      Math.max(0, ms - (this.now() - s.since)));
    s.handshakeTimer.unref?.();
  }

  /** Вытеснить соединение без входа (аудит F4): закрыть сразу, место — новому. */
  evict(s) {
    s.closeWhy = "вытеснено новым подключением";
    this.sessions.delete(s);
    s.closed = true;
    clearTimeout(s.handshakeTimer);
    this.pairingFailed(s);
    s.ws.destroy();
  }

  drop(s, code) {
    clearTimeout(s.handshakeTimer); clearInterval(s.pulse); clearInterval(s.statusTimer);
    if (this.senderSession === s) this.detachSender(s);
    // Файл (§7.2): очередь закрытой сессии больше не пишет — докачку ведёт новая сессия того же Mac.
    s.closed = true;
    s.file = null;
    this.pairingFailed(s);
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

  send(s, type, fields, id) {
    if (!s.v2) return s.ws.send(P.encode(type, fields, id));
    this.sendRecord(s, S2.RECORD.text, Buffer.from(P.encode(type, fields, id, P.VERSION_2)));
  }

  /** Двоичный кадр §7.1: в v2 — внутри записи. */
  sendChunk(s, buf, sent) {
    if (!s.v2) return s.ws.sendBinary(buf, sent);
    this.sendRecord(s, S2.RECORD.chunk, buf, sent);
  }

  sendRecord(s, kind, plain, sent) {
    // Счётчик исчерпан (недостижимо на деле) — переподключиться с новыми ключами.
    if (s.v2.channel.exhausted) { if (sent) setImmediate(() => sent(new Error("closed"))); s.closeWhy = "счётчик записей"; return s.ws.close(P.CLOSE.normal); }
    s.ws.sendBinary(s.v2.channel.seal(kind, plain), sent);
  }

  fail(s, code, message, close, extra = {}) {
    if (s.failed || s.closed) return;
    // Любой отказ посреди сопряжения — попытка сгорела, место для следующего свободно.
    this.pairingFailed(s);
    this.send(s, "error", { code, message, ...extra });
    s.closeWhy = `ошибка ${code}`;
    s.failed = true;
    s.ws.close(close);
  }

  clientMessage(s) { return P.message("client", s.hello.pub, this.identity.publicKey, s.hello.nonce, s.serverNonce); }

  // MARK: версия 2 (docs/mu-link-protocol.md, «Версия 2»)

  /** hello v2: ответить своим hello, вывести ключи и доказать ключ ПК (pc-auth). Дальше всё — только записями. */
  hello2(s, f, raw) {
    const bad = (why) => { s.ws.send(P.encode("error", { code: "bad-handshake", message: why }, undefined, P.VERSION_2)); s.failed = true; s.closeWhy = "ошибка bad-handshake"; s.ws.close(P.CLOSE.auth); };
    const kx = P.bytes(f.kx, 32);
    if (f.role !== "mac" || !P.bytes(f.pub, 32) || !P.bytes(f.nonce, 32) || !kx) return bad("Нет ключа, nonce или kx");
    const own = S2.newKx();
    // Отражение: вернули наши же ключи.
    if (f.pub === this.identity.publicKey || kx.equals(own.publicKey)) return bad("Свои же ключи");
    const secret = S2.dh(own.privateKey, kx);
    if (!secret) return bad("Негодный kx");
    s.hello = { pub: f.pub, nonce: f.nonce, name: "Mac", caps: macCaps(f) };
    const hs = new S2.Handshake();
    const text = P.encode("hello", { role: "pc", app: this.app, version: this.version, caps: P.CAPS_V2,
      pub: this.identity.publicKey, nonce: P.newNonce(), kx: P.b64u(own.publicKey) }, undefined, P.VERSION_2);
    hs.add(raw);
    hs.add(Buffer.from(text));
    hs.begin(secret);
    s.ws.send(text);
    s.v2 = { hs, channel: hs.channel("hs", "pc"), stage: "auth", pake: null, th: null };
    const sig = this.identity.sign2(S2.LABEL.pc, hs.th);
    this.sendHandshake(s, "pc-auth", { sig: P.b64u(sig), fin: P.b64u(hs.finMac("pc", hs.th, sig)) });
  }

  /** Сообщение рукопожатия ПК: в журнал — те же байты, что уходят под печатью. */
  sendHandshake(s, type, fields) {
    const text = Buffer.from(P.encode(type, fields, undefined, P.VERSION_2));
    s.v2.hs.add(text);
    this.sendRecord(s, S2.RECORD.text, text);
  }

  /** Принятая запись. Расшифровка — сразу, в порядке прихода; не сошлась — данные не используются, связь рвётся. */
  onRecord(s, buf) {
    if (s.failed || s.closed) return;
    const rec = s.v2.channel.open(buf);
    if (!rec || (rec.kind === S2.RECORD.chunk && !s.ready) || (rec.kind === S2.RECORD.text && !isUtf8(rec.data))) return this.badRecord(s);
    s.lastSeen = this.now();
    if (rec.kind === S2.RECORD.chunk) return this.onBinary(s, rec.data);
    let f;
    try { f = P.decode(rec.data.toString("utf8")); } catch (e) { return this.fail(s, "protocol", `Кадр не разобран: ${e.message}`, P.CLOSE.protocol); }
    return s.ready ? this.onFrame(s, f) : this.onHandshake(s, f, rec.data);
  }

  badRecord(s) {
    this.log(`link: запись не принята (адрес ${addrKey(s.address)}) — закрываю соединение`);
    this.fail(s, "bad-record", "Запись не принята", P.CLOSE.protocol);
  }

  onHandshake(s, f, raw) {
    const v = s.v2;
    if (f.type === "pake-a" && v.stage === "auth") return this.onPakeA(s, f, raw);
    if (f.type === "mac-auth") return this.onMacAuth(s, f, raw);
    if (f.type === "error") {
      // Mac отказал: pc-auth или tag_pc не сошлись. Текст Mac в журнал не идёт — он ещё не проверен.
      s.failed = true;
      s.closeWhy = "Mac прервал рукопожатие";
      const close = v.pake ? P.CLOSE.pairing : P.CLOSE.auth;
      this.pairingFailed(s);
      return s.ws.close(close);
    }
    return this.fail(s, "bad-handshake", "Сообщение не по порядку", P.CLOSE.auth);
  }

  /** Сопряжение: Ya → Yb и tag_pc. Попытка тратится здесь, до ответа. */
  onPakeA(s, f, raw) {
    const v = s.v2, address = addrKey(s.address);
    const refusal = this.pairing.refusal(address);
    if (refusal) return this.fail(s, refusal, PAIRING_TEXT[refusal], P.CLOSE.pairing, refusal === "code-burned" ? { attemptsLeft: 0 } : {});
    const sid = v.hs.th, Ya = P.bytes(f.Y, 32);
    const g = S2.pakeGenerator(this.pairing.code, P.fromB64u(s.hello.pub), P.fromB64u(this.identity.publicKey), sid);
    const yb = cpace.sampleScalar();
    const K = Ya && cpace.scalarMultVfy(yb, Ya);
    if (!K) return this.fail(s, "bad-handshake", "Негодная точка", P.CLOSE.auth);
    const Yb = cpace.scalarMult(yb, g);
    yb.fill(0);
    const thA = v.hs.add(raw);
    const keys = S2.pakeKeys(sid, K, Ya, Yb, thA);
    K.fill(0);
    const ticket = this.pairing.begin(address);
    v.pake = { keys, ticket };
    v.stage = "tag";
    this.armHandshake(s, this.timing.pairing);
    this.sendHandshake(s, "pake-b", { Y: P.b64u(Yb), tag: P.b64u(S2.tagPc(keys, thA, Yb)), attemptsLeft: ticket.left });
  }

  /** Последнее слово Mac. Ответ — любой, и ошибка — идёт уже ключами ap. */
  onMacAuth(s, f, raw) {
    const v = s.v2, th = v.hs.th;
    const sig = P.bytes(f.sig, 64), fin = P.bytes(f.fin, 32);
    const finOk = !!sig && S2.same(fin, v.hs.finMac("mac", th, sig));
    v.th = v.hs.add(raw);
    v.channel = v.hs.channel("ap", "pc");
    v.hs.wipe();
    // Аудит F8: сначала подпись, потом список ключей.
    if (!finOk || !P.verifyBytes(s.hello.pub, sig, S2.signed(S2.LABEL.mac, th))) return this.fail(s, "bad-signature", "Подпись Mac не сходится", P.CLOSE.auth);
    if (v.pake) {
      const { keys, ticket } = v.pake;
      if (!S2.same(P.bytes(f.tag, 32), S2.tagMac(keys, th))) {
        return ticket.left > 0 ? this.fail(s, "bad-code", "Неверный код", P.CLOSE.pairing, { attemptsLeft: ticket.left })
          : this.fail(s, "code-burned", PAIRING_TEXT["code-burned"], P.CLOSE.pairing, { attemptsLeft: 0 });
      }
      // Пока шло сопряжение, окно закрыли или открыли новый код.
      if (!this.pairing.complete(ticket)) return this.fail(s, "pairing-closed", PAIRING_TEXT["pairing-closed"], P.CLOSE.pairing);
      v.pake = null;
      s.hello.name = cleanName(f.name) || "Mac";
      this.store.add(s.hello.pub, s.hello.name);
      this.log(`link: связан с Mac «${s.hello.name}», ключ ${P.fingerprint(s.hello.pub)}`);
      this.emit("paired", { pub: s.hello.pub, name: s.hello.name });
    } else {
      if (!this.store.isKnown(s.hello.pub)) return this.fail(s, "unknown-key", "Этот Mac не связан с ПК", P.CLOSE.auth);
      s.hello.name = cleanName(f.name) || this.store.nameOf(s.hello.pub) || "Mac";
      this.store.markV2(s.hello.pub);
    }
    this.oldMacs.delete(s.hello.pub);
    return this.becomeReady(s);
  }

  /** Сопряжение сеанса не удалось (неверный код, тишина, обрыв) — попытка сгорела; сгорел и код — порт пересчитать. */
  pairingFailed(s) {
    const ticket = s.v2?.pake?.ticket;
    if (!ticket) return;
    s.v2.pake = null;
    if (this.pairing.active !== ticket) return;
    const burned = this.pairing.fail(ticket);
    this.log(`link: неверный код с ${ticket.address}, осталось попыток: ${ticket.left}`);
    if (burned) { this.log("link: код сгорел после 5 неверных попыток"); this.reconcile(); } else this.emitState();
  }

  /** В2.8: Mac меняет ключ пары (отдельный ключ MU Link вместо ключа трансляции). Сначала файл, потом `ack`. */
  keyUpdate(s, f) {
    const newPub = P.bytes(f.pub, 32), sig = P.bytes(f.sig, 64), old = s.hello.pub;
    const answer = (error) => {
      this.log(`link: смена ключа Mac «${s.hello.name}»: ${error || `новый ключ ${P.fingerprint(f.pub)}`}`);
      return this.send(s, "ack", error ? { ok: false, error } : { ok: true }, f.id);
    };
    if (!newPub || !P.verifyBytes(f.pub, sig, S2.keyUpdateMessage(s.v2.th, P.fromB64u(old), newPub))) return answer("bad-signature");
    if (f.pub !== old) {
      if (this.store.isKnown(f.pub) || f.pub === this.identity.publicKey) return answer("key-in-use");
      if (!this.store.replaceKey(old, f.pub)) return answer("save-failed");
      s.hello.pub = f.pub;
      this.oldMacs.delete(old);
      this.checkStore();
      this.emitState();
    }
    return answer(null);
  }

  /** Связанный старый Mac не пускается: запомнить причину для окна и отказать (4426). */
  refuseOld(s, kind, code, message) {
    if (this.oldMacs.get(s.hello.pub) !== kind) this.log(`link: Mac «${this.store.nameOf(s.hello.pub)}» пришёл по старому протоколу — отказ (${code})`);
    this.oldMacs.set(s.hello.pub, kind);
    this.fail(s, code, message, P.CLOSE.upgrade);
    this.emitState();
  }

  /** «Пускать старые Mac (без защиты сеанса)». Выключили — открытые сеансы v1 закрываются. */
  setAllowOld(on) {
    this.store.setAllowOld(on);
    this.checkStore();
    if (on) for (const [pub, kind] of this.oldMacs) if (kind === "refused") this.oldMacs.delete(pub);
    if (!on) for (const s of [...this.sessions]) if (s.ready && !s.v2) { s.closeWhy = "старые Mac не пускаются"; this.fail(s, "update-required", OLD_MAC_TEXT, P.CLOSE.upgrade); }
    this.log(`link: старые Mac ${on ? "пускаются" : "не пускаются"}`);
    this.emitState();
  }

  async onText(s, text, raw) {
    // Отказали — остальные кадры этого соединения не разбираются (сокет ещё до 1 с ждёт ответа на close).
    if (s.failed || s.closed) return;
    // v2: после пары hello открытых кадров нет.
    if (s.v2) return this.badRecord(s);
    s.lastSeen = this.now();
    let f;
    try { f = P.decode(text); } catch (e) { return this.fail(s, "protocol", `Кадр не разобран: ${e.message}`, P.CLOSE.protocol); }
    if (!s.ready && !PRE_AUTH_TYPES.has(f.type)) {
      if (!COMMANDS.has(f.type) || s.refused) return;
      s.refused = true;
      if (f.type === "file-offer") return this.send(s, "file-cancel", { reason: "not-paired" });
      return this.send(s, "error", { code: "not-paired", message: "Команда только от связанного Mac" });
    }
    if (f.type === "hello" && !s.hello && f.v >= P.VERSION_2) return this.hello2(s, f, raw);
    return this.onFrame(s, f);
  }

  /** Разобранный кадр: рукопожатие v1 (наследие) и все команды обеих версий. */
  async onFrame(s, f) {
    switch (f.type) {
      case "hello": {
        if (s.hello) return;
        if (f.v < 1) return this.fail(s, "bad-version", "Версия протокола не поддерживается", P.CLOSE.protocol);
        const pub = P.fromB64u(f.pub);
        if (!pub || pub.length !== 32 || !P.fromB64u(f.nonce)) return this.fail(s, "protocol", "Нет ключа или nonce", P.CLOSE.protocol);
        // Имя Mac придёт в auth, после проверки подписи ПК.
        s.hello = { pub: f.pub, nonce: f.nonce, name: "Mac", caps: macCaps(f) };
        // Ответ по v1 — с меткой «умею v2» под подписью: новый Mac по ней видит, что его hello переписали.
        s.serverNonce = P.newMarkedNonce();
        const sig = this.identity.sign(P.message("server", f.pub, this.identity.publicKey, f.nonce, s.serverNonce));
        // Без имени ПК и без «знаю ли этот ключ»: до проверки Mac этого никому не отдаём (§4).
        return this.send(s, "hello", { role: "pc", app: this.app, version: this.version, caps: P.CAPS,
          pub: this.identity.publicKey, nonce: s.serverNonce, sig });
      }
      case "auth": {
        if (!s.hello || s.ready) return this.fail(s, "protocol", "auth до hello", P.CLOSE.protocol);
        // Аудит F8: сначала подпись, потом список ключей — по ответу на чужой ключ не видно, связан ли он (§4).
        if (!P.verify(s.hello.pub, f.sig, this.clientMessage(s))) return this.fail(s, "bad-signature", "Подпись Mac не сходится", P.CLOSE.auth);
        if (!this.store.isKnown(s.hello.pub)) return this.fail(s, "unknown-key", "Этот Mac не связан с ПК", P.CLOSE.auth);
        if (this.store.protoOf(s.hello.pub) === 2) return this.refuseOld(s, "downgrade", "downgrade", "Эта пара уже работала по новой версии — обновите Mac Utils");
        if (!this.store.allowOld) return this.refuseOld(s, "refused", "update-required", OLD_MAC_TEXT);
        this.oldMacs.delete(s.hello.pub);
        s.hello.name = cleanName(f.name) || this.store.nameOf(s.hello.pub) || "Mac";
        return this.becomeReady(s);
      }
      case "pair": {
        if (!s.hello || s.ready) return this.fail(s, "protocol", "pair до hello", P.CLOSE.protocol);
        // Новые пары — только по v2: код по v1 можно было бы подобрать по записи обмена (аудит F1).
        return this.fail(s, "update-required", "Обновите Mac Utils, чтобы связать", P.CLOSE.upgrade);
      }
      case "key-update": return s.v2 && this.remoteAllowed(s) ? this.keyUpdate(s, f) : undefined;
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
        return this.revoke(s.hello.pub, "Mac отвязал ПК", s);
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
    const dim = pngSize(png);
    if (sha !== c.sha256 || !dim) return this.send(s, "ack", { ok: false, error: "bad-image" }, c.id);
    if (dim.width > P.CLIP.maxSide || dim.height > P.CLIP.maxSide || dim.width * dim.height > MAX_PIXELS) {
      this.log(`link: картинка от «${s.hello.name}» не принята — ${dim.width}×${dim.height} по заголовку PNG`);
      return this.send(s, "ack", { ok: false, error: "too-large" }, c.id);
    }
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
      sendBinary: (buf, sent) => { if (s.closed || !s.ready) return setImmediate(() => sent(new Error("closed"))); this.sendChunk(s, buf, sent); } };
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
    // Вход пройден: обычные пределы вместо PRE_AUTH.
    s.ws.maxMessage = P.MAX_FRAME + (s.v2 ? S2.RECORD.overhead : 0); s.ws.allowFragments = true; s.ws.maxQueued = READY_QUEUE;
    this.store.noteAddress(s.hello.pub, addrKey(s.address));
    this.checkStore();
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
    this.log(`link: на связи с Mac «${s.hello.name}»${s.v2 ? "" : " — старая Mac Utils, без защиты сеанса"}`);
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
        this.sendChunk(s, P.encodeChunk(P.CHUNK.kindClip, transfer, off, png.subarray(off, off + P.CHUNK.maxData)));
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
    // Ключ ПК не расшифрован: постоянный ключ нужен до связывания, иначе новая пара пропала бы после перезапуска.
    try { this.identity.prepareForPairing?.(); } catch (e) { this.log(`link: ключ ПК не записан: ${e && e.message}`); }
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
  unpair(pub) { this.revoke(pub, "отвязан на ПК"); }

  /**
   * Отзыв Mac (аудит F6): сначала рвутся его сеансы, потом пишется файл. Не записался — ключ всё равно не принимается, но
   * отзыв не завершён: причина в окне и трее, запись повторяется (checkStore). by — сеанс, в котором Mac отвязался сам.
   */
  revoke(pub, why, by = null) {
    const wasSender = this.senderSession?.hello?.pub === pub;
    for (const s of [...this.sessions]) {
      if (s.hello?.pub !== pub) continue;
      if (s.ready && s !== by) this.send(s, "unpair", {});
      s.ready = false;
      s.failed = true;
      s.closeWhy = why;
      s.ws.close(P.CLOSE.normal);
    }
    const saved = this.store.remove(pub);
    this.oldMacs.delete(pub);
    // Пакет этому Mac (или ждущий связи, а связанных Mac больше нет) — не отправить.
    if (wasSender || !this.store.hasPairs) {
      if (wasSender) this.senderSession = null;
      this.sender.abort("not-paired"); this.emit("sender");
    }
    // Общий буфер — выключить сразу, не дожидаясь закрытия (ревью #236b).
    for (const s of this.sessions) if (s.hello?.pub === pub) this.endClipSync(s);
    this.emit("unpaired", { pub });
    if (saved) this.log(`link: отвязан Mac ${P.fingerprint(pub)}`);
    this.checkStore();
    this.reconcile();
  }

  /** Файл пар не записался — сказать в журнал и окно и повторять, пока не выйдет (аудит F6). */
  checkStore() {
    clearTimeout(this.storeTimer); this.storeTimer = null;
    if (!this.store.dirty) { this.storeLogged = null; return; }
    if (this.storeLogged !== this.store.error) {
      this.storeLogged = this.store.error;
      this.log(`link: файл пар не записан (${this.store.error}) — повторяю`);
    }
    this.storeTimer = setTimeout(() => {
      const waiting = this.store.pendingRevocations;
      if (this.store.save()) {
        this.log("link: файл пар записан");
        for (const m of waiting) this.log(`link: отвязан Mac ${P.fingerprint(m.pub)}`);
      }
      this.checkStore();
      this.emitState();
    }, this.timing.storeRetry);
    this.storeTimer.unref?.();
  }

  /** «Имя этого ПК» в настройках: связанные Mac получают новое имя сразу. */
  rename(name) {
    const n = this.store.setName(name);
    this.checkStore();
    this.pushStatus();
    this.emitState();
    return n;
  }

  get state() {
    const online = new Map();
    for (const s of this.sessions) if (s.ready) online.set(s.hello.pub, { rtt: s.rtt, secure: !!s.v2 });
    return {
      name: this.store.name,
      // Ключ ПК создаётся лениво: без связи и без окна связывания его не трогаем.
      fingerprint: this.wanted || this.store.hasPairs ? P.fingerprint(this.identity.publicKey) : null,
      port: this.port,
      listening: [...this.servers.keys()],
      problem: this.problem,
      // Аудит F6: файл пар не записан — { error, revoked: имена Mac, чья отвязка ещё не завершена }; null — всё записано.
      unsaved: this.store.dirty ? { error: this.store.error, revoked: this.store.pendingRevocations.map((m) => m.name) } : null,
      pairing: { open: this.pairing.isOpen, code: this.pairing.isOpen ? this.pairing.code : null, secondsLeft: this.pairing.secondsLeft,
        ended: this.pairing.ended, failed: this.pairing.failed },
      macs: this.store.macs.map((m) => ({ ...m, fingerprint: P.fingerprint(m.pub), online: online.has(m.pub), rtt: online.get(m.pub)?.rtt ?? null,
        secure: !!online.get(m.pub)?.secure, old: online.has(m.pub) && !online.get(m.pub).secure ? "legacy" : this.oldMacs.get(m.pub) || null })),
      allowOld: this.store.allowOld,
      storage: this.storage(),
    };
  }

  emitState() { this.emit("state", this.state); }
}

module.exports = { LinkServer, portProblem, pngSize, MAX_PIXELS, MAX_PENDING, PRE_AUTH, CONN, SCAN_FAST_MS, SCAN_FAST_WINDOW_MS, SCAN_SLOW_MS };
