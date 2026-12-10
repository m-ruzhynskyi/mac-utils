"use strict";
// Папка настроек MU Station — прежняя %APPDATA%\Mac Utils Share, навсегда (этап «Имя и дизайн»). Electron берёт её имя из
// productName, а он теперь «MU Station»: без этого после обновления приложение начало бы с пустой папки — без связи с Mac,
// ключа ПК, подключений и «Зимы». Ставится до app ready и до requestSingleInstanceLock (блокировка живёт в userData).
// Туда же — данные страниц (sessionData: localStorage страницы трансляции) и журналы (logs\mu-link.log), как было.

const path = require("path");

const LEGACY_DIR = "Mac Utils Share";

/** → путь папки настроек (или null — не Electron). */
function keepUserData(app) {
  if (typeof app?.setPath !== "function" || typeof app?.getPath !== "function") return null;
  const dir = path.join(app.getPath("appData"), LEGACY_DIR);
  app.setPath("userData", dir);
  try { app.setPath("sessionData", dir); } catch (_) {}
  try { app.setAppLogsPath?.(path.join(dir, "logs")); } catch (_) {}
  return dir;
}

module.exports = { keepUserData, LEGACY_DIR };
