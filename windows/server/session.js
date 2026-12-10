"use strict";
// Сеанс Windows, в котором работает Share: консоль или RDP, активен, отключён, заблокирован (этап «Сервер», мини-ПК 24/7
// с входом по RDP с Mac). Источник — mu-audio.exe session (WTSQuerySessionInformation раз в 2 с, строка JSON при смене).
// Без помощника (тесты, не Windows) — из SESSIONNAME один раз: «RDP-Tcp#…» — RDP, иначе консоль, состояние неизвестно.
// Только чтение; сеанс ничем не управляется.

const HELPER_ARGS = ["session"];
const RESTART_MS = [2000, 10000, 60000]; // помощник упал — перезапуск с паузой; дальше — раз в минуту
const STABLE_MS = 60_000; // прожил столько — следующее падение снова с короткой паузы
const WTS = { active: 0, connected: 1, disconnected: 4 };

/**
 * Строка помощника → сеанс:
 * { kind: "console" | "rdp", state: "active" | "locked" | "disconnected" | "unknown", client, address, width, height,
 *   rdpClipboard }. Не JSON или без полей — null.
 */
function parseLine(line) {
  let d;
  try { d = JSON.parse(String(line || "").trim()); } catch (_) { return null; }
  if (!d || typeof d !== "object" || !Number.isInteger(d.proto) || !Number.isInteger(d.state)) return null;
  const kind = d.proto === 2 ? "rdp" : "console";
  let state = "unknown";
  if (d.state === WTS.disconnected) state = "disconnected";
  else if (d.state === WTS.active || d.state === WTS.connected) state = d.locked === 1 ? "locked" : "active";
  const text = (v, max) => (typeof v === "string" ? v.replace(/[\u0000-\u001f]/g, "").trim().slice(0, max) : "");
  const size = (v) => (Number.isInteger(v) && v > 0 && v < 100000 ? v : null);
  return {
    kind, state,
    client: kind === "rdp" ? text(d.client, 64) : "",
    address: kind === "rdp" && /^\d{1,3}(\.\d{1,3}){3}$/.test(text(d.addr, 15)) ? text(d.addr, 15) : "",
    width: kind === "rdp" ? size(d.w) : null,
    height: kind === "rdp" ? size(d.h) : null,
    rdpClipboard: kind === "rdp" && d.rdpclip === 1,
  };
}

/** Без помощника: SESSIONNAME задаётся при входе («Console», «RDP-Tcp#3»); отключения он не показывает. */
function fromEnvironment(env = process.env) {
  const name = String(env.SESSIONNAME || "");
  return { kind: /^rdp-/i.test(name) ? "rdp" : "console", state: "unknown", client: "", address: "", width: null, height: null, rdpClipboard: false };
}

/** Одинаковы ли два сеанса (чтобы не дёргать правила и Mac без смены). */
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

/** Коротко для журнала и трея — без имени клиента и адреса. */
function describe(s) {
  if (!s) return "Сеанс: неизвестно";
  if (s.kind === "rdp") {
    if (s.state === "disconnected") return "Сеанс RDP отключён";
    if (s.state === "locked") return "Сеанс RDP заблокирован";
    return `Сеанс RDP${s.width && s.height ? ` · ${s.width}×${s.height}` : ""}`;
  }
  if (s.state === "disconnected") return "Сеанс отключён";
  if (s.state === "locked") return "Консоль заблокирована";
  return "Консоль";
}

/**
 * Следит за сеансом: onChange(session) — при запуске и при каждой смене. Помощник упал — перезапуск (RESTART_MS), пока
 * не остановят. Нет помощника — один раз fromEnvironment().
 */
function watchSession(spawn, onChange, { helper, exists = require("fs").existsSync, log = () => {}, env = process.env,
  timers = { set: setTimeout, clear: clearTimeout }, restartMs = RESTART_MS, now = Date.now } = {}) {
  let current = null, child = null, stopped = false, fails = 0, retry = null, startedAt = 0;
  const emit = (s) => { if (!s || same(s, current)) return; current = s; try { onChange(s); } catch (e) { log(`server: сеанс: ${e && e.message}`); } };
  if (!helper || !exists(helper)) {
    log(`server: помощник mu-audio.exe не найден — сеанс по SESSIONNAME, без отключений`);
    emit(fromEnvironment(env));
    return { get current() { return current; }, stop() {} };
  }
  const launch = () => {
    startedAt = now();
    try { child = spawn(helper, HELPER_ARGS, { stdio: ["pipe", "pipe", "ignore"], windowsHide: true }); } catch (e) {
      log(`server: наблюдатель сеанса не запустился: ${e.message || e}`); emit(fromEnvironment(env)); return;
    }
    let buf = "";
    child.stdout?.on("data", (d) => {
      buf += d.toString("utf8");
      if (buf.length > 65536) buf = "";
      let i;
      while ((i = buf.indexOf("\n")) >= 0) {
        const s = parseLine(buf.slice(0, i)); buf = buf.slice(i + 1);
        if (s) emit(s);
      }
    });
    child.on("error", (e) => log(`server: наблюдатель сеанса: ${e.message || e}`));
    child.on("exit", (code) => {
      if (stopped) return;
      // Счёт падений сбрасывает только помощник, проживший минуту: печатает строку и сразу падает — паузы растут (ревью #273).
      if (now() - startedAt >= STABLE_MS) fails = 0;
      const wait = restartMs[Math.min(fails, restartMs.length - 1)];
      fails++;
      log(`server: наблюдатель сеанса вышел (код ${code ?? "—"}), перезапуск через ${Math.round(wait / 1000)} с`);
      retry = timers.set(() => { retry = null; if (!stopped) launch(); }, wait);
      retry?.unref?.();
    });
  };
  launch();
  return {
    get current() { return current; },
    stop() {
      stopped = true;
      timers.clear(retry);
      try { child?.stdin?.end("\n"); } catch (_) {}
      const c = child;
      setTimeout(() => { try { c?.kill(); } catch (_) {} }, 2000).unref?.();
    },
  };
}

module.exports = { parseLine, fromEnvironment, describe, watchSession, same, HELPER_ARGS, RESTART_MS, STABLE_MS };
