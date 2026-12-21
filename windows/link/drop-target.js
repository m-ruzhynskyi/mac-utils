"use strict";
// MU Link §7.2 «Папка под курсором»: файлы, брошенные в окно MU Stream, ложатся в папку ПК, на которую указывает курсор.
// MU Stream ведёт курсор ПК за мышью обычным вводом Moonlight, поэтому ПК смотрит на свой курсор:
// GetCursorPos → WindowFromPoint → корневое окно. Проводник (CabinetWClass) — его папка, рабочий стол (Progman, WorkerW) —
// «Рабочий стол»; иначе и в запретных местах — «default» («С Mac»). Полный путь на Mac не уходит, только имя папки.
//
// Окно, папку, атрибуты и сеанс Sunshine даёт постоянный помощник mu-drop.exe (native/mu-drop.cpp): запускается вместе с
// MU Station, готов — строка {"ready":1,"known":{…}}; на каждый вопрос с номером — ответ с тем же номером (поздний ответ
// не перепутается). Правило «1 с на ответ» — только после ready: пока помощник стартует, его не убиваем.
// Проверки (classify, allowed, forbidden, resolve) — чистые функции с тестами: путь сначала разворачивается до настоящего
// (realpath: точки соединения, ссылки), проверки — по нему; право записи — пробой записи (fs.access на Windows ACL не видит).
// Годится только список разрешённых мест (allowed): папки пользователя и подпапки профиля; запреты (forbidden) — вторая линия.
// Курсор спрашивается, только пока идёт стрим Sunshine с этого Mac (sunshine(addr): помощник помнит, с каких адресов
// подключались к Sunshine перед началом сеанса).

const path = require("path");
const fs = require("fs");
const fsp = fs.promises;
const crypto = require("crypto");
const { spawn } = require("child_process");

const ANSWER_MS = 1000; // §7.2: не определить за 1 с — «default»
const START_MS = 20_000; // сколько ждать ready (холодный старт после входа в Windows)
const RESTART_AFTER = 3; // столько ответов подряд не пришло — помощник перезапускается
const WRITE_CACHE_MS = 30_000; // проба записи — не чаще раза в 30 с на папку
const KINDS = ["folder", "desktop", "default"];
const DEFAULT = Object.freeze({ kind: "default", dir: null, folder: "" });
const ATTR = { hidden: 0x2, system: 0x4 };

/** Путь файловой системы (буква диска или UNC), а не «Этот компьютер» (`::{GUID}`) и не пусто. */
function isFsPath(p) { return typeof p === "string" && (/^[A-Za-z]:\\/.test(p) || /^\\\\[^\\]+\\[^\\]+/.test(p)); }

const norm = (p) => path.win32.resolve(String(p)).replace(/\\+$/, "").replace(/^\\\\\?\\/, "").toLowerCase();
const under = (dir, base) => { if (!base) return false; const d = norm(dir), b = norm(base); return d === b || d.startsWith(b + "\\"); };

/** Запретные папки: переменные Windows (env) и папки от помощника (known: SHGetKnownFolderPath). */
function forbiddenRoots(env = {}, known = {}) {
  const profile = known.profile || env.USERPROFILE || "";
  return [env.windir, ...(env.programFiles || []), env.programData, env.appData, env.localAppData,
    known.windows, known.programFiles, known.programFilesX86, known.programData, known.appData, known.localAppData,
    known.startup, known.commonStartup, profile ? path.win32.join(profile, "AppData") : ""].filter(Boolean);
}

/**
 * Запретное место? drive — тип диска от помощника ("Fixed", "Network", "Removable", "CDRom", "Ram", "" — не знаем).
 * Папка Windows, Program Files (оба), ProgramData, AppData (Roaming, Local, LocalLow), «Автозагрузка» (своя и общая),
 * корень диска, не локальный несъёмный диск → да. dir — уже настоящий путь (realpath).
 */
function forbidden(dir, drive, env = {}, known = {}) {
  if (!isFsPath(dir)) return true;
  if (drive !== "Fixed") return true;
  const parsed = path.win32.parse(path.win32.resolve(dir));
  if (norm(parsed.root) === norm(dir)) return true;
  return forbiddenRoots(env, known).some((b) => under(dir, b));
}

/** Папки пользователя (known от помощника), чьё дерево годится целиком: перенаправленные в OneDrive — как есть. */
const ALLOWED_KNOWN = ["desktop", "documents", "downloads", "pictures", "music", "videos", "oneDrive"];

/**
 * Разрешённое место? dir — настоящий путь. Да — внутри папки пользователя (ALLOWED_KNOWN) или в подпапке профиля, кроме
 * самого корня профиля, AppData и папок на «.» и «_» в корне профиля («.config», «.ssh», «_vimrc»…). Остальное (корень
 * профиля, другие диски, «C:\tools») — нет. known — уже настоящие пути (realKnown).
 */
function allowed(dir, known = {}, env = {}) {
  if (!isFsPath(dir)) return false;
  if (ALLOWED_KNOWN.some((k) => isFsPath(known[k]) && under(dir, known[k]))) return true;
  const profile = known.profile || env.USERPROFILE || "";
  if (!isFsPath(profile) || !under(dir, profile)) return false;
  const rel = norm(dir).slice(norm(profile).length + 1);
  if (!rel) return false;
  const first = rel.split("\\")[0];
  return !(first === "appdata" || first.startsWith(".") || first.startsWith("_"));
}

const stripLong = (p) => String(p).replace(/^\\\\\?\\/, "");

/** known с разрешёнными папками и профилем, развёрнутыми до настоящих (точка соединения на «Документы» → её цель). */
async function realKnown(known = {}, realpath = (p) => fsp.realpath(p)) {
  const out = { ...known };
  for (const k of [...ALLOWED_KNOWN, "profile"]) {
    if (!isFsPath(known[k])) continue;
    try { out[k] = stripLong(await realpath(known[k])); } catch (_) { out[k] = known[k]; }
  }
  return out;
}

/** Окружение из переменных Windows (для forbidden). */
function envOf(e = process.env) {
  return { windir: e.SystemRoot || e.windir || "C:\\Windows", programFiles: [e.ProgramFiles, e["ProgramFiles(x86)"], e.ProgramW6432].filter(Boolean),
    programData: e.ProgramData || "C:\\ProgramData", appData: e.APPDATA || "", localAppData: e.LOCALAPPDATA || "", USERPROFILE: e.USERPROFILE || "" };
}

/** Ответ помощника → { kind, dir, folder, drive } без проверок (их делает resolve). */
function classify(info, known = {}) {
  if (!info || info.error) return DEFAULT;
  if (info.cls === "CabinetWClass" && isFsPath(info.path)) {
    return { kind: "folder", dir: info.path, folder: String(info.name || path.win32.basename(info.path) || "").slice(0, 120), drive: info.drive || "" };
  }
  const desktop = known.desktop || info.desktop;
  if ((info.cls === "Progman" || info.cls === "WorkerW") && isFsPath(desktop)) return { kind: "desktop", dir: desktop, folder: "", drive: info.drive || "" };
  return DEFAULT;
}

/** Право записи — пробой: создать и сразу удалить скрытый временный файл (атрибут «только чтение» у папок ничего не значит). */
async function writable(dir) {
  const probe = path.join(dir, `.mu-write-${crypto.randomBytes(6).toString("hex")}.tmp`);
  try {
    const st = await fsp.stat(dir);
    if (!st.isDirectory()) return false;
    const fh = await fsp.open(probe, "wx");
    await fh.close();
    await fsp.rm(probe, { force: true });
    return true;
  } catch (_) {
    await fsp.rm(probe, { force: true }).catch(() => {});
    return false;
  }
}

/** writable с памятью на WRITE_CACHE_MS: проба мелькает в Проводнике — не на каждую пробу курсора. */
function cachedWritable({ check = writable, now = () => Date.now(), ms = WRITE_CACHE_MS } = {}) {
  const cache = new Map();
  return async (dir) => {
    const key = norm(dir), t = now(), hit = cache.get(key);
    if (hit && t - hit.at < ms) return hit.ok;
    const ok = await check(dir);
    cache.set(key, { ok, at: t });
    if (cache.size > 64) cache.delete(cache.keys().next().value);
    return ok;
  };
}

/** Есть ли на пути (кроме корня диска — у него всегда «скрытый, системный») скрытая или системная папка. */
async function hiddenOnPath(dir, attrs) {
  const parsed = path.win32.parse(dir);
  let p = path.win32.resolve(dir);
  for (let depth = 0; depth < 64 && norm(p) !== norm(parsed.root); depth++) {
    const a = await attrs(p);
    if (!a || !Number.isInteger(a.attrs) || a.attrs < 0) return true;
    if (a.attrs & (ATTR.hidden | ATTR.system)) return true;
    p = path.win32.dirname(p);
  }
  return false;
}

/**
 * Годится ли настоящий путь real как цель: разрешённое место (allowed), не запретное (forbidden, по типу диска от
 * помощника), без скрытых и системных папок на пути. Право записи — отдельно (canWrite). Ошибка — нет.
 */
async function placeOk(real, { helper, env = envOf(), realpath = (p) => fsp.realpath(p) } = {}) {
  if (!helper || !isFsPath(real)) return false;
  const known = helper.known || {};
  let a = null;
  try { a = await helper.attrs(real); } catch (_) { a = null; }
  if (!a || !Number.isInteger(a.attrs) || a.attrs < 0) return false;
  if (forbidden(real, a.drive || "", env, known)) return false;
  if (!allowed(real, await realKnown(known, realpath), env)) return false;
  try { if (await hiddenOnPath(real, (p) => helper.attrs(p))) return false; } catch (_) { return false; }
  return true;
}

/**
 * Куда лягут файлы сейчас: { kind, dir, folder }. helper — { query(), attrs(path), known }; ошибки и запреты — «default».
 * dir — настоящий путь (после realpath). Годится: рабочий стол и папка открытого окна Проводника внутри разрешённых мест
 * (allowed), кроме запретных мест, скрытых и системных папок и папок без права записи.
 */
async function resolve({ helper, env = envOf(), canWrite = writable, realpath = (p) => fsp.realpath(p) } = {}) {
  if (!helper) return DEFAULT;
  let info = null;
  try { info = await helper.query(); } catch (_) { info = null; }
  const known = helper.known || {};
  const c = classify(info, known);
  if (c.kind === "default") return DEFAULT;
  let real;
  try { real = stripLong(await realpath(c.dir)); } catch (_) { return DEFAULT; }
  if (!(await placeOk(real, { helper, env, realpath }))) return DEFAULT;
  if (!(await canWrite(real))) return DEFAULT;
  return { kind: c.kind, dir: real, folder: c.kind === "folder" ? c.folder : "" };
}

/** Один адрес? Без «::ffff:» у IPv4, зоны «%…» и скобок, без учёта регистра. Пустой — нет. */
function sameAddr(a, b) {
  const n = (x) => String(x || "").trim().replace(/^\[|\]$/g, "").replace(/%.*$/, "").toLowerCase()
    .replace(/^::ffff:(?=\d+\.\d+\.\d+\.\d+$)/, "");
  const x = n(a);
  return !!x && x === n(b);
}

/**
 * Постоянный помощник mu-drop.exe watch. run — child_process.spawn (в тестах — двойник). Вопросы с номерами: ответы
 * сопоставляются по номеру. До ready — вопрос ждёт (до START_MS), помощника не трогаем; после ready ответ не пришёл за
 * answerMs — null; RESTART_AFTER таких подряд — перезапуск. Упал — следующий вопрос запустит заново.
 */
class DropHelper {
  constructor({ exe = null, run = spawn, platform = process.platform, exists = (p) => fs.existsSync(p), log = () => {},
    answerMs = ANSWER_MS, startMs = START_MS, timers = { setTimeout, clearTimeout } } = {}) {
    Object.assign(this, { exe, run, platform, exists, log, answerMs, startMs, timers });
    this.child = null; this.buf = ""; this.pending = new Map(); this.nextId = 1; this.misses = 0;
    this.ready = null; this.known = {}; this.readyAt = 0; this.sid = "";
  }

  get available() { return this.platform === "win32" && !!this.exe && this.exists(this.exe); }

  /** Запустить (прогрев при старте MU Station). Уже запущен — ничего. */
  start() {
    if (this.child || !this.available) return this.ready;
    let child;
    try { child = this.run(this.exe, ["watch"], { windowsHide: true, stdio: ["pipe", "pipe", "ignore"] }); }
    catch (e) { this.log(`files: помощник курсора не запустился: ${e && e.message}`); return null; }
    this.child = child; this.buf = ""; this.misses = 0;
    const started = Date.now();
    this.ready = new Promise((resolve) => {
      this.readyResolve = resolve;
      // Не готов за startMs — убрать: следующий вопрос запустит помощника заново (иначе он залипает до перезапуска MU Station).
      this.readyTimer = this.timers.setTimeout(() => {
        if (this.child !== child || this.readyAt) return;
        this.log("files: помощник курсора не готов вовремя — запущу заново при следующем вопросе");
        resolve(false);
        this.stop();
      }, this.startMs);
      this.readyTimer?.unref?.();
    });
    // Помощник не держит процесс MU Station (и тестов) живым: выход — когда больше нечего делать.
    child.unref?.(); child.stdin?.unref?.(); child.stdout?.unref?.();
    child.stdout.setEncoding?.("utf8");
    child.stdout.on("data", (d) => this.data(child, String(d), started));
    child.stdin?.on?.("error", () => {});
    child.on("error", () => this.gone(child));
    child.on("exit", () => this.gone(child));
    return this.ready;
  }

  gone(child) {
    if (this.child !== child) return;
    this.child = null; this.readyAt = 0;
    this.timers.clearTimeout(this.readyTimer);
    this.readyResolve?.(false);
    for (const [, p] of this.pending) { this.timers.clearTimeout(p.timer); p.resolve(null); }
    this.pending.clear();
  }

  data(child, text, started) {
    if (this.child !== child) return;
    this.buf += text;
    if (this.buf.length > 1024 * 1024) this.buf = "";
    let i;
    while ((i = this.buf.indexOf("\n")) >= 0) {
      const line = this.buf.slice(0, i).trim();
      this.buf = this.buf.slice(i + 1);
      if (!line) continue;
      let v = null;
      try { v = JSON.parse(line.replace(/^\uFEFF/, "")); } catch (_) { v = null; }
      if (!v || typeof v !== "object") continue;
      if (v.ready) {
        this.known = v.known && typeof v.known === "object" ? v.known : {};
        // SID пользователя — для имени канала «Отправить на Mac» (Р2-5).
        if (typeof v.sid === "string" && /^S-1-[0-9-]+$/.test(v.sid)) this.sid = v.sid;
        this.readyAt = Date.now();
        this.timers.clearTimeout(this.readyTimer);
        this.log(`files: помощник курсора готов за ${this.readyAt - started} мс`);
        this.readyResolve?.(true);
        continue;
      }
      const p = this.pending.get(v.id);
      if (!p) continue; // поздний ответ — его вопрос уже получил null
      this.pending.delete(v.id);
      this.timers.clearTimeout(p.timer);
      this.misses = 0;
      p.resolve(v);
    }
  }

  /** Вопрос помощнику: cmd — "q" | "a" | "s"; arg — путь для "a". Ответ или null. */
  async ask(cmd, arg = "") {
    if (!this.child) this.start();
    const child = this.child;
    if (!child) return null;
    const ok = await this.ready;
    if (!ok || this.child !== child) return null;
    const id = this.nextId++;
    return new Promise((resolve) => {
      const timer = this.timers.setTimeout(() => {
        if (!this.pending.delete(id)) return;
        resolve(null);
        if (++this.misses >= RESTART_AFTER) { this.log("files: помощник курсора не отвечает — перезапуск"); this.stop(); }
      }, this.answerMs);
      this.pending.set(id, { resolve, timer });
      try { child.stdin.write(`${cmd} ${id}${arg ? ` ${arg}` : ""}\n`); }
      catch (_) { this.pending.delete(id); this.timers.clearTimeout(timer); resolve(null); }
    });
  }

  query() { return this.ask("q"); }
  attrs(p) { return /[\r\n]/.test(String(p)) ? Promise.resolve(null) : this.ask("a", String(p)); }
  /**
   * Идёт ли сеанс Sunshine с этого Mac: addr — адрес Mac (сеанс MU Link). Помощник отдаёт адреса, подключавшиеся к
   * Sunshine (TCP 47984, 48010) около начала сеанса; адреса Mac среди них нет или они неизвестны — false.
   */
  async sunshine(addr) {
    if (!addr) return false;
    const v = await this.ask("s");
    if (!v || v.sun !== 1 || !Array.isArray(v.peers)) return false;
    return v.peers.some((p) => sameAddr(p, addr));
  }

  stop() {
    const c = this.child;
    if (c) { try { c.stdin.end(); } catch (_) {} try { c.kill(); } catch (_) {} }
    this.gone(c);
  }
}

module.exports = { ANSWER_MS, START_MS, KINDS, DEFAULT, ATTR, ALLOWED_KNOWN, isFsPath, allowed, realKnown, forbidden, forbiddenRoots,
  envOf, classify, writable, cachedWritable, hiddenOnPath, placeOk, resolve, sameAddr, DropHelper };
