"use strict";
// Чек-лист «Сервер» («Сервер и RDP» в окне MU Station): ПК без монитора, к которому подключаются по RDP. Только ЧИТАЕТ
// настройки Windows (reg query, powercfg /query) — ничего не меняет и системных окон не открывает. «Как» — короткая
// инструкция в самом окне. Пароль автовхода (DefaultPassword) не читается никогда: только флаг AutoAdminLogon.

const { systemTool } = require("../link/system-tool");

const WINLOGON = "HKLM\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Winlogon";
const WU_UX = "HKLM\\SOFTWARE\\Microsoft\\WindowsUpdate\\UX\\Settings";
const SLEEP_GUIDS = ["SCHEME_CURRENT", "SUB_SLEEP", "STANDBYIDLE"];

/** Значение из вывода `reg query … /v Name`: строка или число (REG_DWORD → число), нет — null. */
function parseReg(text, name) {
  const re = new RegExp(`^\\s*${name}\\s+(REG_\\w+)\\s+(.*?)\\s*$`, "mi");
  const m = re.exec(String(text || ""));
  if (!m) return null;
  if (m[1] === "REG_DWORD") { const n = parseInt(m[2], 16); return Number.isFinite(n) ? n : null; }
  return m[2];
}

/**
 * Сон от сети из `powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE`: секунды (0 — никогда) или null. Подписи в выводе
 * переведены на язык Windows, поэтому берём два последних шестнадцатеричных индекса: сначала «от сети», потом «от батареи».
 */
function parseSleepAc(text) {
  const all = [...String(text || "").matchAll(/:\s*0x([0-9a-f]{8})\s*$/gim)].map((m) => parseInt(m[1], 16));
  return all.length >= 2 ? all[all.length - 2] : null;
}

const hh = (n) => String(n).padStart(2, "0");

/**
 * Название выпуска для людей. os.version() берёт ProductName из реестра, а там у Windows 11 до сих пор «Windows 10 Pro» —
 * поправляем по номеру сборки (Windows 11 — с 22000).
 */
function editionName(version, release) {
  const v = String(version || "").trim();
  const build = Number(String(release || "").split(".")[2]);
  return build >= 22000 ? v.replace(/^Windows 10\b/, "Windows 11") : v;
}

/**
 * Пункты чек-листа из прочитанного. facts: { os, autostart (true/false/null), sleepAc (с|null), autoLogon (0/1/"0"/"1"/null),
 * activeStart, activeEnd (часы|null) }. → [{ id, state, p }]: state "ok" | "warn" | "q" (не проверить отсюда), p — параметры
 * текстов. Тексты — по ключам station.check.<id>.<state>.title|detail|how (ui/view.js, i18n/station).
 */
function items(facts = {}) {
  const out = [];
  const os = String(facts.os || "");
  out.push({ id: "edition", state: !os ? "q" : /home/i.test(os) ? "warn" : "ok", p: { os } });
  if (facts.sleepAc === 0) out.push({ id: "sleep", state: "ok", p: {} });
  else if (Number.isFinite(facts.sleepAc)) out.push({ id: "sleep", state: "warn", p: { n: Math.round(facts.sleepAc / 60) } });
  else out.push({ id: "sleep", state: "q", p: {} });
  out.push({ id: "autostart", state: facts.autostart === true ? "ok" : facts.autostart === false ? "warn" : "q", p: {} });
  const al = facts.autoLogon == null ? null : String(facts.autoLogon).trim();
  out.push({ id: "autologon", state: al === "1" ? "ok" : "warn", p: {} });
  if (Number.isFinite(facts.activeStart) && Number.isFinite(facts.activeEnd)) out.push({ id: "wu", state: "ok", p: { start: hh(facts.activeStart), end: hh(facts.activeEnd) } });
  else out.push({ id: "wu", state: "q", p: {} });
  out.push({ id: "power-loss", state: "q", p: {} });
  return out;
}

const summary = (list) => ({ ok: list.filter((i) => i.state === "ok").length, total: list.length, warn: list.filter((i) => i.state === "warn").length });

/** Прочитать факты Windows (только чтение). execFile — child_process.execFile; на других системах — пусто. */
function readFacts({ execFile, platform = process.platform, os = require("os"), autostart = () => null, timeout = 4000 } = {}) {
  const run = (file, args) => new Promise((resolve) => {
    if (platform !== "win32" || typeof execFile !== "function") return resolve("");
    try { execFile(file, args, { windowsHide: true, timeout }, (err, stdout) => resolve(err ? "" : String(stdout || ""))); } catch (_) { resolve(""); }
  });
  let edition = "";
  try { edition = editionName(typeof os.version === "function" ? os.version() : "", os.release?.()); } catch (_) {}
  return Promise.all([
    run(systemTool("powercfg.exe"), ["/query", ...SLEEP_GUIDS]),
    run(systemTool("reg.exe"), ["query", WINLOGON, "/v", "AutoAdminLogon"]),
    run(systemTool("reg.exe"), ["query", WU_UX, "/v", "ActiveHoursStart"]),
    run(systemTool("reg.exe"), ["query", WU_UX, "/v", "ActiveHoursEnd"]),
  ]).then(([sleep, logon, start, end]) => ({
    os: edition,
    autostart: (() => { try { return autostart(); } catch (_) { return null; } })(),
    sleepAc: parseSleepAc(sleep),
    autoLogon: parseReg(logon, "AutoAdminLogon"),
    activeStart: parseReg(start, "ActiveHoursStart"),
    activeEnd: parseReg(end, "ActiveHoursEnd"),
  }));
}

module.exports = { items, summary, readFacts, parseReg, parseSleepAc, editionName };
