"use strict";
// Автозапуск MU Station при входе в Windows (этап «Сервер»): запись Run в HKCU, «Диспетчер задач → Автозагрузка» её
// показывает и может выключить (StartupApproved). Удаление MU Station убирает запись (installer/autostart.nsh).
//
// Переименование (этап «Имя и дизайн»): до 1.4 приложение звалось «Mac Utils Share», exe — «Mac Utils Share.exe», запись
// Run — «Mac Utils Share». Обновление ставит «MU Station.exe» в ту же папку (package.json → name не менялся), и старая
// запись указывает на exe, которого больше нет. Первый запуск MU Station переносит её: убирает старую и ставит «MU Station»
// на новый exe, сохраняя выбор «Диспетчера задач» (выключенная там остаётся выключенной).

const path = require("path");

const AUTOSTART_ARG = "--autostart";
const LOGIN_NAME = "MU Station";
const OLD_LOGIN_NAME = "Mac Utils Share";
const OLD_EXE = "Mac Utils Share.exe";

const usable = (app, platform) => platform === "win32" && !!app?.isPackaged && typeof app.setLoginItemSettings === "function";
const samePath = (a, b) => String(a || "").toLowerCase() === String(b || "").toLowerCase();

/** MU Station запущен автозапуском Windows (не человеком): главное окно не открываем. */
const launchedAtLogin = (argv = process.argv) => argv.includes(AUTOSTART_ARG);

/**
 * Включить или выключить автозапуск: только у установленного приложения (не у electron.exe в разработке). Ставится при
 * первом запуске и при смене выключателя — не при каждом запуске: иначе выключенный в «Диспетчере задач» включался бы снова.
 */
function applyAutostart(app, on, { log = () => {}, platform = process.platform, execPath = process.execPath } = {}) {
  if (!usable(app, platform)) return false;
  try {
    app.setLoginItemSettings({ openAtLogin: !!on, enabled: !!on, name: LOGIN_NAME, path: execPath, args: [AUTOSTART_ARG] });
    return true;
  } catch (e) { log(`server: автозапуск не применён: ${e && e.message}`); return false; }
}

/**
 * Перенос записи «Mac Utils Share» на «MU Station.exe». Нет старой записи — ничего (null). Есть — { enabled }: выключенная
 * в «Диспетчере задач» переносится выключенной. getLoginItemSettings на Windows отдаёт записи для заданного exe, поэтому
 * спрашиваем про старый путь в той же папке.
 */
function migrateAutostart(app, { log = () => {}, platform = process.platform, execPath = process.execPath } = {}) {
  if (!usable(app, platform) || typeof app.getLoginItemSettings !== "function") return null;
  const oldPath = path.win32.join(path.win32.dirname(execPath), OLD_EXE);
  if (samePath(oldPath, execPath)) return null;
  let items = [];
  try { items = app.getLoginItemSettings({ path: oldPath, args: [AUTOSTART_ARG] })?.launchItems || []; } catch (_) { items = []; }
  const old = items.filter((i) => i && (i.scope || "user") === "user" && (samePath(i.path, oldPath) || i.name === OLD_LOGIN_NAME));
  if (!old.length) return null;
  const enabled = old.some((i) => i.enabled !== false);
  try {
    for (const i of old) app.setLoginItemSettings({ openAtLogin: false, name: i.name || OLD_LOGIN_NAME, path: oldPath, args: Array.isArray(i.args) ? i.args : [AUTOSTART_ARG] });
    app.setLoginItemSettings({ openAtLogin: true, enabled, name: LOGIN_NAME, path: execPath, args: [AUTOSTART_ARG] });
  } catch (e) { log(`server: автозапуск не перенесён: ${e && e.message}`); return null; }
  log(`server: автозапуск перенесён с «${OLD_LOGIN_NAME}» на «${LOGIN_NAME}» (${enabled ? "вкл" : "выключен в Диспетчере задач — так и остаётся"})`);
  return { enabled };
}

/**
 * Запустится ли MU Station при входе на самом деле (запись есть и не выключена в «Диспетчере задач»). null — неизвестно
 * (не Windows, разработка).
 */
function autostartActive(app, { platform = process.platform, execPath = process.execPath } = {}) {
  if (!usable(app, platform) || typeof app.getLoginItemSettings !== "function") return null;
  try {
    const s = app.getLoginItemSettings({ path: execPath, args: [AUTOSTART_ARG] });
    return typeof s?.executableWillLaunchAtLogin === "boolean" ? s.executableWillLaunchAtLogin : !!s?.openAtLogin;
  } catch (_) { return null; }
}

module.exports = { applyAutostart, migrateAutostart, autostartActive, launchedAtLogin, AUTOSTART_ARG, LOGIN_NAME, OLD_LOGIN_NAME, OLD_EXE };
