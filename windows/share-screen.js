"use strict";
// Экран трансляции (главное окно Share — страница ретранслятора: «Транслировать свой экран» / «Смотреть») можно выключить
// («сейчас он мне не надо»). Выключен — окно не открывается при запуске Share и не всплывает; Share живёт в трее, MU Link
// (связь, буфер, файлы, ссылки, блокировка, ДБЖ) и «Удалённые подключения» работают как обычно. Включить — галочка в трее.
// Выбор — %APPDATA%\Mac Utils Share\share-screen.json (как links.json).
//
// Заодно (тест беты 1690345): раньше закрытие главного окна завершало весь Share — связь с Mac рвалась кодом 1000 и порт
// больше не открывался. Теперь Share всегда остаётся в трее (этап «Сервер»); выйти — «Выйти из Mac Utils Share».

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
 * Закрыли главное окно или окон не осталось: остаться в трее? Да, если трей есть (иначе Share не достать). Этап «Сервер»:
 * раньше без связанного Mac при включённом экране Share выходил — на ПК 24/7 это гасило автозапуск, правила RDP и
 * обновления до следующего входа. Выйти — «Выйти из Mac Utils Share» в трее.
 */
function stayInTray({ hasTray }) {
  return !!hasTray;
}

/** Пункты трея: выключатель экрана и выход (без него при «остаться в трее» Share было бы не закрыть). */
function trayItems({ enabled, onToggle, onQuit }) {
  return [
    { label: "Экран трансляции", type: "checkbox", checked: !!enabled, click: () => onToggle(!enabled) },
    { label: "Выйти из Mac Utils Share", click: onQuit },
  ];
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

module.exports = { ScreenPrefs, stayInTray, trayItems, logErrors, watchProcesses };
