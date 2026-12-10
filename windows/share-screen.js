"use strict";
// «Трансляция экрана» (окно со страницей ретранслятора: «Транслировать свой экран» / «Смотреть») — функция каталога
// MU Station, её можно выключить («сейчас она мне не нужна»). Выключена — окна трансляции нет ни в трее, ни в окне MU Station;
// MU Link (связь, буфер, файлы, ссылки, блокировка, ДБЖ) и остальное работают как обычно. Включить — в «Функциях».
// Выбор — %APPDATA%\Mac Utils Share\share-screen.json (как links.json).
//
// Заодно (тест беты 1690345): раньше закрытие главного окна завершало всё приложение — связь с Mac рвалась кодом 1000 и
// порт больше не открывался. Теперь MU Station всегда остаётся в трее (этап «Сервер»); выйти — «Выйти из MU Station…».

const fs = require("fs");

class ScreenPrefs {
  constructor(file) {
    this.file = file || null;
    this.enabled = true;
    if (this.file) { try { this.enabled = JSON.parse(fs.readFileSync(this.file, "utf8")).enabled !== false; } catch (_) {} }
  }

  set(enabled) {
    this.enabled = !!enabled;
    if (this.file) { try { fs.writeFileSync(this.file, JSON.stringify({ enabled: this.enabled })); } catch (_) {} }
  }
}

/**
 * Закрыли окно или окон не осталось: остаться в трее? Да, если трей есть (иначе приложение не достать). Этап «Сервер»:
 * раньше без связанного Mac при включённом экране приложение выходило — на ПК 24/7 это гасило автозапуск, правила RDP и
 * обновления до следующего входа. Выйти — «Выйти из MU Station…» в трее.
 */
function stayInTray({ hasTray }) {
  return !!hasTray;
}

/**
 * Исключения main process — в журнал, без системного окна ошибки Electron поверх всего (бета 1690345: ошибка в таймере
 * общего буфера). Только в Electron: в node --test обработчик спрятал бы падения тестов. Ставится один раз на процесс.
 */
let errorsLogged = false;
function logErrors(log, proc = process) {
  if (errorsLogged || !proc.versions?.electron) return false;
  errorsLogged = true;
  const line = (kind, e) => { try { log(`share: ${kind}: ${String((e && (e.stack || e.message)) || e).slice(0, 1500)}`); } catch (_) {} };
  proc.on("uncaughtException", (e) => line("ошибка в main", e));
  proc.on("unhandledRejection", (e) => line("необработанный отказ в main", e));
  // Последняя строка журнала при любом выходе процесса (журнал ПК 29.11 обрывался без следа).
  proc.on("exit", (code) => { try { log(`share: процесс завершён (код ${code})`); } catch (_) {} });
  return true;
}

/**
 * Падения частей Electron — в журнал: страница окна (render-process-gone) и служебные процессы (GPU, utility, …).
 * Только причина и код, без адресов страниц.
 */
function watchProcesses(app, log) {
  app.on("render-process-gone", (_e, contents, d) => {
    let title = "";
    try { title = contents?.getTitle?.() || ""; } catch (_) {}
    log(`share: страница${title ? " «" + title.slice(0, 60) + "»" : ""} упала (${d?.reason || "?"}, код ${d?.exitCode ?? "—"})`);
  });
  app.on("child-process-gone", (_e, d) => {
    log(`share: процесс ${d?.type || "?"}${d?.name ? " " + d.name : ""} завершился (${d?.reason || "?"}, код ${d?.exitCode ?? "—"})`);
  });
}

module.exports = { ScreenPrefs, stayInTray, logErrors, watchProcesses };
