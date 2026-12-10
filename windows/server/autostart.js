"use strict";
// Автозапуск MU Station при входе в Windows (этап «Сервер»): запись Run в HKCU, «Диспетчер задач → Автозагрузка» её
// показывает и может выключить (StartupApproved). Удаление MU Station убирает запись (installer/autostart.nsh).
//
// Имя записи Run и exe — прежние, «Mac Utils Share» (package.json → build.executableName): разрешения брандмауэра Windows
// и Norton привязаны к пути exe, новое имя после тихого ночного обновления с 1.3.x отрезало бы Mac от ПК. Запись и exe те же,
// что у 1.3.x, — переносить при обновлении нечего, выбор «Диспетчера задач» остаётся. В «Диспетчере задач» видно
// описание exe — «MU Station».

const AUTOSTART_ARG = "--autostart";
const LOGIN_NAME = "Mac Utils Share"; // имя записи Run, как у 1.3.x (её же убирает удаление — installer/autostart.nsh)

const usable = (app, platform) => platform === "win32" && !!app?.isPackaged && typeof app.setLoginItemSettings === "function";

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

module.exports = { applyAutostart, autostartActive, launchedAtLogin, AUTOSTART_ARG, LOGIN_NAME };
