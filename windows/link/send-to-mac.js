"use strict";
// «Отправить на Mac» в Проводнике (§7.3): пункт контекстного меню файлов и папок (HKCU\Software\Classes, без прав
// администратора) и ярлык в «Отправить» (%APPDATA%\Microsoft\Windows\SendTo). В Windows 11 оба — в «Показать
// дополнительные параметры» (Shift+F10): короткое меню требует подписанного MSIX (отдельным шагом).
// Есть, только когда Mac связан и «Отправить на Mac» включено; отвязали, выключили — убираем. Удаление MU Station убирает
// их скриптом установщика (installer/autostart.nsh). Что писать и что убирать — чистые функции (тесты); реестр — reg.exe.
// Несколько файлов: Проводник запускает команду на каждый файл. Команда — лёгкий mu-drop.exe send (native/mu-drop.cpp),
// а не MU Station: он пишет путь в именованный канал уже запущенной MU Station (\\.\pipe\mu-station-send-<пользователь>) и
// выходит; MU Station не запущена — первый поднимает её, остальные ждут канала под именованным мьютексом. Пути из канала
// собираются (Gatherer) в один пакет, пока идут запуски; идёт пакет — следующий ждёт в очереди (link/index.js).
// Без mu-drop.exe (сборка разработчика) — по-старому: MU Station --send-to-mac, пути через second-instance.

const path = require("path");
const net = require("net");
const { execFile } = require("child_process");
const { systemTool } = require("./power-control");

const VERB = "MUStation.SendToMac";
const KEYS = [`HKCU\\Software\\Classes\\*\\shell\\${VERB}`, `HKCU\\Software\\Classes\\Directory\\shell\\${VERB}`];
const ARG = "--send-to-mac";
// Ярлык в «Отправить»: одно имя на всех языках (установщик удаляет его по имени).
const SENDTO_NAME = "Mac (MU Station).lnk";
// Тишина между запусками, после которой пакет собран; пока запуски идут — ждём дальше (не дольше GATHER_MAX_MS).
const GATHER_MS = 800;
const GATHER_MAX_MS = 30_000;
const PIPE_MAX_BYTES = 8 * 1024 * 1024;
const PIPE_MAX_PATHS = 20_000;

/** Шаги реестра: [{ op: "add", key, value?, data }] или [{ op: "delete", key }]. value отсутствует — «(По умолчанию)». */
function registryPlan({ exe, launcher = null, label, on }) {
  if (!on) return KEYS.map((key) => ({ op: "delete", key }));
  const steps = [];
  for (const key of KEYS) {
    steps.push({ op: "add", key, value: "MUIVerb", data: String(label) });
    steps.push({ op: "add", key, value: "Icon", data: `"${exe}",0` });
    // Одна команда на файл, сколько бы ни выбрали (без предела в 15 файлов у «Document»).
    steps.push({ op: "add", key, value: "MultiSelectModel", data: "Player" });
    steps.push({ op: "add", key: `${key}\\command`, data: launcher ? `"${launcher}" send --app "${exe}" "%1"` : `"${exe}" ${ARG} "%1"` });
  }
  return steps;
}

/** Аргументы reg.exe для шага. */
function regArgs(step) {
  if (step.op === "delete") return ["delete", step.key, "/f"];
  return ["add", step.key, ...(step.value ? ["/v", step.value] : ["/ve"]), "/t", "REG_SZ", "/d", step.data, "/f"];
}

/** Ярлык в «Отправить»: путь и параметры для shell.writeShortcutLink. */
function sendToShortcut({ appData, exe, launcher = null, label }) {
  return { file: path.win32.join(appData, "Microsoft", "Windows", "SendTo", SENDTO_NAME),
    options: { target: launcher || exe, args: launcher ? `send --app "${exe}"` : ARG, description: String(label), icon: exe, iconIndex: 0 } };
}

/** Имя канала «Отправить на Mac» для пользователя (то же строит mu-drop.exe из GetUserNameW; регистр в именах каналов не важен). */
function pipeName(user) {
  return `\\\\.\\pipe\\mu-station-send-${String(user || "")}`;
}

/** Текст из канала → пути: по строке на путь, только абсолютные пути Windows, без повторов, не больше PIPE_MAX_PATHS. */
function pathsFromPipe(text) {
  const out = [], seen = new Set();
  for (const raw of String(text || "").split("\n")) {
    const p = raw.replace(/\r$/, "").replace(/"+$/, "");
    if (!p || p.startsWith("--") || p.length > 32767 || p.includes("\0")) continue;
    if (!/^[A-Za-z]:[\\/]|^\\\\[^\\]+\\[^\\]+/.test(p)) continue;
    const key = p.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key); out.push(p);
    if (out.length >= PIPE_MAX_PATHS) break;
  }
  return out;
}

/**
 * Канал «Отправить на Mac»: каждое подключение — пути до конца записи. Создаёт Node (права канала по умолчанию: писать
 * может только этот пользователь и администраторы); mu-drop.exe проверяет, что сервер канала — процесс того же пользователя.
 */
function startPipe({ name, onPaths, log = () => {}, netModule = net }) {
  const server = netModule.createServer((conn) => {
    let buf = "", size = 0;
    conn.setEncoding("utf8");
    conn.on("data", (d) => { size += Buffer.byteLength(d); if (size > PIPE_MAX_BYTES) { conn.destroy(); return; } buf += d; });
    conn.on("end", () => { const paths = pathsFromPipe(buf); if (paths.length) { try { onPaths(paths); } catch (_) {} } });
    conn.on("error", () => {});
  });
  server.on("error", (e) => log(`files-out: канал «Отправить на Mac» не открыт: ${e && e.code || e && e.message}`));
  server.listen(name);
  server.unref(); // канал не держит процесс живым
  return server;
}

/** Пути из командной строки: всё после «--send-to-mac» (Проводник: по одному пути; «Отправить» — все выбранные). */
function pathsFromArgv(argv) {
  const list = Array.isArray(argv) ? argv.map(String) : [];
  const i = list.indexOf(ARG);
  if (i < 0) return null;
  return list.slice(i + 1).filter((a) => a && !a.startsWith("--"));
}

/**
 * Собирает пути из нескольких запусков в один пакет: каждый новый путь продлевает ожидание на GATHER_MS; тишина —
 * отдать всё разом; запуски идут без конца — не дольше GATHER_MAX_MS с первого.
 */
class Gatherer {
  constructor(onBatch, { ms = GATHER_MS, maxMs = GATHER_MAX_MS, now = () => Date.now(), timers = { setTimeout, clearTimeout } } = {}) {
    Object.assign(this, { onBatch, ms, maxMs, now, timers });
    this.paths = []; this.seen = new Set(); this.timer = null; this.first = 0;
  }
  add(paths) {
    for (const p of paths || []) {
      if (typeof p !== "string" || !p) continue;
      const key = p.toLowerCase();
      if (this.seen.has(key)) continue;
      this.seen.add(key); this.paths.push(p);
    }
    if (!this.paths.length) return;
    if (!this.first) this.first = this.now();
    this.timers.clearTimeout(this.timer);
    const wait = Math.max(0, Math.min(this.ms, this.first + this.maxMs - this.now()));
    this.timer = this.timers.setTimeout(() => this.flush(), wait);
    this.timer?.unref?.();
  }
  flush() {
    const all = this.paths;
    this.paths = []; this.seen = new Set(); this.timer = null; this.first = 0;
    if (all.length) this.onBatch(all);
  }
}

/**
 * Очередь пакетов «Отправить на Mac»: пока идёт пакет, новые пути копятся и уходят одним следующим пакетом.
 * push — вернуть { queued: n } (тост «в очереди»); next — пакет закончился: отправить накопленное.
 */
class SendQueue {
  constructor({ busy, send, onResult = () => {}, log = () => {} }) {
    Object.assign(this, { busy, send, onResult, log });
    this.paths = []; this.seen = new Set();
  }
  get size() { return this.paths.length; }
  push(paths) {
    let added = 0;
    for (const p of paths || []) {
      const key = String(p).toLowerCase();
      if (!p || this.seen.has(key)) continue;
      this.seen.add(key); this.paths.push(p); added++;
    }
    this.log(`files-out: идёт пакет — ${added} в очереди (всего ${this.paths.length})`);
    return { queued: added };
  }
  next() {
    if (!this.paths.length || this.busy()) return;
    const all = this.paths;
    this.paths = []; this.seen = new Set();
    Promise.resolve().then(() => this.send(all)).then((r) => { if (r) this.onResult(r); }, () => this.onResult("io"));
  }
}

/**
 * Пути (Проводник, «Отправить», зона в окне) → пакет на Mac. sendPaths(paths): строка — почему нельзя: "off" (функция
 * выключена), "not-paired", "busy", "empty", "declined" (больше warnBytes — человек отказался); { queued } — в очереди.
 * Пока пакет готовится (collect, вопрос «больше 2 ГБ?») — новые пути тоже в очередь, а не «занято» (ревью pc-files №2,
 * Р2-6); готовка кончилась — очередь уходит, если отправка не началась.
 */
function sendPipeline({ enabled, paired, busy, collect, warnBytes, confirmLarge, sendFiles, onResult = () => {}, log = () => {} }) {
  let preparing = 0;
  const isBusy = () => !!busy() || preparing > 0;
  const queue = new SendQueue({ busy: isBusy, send: (paths) => sendPaths(paths), onResult, log });
  async function sendPaths(paths) {
    if (!enabled()) return "off";
    if (!paired()) return "not-paired";
    if (isBusy()) return queue.push(paths);
    preparing++;
    try {
      const { items, total } = await collect(paths);
      if (!items.length) return "empty";
      if (total > warnBytes && typeof confirmLarge === "function") {
        let ok = false;
        try { ok = await confirmLarge({ count: items.length, total }); } catch (_) { ok = false; }
        if (!ok) return "declined";
      }
      log(`files-out: на Mac — ${items.length} файл(ов), ${total} байт`);
      return sendFiles(items);
    } finally {
      preparing--;
      setImmediate(() => queue.next());
    }
  }
  return { sendPaths, queue, get preparing() { return preparing > 0; } };
}

/**
 * Применить: on — пункт нужен (Mac связан и функция включена). Не Windows или не установленная копия (exe — electron.exe
 * разработчика) — ничего не делаем. Повтор с тем же состоянием — без reg.exe. run — execFile (тесты).
 */
class ExplorerMenu {
  constructor({ exe = process.execPath, launcher = null, packaged = false, platform = process.platform, env = process.env, run = execFile, shell = null, fs = require("fs"), log = () => {} } = {}) {
    Object.assign(this, { exe, launcher, packaged, platform, env, run, shell, fs, log });
    this.applied = null; // { on, label }
  }

  get supported() { return this.platform === "win32" && this.packaged; }

  async apply({ on, label }) {
    if (!this.supported) return false;
    if (this.applied && this.applied.on === on && (!on || this.applied.label === label)) return true;
    const launcher = this.launcher && this.fs.existsSync?.(this.launcher) ? this.launcher : null;
    const steps = registryPlan({ exe: this.exe, launcher, label, on });
    let ok = true;
    for (const step of steps) {
      const err = await new Promise((resolve) => {
        try { this.run(systemTool("reg.exe", this.env), regArgs(step), { windowsHide: true, timeout: 5000 }, (e) => resolve(e)); } catch (e) { resolve(e); }
      });
      // Удалять нечего — не ошибка.
      if (err && step.op === "add") ok = false;
    }
    const appData = this.env.APPDATA;
    if (appData) {
      const lnk = sendToShortcut({ appData, exe: this.exe, launcher, label });
      try {
        if (on) { if (this.shell?.writeShortcutLink && !this.shell.writeShortcutLink(lnk.file, "replace", lnk.options)) ok = false; }
        else this.fs.rmSync(lnk.file, { force: true });
      } catch (_) { ok = false; }
    }
    this.log(`files-out: «Отправить на Mac» в Проводнике ${on ? "добавлено" : "убрано"}${ok ? "" : " (не всё вышло)"}`);
    this.applied = ok ? { on, label } : null;
    return ok;
  }
}

module.exports = { sendPipeline, VERB, KEYS, ARG, SENDTO_NAME, GATHER_MS, GATHER_MAX_MS, registryPlan, regArgs, sendToShortcut, pathsFromArgv, pipeName, pathsFromPipe,
  startPipe, Gatherer, SendQueue, ExplorerMenu };
