"use strict";
// Минимальный WebSocket (RFC 6455) на встроенных net/crypto — без пакета `ws`: каналу нужны только текстовые кадры
// до 1 МиБ, ping/pong и закрытие с кодом. Сервер принимает только кадры с маской (как требует RFC), клиент (тесты
// и двойник Mac) — маскирует свои. Двоичные кадры отдаются событием `binary` (для будущих файлов, §7).
const crypto = require("crypto");
const net = require("net");
const { isUtf8 } = require("buffer");
const { EventEmitter } = require("events");

const GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const OP = { cont: 0x0, text: 0x1, binary: 0x2, close: 0x8, ping: 0x9, pong: 0xa };
// Фрагментов на одно сообщение (аудит F3): Mac (Network.framework) шлёт каждое сообщение одним кадром, а без предела
// поток пустых продолжений держал главный процесс. До входа фрагменты не принимаются вовсе (`fragments: false`).
const MAX_FRAGMENTS = 64;

function acceptKey(key) { return crypto.createHash("sha1").update(key + GUID).digest("base64"); }

class WsConnection extends EventEmitter {
  /** role: "server" (кадры клиента замаскированы) или "client" (свои кадры маскируем). */
  constructor(socket, role, maxMessage, head) {
    super();
    this.socket = socket;
    this.role = role;
    this.maxMessage = maxMessage;
    this.buffer = head && head.length ? Buffer.from(head) : Buffer.alloc(0);
    this.fragments = null;
    this.fragmentOp = 0;
    this.fragmentBytes = 0;
    // До входа (сервер): фрагменты запрещены, а очередь отправки ограничена (аудит F3, F5). После `ready` сервер
    // меняет `maxMessage`, `allowFragments` и `maxQueued` (см. LinkServer.becomeReady).
    this.allowFragments = true;
    this.maxQueued = Infinity;
    this.closed = false;
    this.closeSent = false;
    this.remoteAddress = socket.remoteAddress;
    socket.setNoDelay(true);
    socket.on("data", (d) => this._data(d));
    // Другая сторона закрыла сокет без кадра close (обрыв, destroy): закрываем и свою половину, иначе сессия висит.
    socket.on("end", () => { try { socket.destroy(); } catch (_) {} });
    socket.on("error", () => this._finish(1006));
    socket.on("close", () => this._finish(1006));
    if (this.buffer.length) setImmediate(() => this._parse());
  }

  send(text) { this._frame(OP.text, Buffer.from(String(text), "utf8")); }
  /** Двоичный кадр; `sent` — когда кадр ушёл в сокет (файлы §7: следующий кусок — после предыдущего). */
  sendBinary(buf, sent) { this._frame(OP.binary, Buffer.from(buf), false, sent); }

  /** Закрыть с кодом: кадр close, затем разрыв (через 1 с, если другая сторона не ответила). */
  close(code = 1000) {
    if (this.closed || this.closeSent) return;
    this.closeSent = true;
    const payload = Buffer.alloc(2);
    payload.writeUInt16BE(code);
    this._frame(OP.close, payload, true);
    this.closeCode = code;
    const t = setTimeout(() => this.socket.destroy(), 1000);
    t.unref?.();
  }

  /** Разрыв без кадра close (обрыв сети в тестах). */
  destroy() { this.socket.destroy(); }

  _frame(op, payload, force = false, sent = null) {
    if (this.closed || (this.closeSent && !force)) { if (sent) setImmediate(() => sent(new Error("closed"))); return; }
    const mask = this.role === "client";
    const len = payload.length;
    const head = [0x80 | op];
    if (len < 126) head.push((mask ? 0x80 : 0) | len);
    else if (len < 65536) head.push((mask ? 0x80 : 0) | 126, len >> 8, len & 255);
    else {
      head.push((mask ? 0x80 : 0) | 127);
      const big = Buffer.alloc(8);
      big.writeBigUInt64BE(BigInt(len));
      head.push(...big);
    }
    // Другая сторона не читает, а очередь растёт (аудит F5): закрыть, а не копить память.
    if (!force && (this.socket.writableLength || 0) + len > this.maxQueued) { if (sent) setImmediate(() => sent(new Error("queue"))); return this._fail(1008); }
    let body = payload;
    if (mask) {
      const key = crypto.randomBytes(4);
      head.push(...key);
      body = Buffer.alloc(len);
      for (let i = 0; i < len; i++) body[i] = payload[i] ^ key[i & 3];
    }
    try { this.socket.write(Buffer.concat([Buffer.from(head), body]), sent ? (e) => sent(e || null) : undefined); } catch (e) { if (sent) setImmediate(() => sent(e)); }
  }

  _data(d) {
    this.buffer = this.buffer.length ? Buffer.concat([this.buffer, d]) : d;
    this._parse();
  }

  _parse() {
    while (!this.closed && this.buffer.length >= 2) {
      const b0 = this.buffer[0], b1 = this.buffer[1];
      const fin = (b0 & 0x80) !== 0, op = b0 & 0x0f, masked = (b1 & 0x80) !== 0;
      let len = b1 & 0x7f, at = 2;
      if (len === 126) { if (this.buffer.length < 4) return; len = this.buffer.readUInt16BE(2); at = 4; }
      else if (len === 127) {
        if (this.buffer.length < 10) return;
        const big = this.buffer.readBigUInt64BE(2);
        if (big > BigInt(this.maxMessage)) return this._fail(1009);
        len = Number(big); at = 10;
      }
      // Сервер принимает только замаскированные кадры, клиент — только незамаскированные (RFC 6455 §5.1).
      if (masked !== (this.role === "server")) return this._fail(1002);
      if (len > this.maxMessage) return this._fail(1009);
      const need = at + (masked ? 4 : 0) + len;
      if (this.buffer.length < need) return;
      let payload = this.buffer.subarray(at + (masked ? 4 : 0), need);
      if (masked) {
        const key = this.buffer.subarray(at, at + 4);
        const out = Buffer.alloc(len);
        for (let i = 0; i < len; i++) out[i] = payload[i] ^ key[i & 3];
        payload = out;
      } else {
        payload = Buffer.from(payload);
      }
      this.buffer = this.buffer.subarray(need);
      this._message(fin, op, payload);
    }
  }

  _message(fin, op, payload) {
    if (op >= 0x8) {
      if (!fin || payload.length > 125) return this._fail(1002);
      if (op === OP.ping) return this._frame(OP.pong, payload);
      if (op === OP.pong) return;
      if (op === OP.close) {
        const code = payload.length >= 2 ? payload.readUInt16BE(0) : 1005;
        this.peerCloseCode = code;
        if (!this.closeSent) { this.closeSent = true; const p = Buffer.alloc(2); p.writeUInt16BE(code === 1005 ? 1000 : code); this._frame(OP.close, p, true); }
        this.socket.end();
        return this._finish(code);
      }
      return this._fail(1002);
    }
    if (fin && op !== OP.cont && !this.fragments) {
      // Обычный случай: сообщение одним кадром.
      if (op === OP.text) this._text(payload);
      else if (op === OP.binary) this.emit("binary", payload);
      else this._fail(1002);
      return;
    }
    if (!this.allowFragments) return this._fail(1002);
    if (op === OP.cont) {
      if (!this.fragments) return this._fail(1002);
      this.fragments.push(payload);
    } else {
      if (this.fragments) return this._fail(1002);
      this.fragments = [payload];
      this.fragmentOp = op;
      this.fragmentBytes = 0;
    }
    // Длина — счётчиком, а не пересчётом всего списка на каждый кадр (аудит F3).
    this.fragmentBytes += payload.length;
    if (this.fragmentBytes > this.maxMessage) return this._fail(1009);
    if (this.fragments.length > MAX_FRAGMENTS) return this._fail(1009);
    if (!fin) return;
    const data = Buffer.concat(this.fragments);
    const kind = this.fragmentOp;
    this.fragments = null;
    this.fragmentBytes = 0;
    if (kind === OP.text) this._text(data);
    else if (kind === OP.binary) this.emit("binary", data);
    else this._fail(1002);
  }

  /** Текст и его точные байты (журнал рукопожатия v2). Неверный UTF-8 — закрыть (RFC 6455 §8.1). */
  _text(data) {
    if (!isUtf8(data)) return this._fail(1007);
    this.emit("text", data.toString("utf8"), data);
  }

  _fail(code) {
    this.close(code);
    this.socket.destroy();
    this._finish(code);
  }

  _finish(code) {
    if (this.closed) return;
    this.closed = true;
    this.emit("close", this.peerCloseCode ?? this.closeCode ?? code);
  }
}

/** Обработчик `upgrade` http-сервера. Неверный путь или запрос — 400 и разрыв. Возвращает WsConnection или null. */
function acceptUpgrade(req, socket, head, { path, maxMessage, setup }) {
  const key = req.headers["sec-websocket-key"];
  const url = (req.url || "").split("?")[0];
  const okUpgrade = String(req.headers.upgrade || "").toLowerCase() === "websocket";
  // Браузер всегда шлёт Origin, Mac (Network.framework) — нет (аудит F9): сайт в браузере устройства tailnet сюда не пройдёт.
  if (req.headers.origin !== undefined) {
    try { socket.end("HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n"); } catch (_) {}
    socket.destroy();
    return null;
  }
  if (req.method !== "GET" || url !== path || !okUpgrade || !key || req.headers["sec-websocket-version"] !== "13") {
    try { socket.end("HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n"); } catch (_) {}
    socket.destroy();
    return null;
  }
  socket.write("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
    `Sec-WebSocket-Accept: ${acceptKey(key)}\r\n\r\n`);
  const conn = new WsConnection(socket, "server", maxMessage, head);
  // Ограничения до входа — до первого разбора кадров (`head` разбирается в setImmediate).
  if (setup) setup(conn);
  return conn;
}

/** Клиент (двойник Mac в тестах): ws://host:port/path. Обещание WsConnection; ошибка — отказ соединения и т. п. */
function connect({ host, port, path, maxMessage = 1 << 20, timeoutMs = 5000, headers = "" }) {
  return new Promise((resolve, reject) => {
    const socket = net.connect({ host, port });
    const key = crypto.randomBytes(16).toString("base64");
    let buf = Buffer.alloc(0), done = false;
    const fail = (e) => { if (!done) { done = true; socket.destroy(); reject(e); } };
    const timer = setTimeout(() => fail(new Error("timeout")), timeoutMs);
    socket.on("error", fail);
    socket.on("connect", () => {
      socket.write(`GET ${path} HTTP/1.1\r\nHost: ${host}:${port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n` +
        `Sec-WebSocket-Key: ${key}\r\nSec-WebSocket-Version: 13\r\n${headers}\r\n`);
    });
    const onData = (d) => {
      buf = Buffer.concat([buf, d]);
      const end = buf.indexOf("\r\n\r\n");
      if (end < 0) return;
      socket.removeListener("data", onData);
      clearTimeout(timer);
      const head = buf.subarray(0, end).toString("latin1");
      const rest = buf.subarray(end + 4);
      if (!/^HTTP\/1\.1 101/.test(head) || !head.toLowerCase().includes(`sec-websocket-accept: ${acceptKey(key).toLowerCase()}`)) {
        return fail(new Error("handshake: " + head.split("\r\n")[0]));
      }
      done = true;
      socket.removeListener("error", fail);
      resolve(new WsConnection(socket, "client", maxMessage, rest));
    };
    socket.on("data", onData);
  });
}

module.exports = { WsConnection, acceptUpgrade, connect, acceptKey, OP, MAX_FRAGMENTS };
