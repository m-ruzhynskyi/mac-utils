"use strict";
// Чек-лист «Сервер» («Сервер и RDP» в окне MU Station): ПК без монитора, к которому подключаются по RDP. Только ЧИТАЕТ
// настройки Windows (reg query, powercfg /query) — ничего не меняет и системных окон не открывает. «Как» — короткая
// инструкция в самом окне. Пароль автовхода (DefaultPassword) не читается никогда: только флаг AutoAdminLogon.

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
 * activeStart, activeEnd (часы|null) }. state: "ok" | "warn" | "q" (не проверить отсюда).
 */
function items(facts = {}) {
  const out = [];
  const os = String(facts.os || "");
  if (!os) out.push({ id: "edition", state: "q", title: "Выпуск Windows", detail: "не удалось узнать", how: "Параметры → Система → О системе: нужен выпуск Pro — в Home нет RDP-сервера." });
  else if (/home/i.test(os)) out.push({ id: "edition", state: "warn", title: os, detail: "в Home нет RDP-сервера — подключиться по RDP нельзя", how: "Нужен выпуск Windows Pro: Параметры → Система → Активация → «Изменить выпуск»." });
  else out.push({ id: "edition", state: "ok", title: os, detail: "RDP-сервер есть" });

  if (facts.sleepAc === 0) out.push({ id: "sleep", state: "ok", title: "Сон: никогда", detail: "Mac не потеряет связь" });
  else if (Number.isFinite(facts.sleepAc)) out.push({ id: "sleep", state: "warn", title: `Сон через ${Math.round(facts.sleepAc / 60)} мин`, detail: "уснувший ПК пропадает для Mac и RDP", how: "Параметры → Система → Питание → «Переводить в спящий режим» → «Никогда» (от сети)." });
  else out.push({ id: "sleep", state: "q", title: "Сон", detail: "не удалось прочитать", how: "Параметры → Система → Питание → «Переводить в спящий режим» → «Никогда» (от сети)." });

  if (facts.autostart === true) out.push({ id: "autostart", state: "ok", title: "Автозапуск MU Station" });
  else if (facts.autostart === false) out.push({ id: "autostart", state: "warn", title: "Автозапуск MU Station выключен", detail: "после перезагрузки связь с Mac не поднимется сама", how: "Включите «Автозапуск» в «Функциях». Если он включён, а здесь выключен — включите MU Station в «Диспетчере задач → Автозагрузка»." });
  else out.push({ id: "autostart", state: "q", title: "Автозапуск MU Station", detail: "проверяется только в установленной версии" });

  const al = facts.autoLogon == null ? null : String(facts.autoLogon).trim();
  if (al === "1") out.push({ id: "autologon", state: "ok", title: "Автовход Windows", detail: "после перезагрузки MU Station запускается сам" });
  else out.push({ id: "autologon", state: "warn", title: "Автовход Windows выключен", detail: "после перезагрузки связь с Mac — только после входа по RDP", how: "Без автовхода MU Station стартует, когда вы войдёте по RDP. Автовход включают в «netplwiz» (снять «Требовать ввод имени пользователя и пароля») или утилитой Autologon от Microsoft. Решать вам: пароль тогда хранится в Windows." });

  if (Number.isFinite(facts.activeStart) && Number.isFinite(facts.activeEnd)) out.push({ id: "wu", state: "ok", title: `Windows Update: активные часы ${hh(facts.activeStart)}–${hh(facts.activeEnd)}`, detail: "в это время Windows не перезагружается сама" });
  else out.push({ id: "wu", state: "q", title: "Windows Update: активные часы", detail: "не заданы или не прочитать", how: "Параметры → Центр обновления Windows → Дополнительные параметры → «Период активности»: часы, когда вы работаете по RDP." });

  out.push({ id: "power-loss", state: "q", title: "Включаться после пропажи света", detail: "настройка BIOS, проверить вручную", how: "В BIOS/UEFI: «Restore on AC Power Loss» (или «After Power Failure») → «Power On». Без неё после отключения света ПК останется выключенным." });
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
    run("powercfg.exe", ["/query", ...SLEEP_GUIDS]),
    run("reg.exe", ["query", WINLOGON, "/v", "AutoAdminLogon"]),
    run("reg.exe", ["query", WU_UX, "/v", "ActiveHoursStart"]),
    run("reg.exe", ["query", WU_UX, "/v", "ActiveHoursEnd"]),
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
