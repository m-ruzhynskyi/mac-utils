"use strict";
// Перезагрузка, выключение и сон ПК по команде человека с Mac (docs/mu-link-protocol.md §6.8). Решение 29.11 («Share ПК
// не выключает») отменено только для таких ручных команд: выключение при пропаже света — по-прежнему у ViewPower.
// Без окон и звука на ПК: shutdown.exe без отсчёта, сон — PowerShell без окна.
const { spawn } = require("child_process");

/** Команды §6.8. */
const ACTIONS = ["restart", "shutdown", "sleep"];

/**
 * Аргументы shutdown.exe. `/t 0` без `/f` — мягко: программы с несохранённым могут попросить сохранить (на самом ПК).
 * Отсчёт не ставим: при `/t` больше 0 Windows сам добавляет `/f`, и всё закрылось бы без сохранения.
 * `/d p:0:0` — «плановое, другое» в журнале Windows. `force` — `/f`: программы закрываются без сохранения.
 * `/s` — полное выключение (не гибридное): Wake-on-LAN из него надёжнее.
 */
function shutdownArgs(action, force = false) {
  if (action !== "restart" && action !== "shutdown") return null;
  return [action === "restart" ? "/r" : "/s", "/t", "0", "/d", "p:0:0", ...(force === true ? ["/f"] : [])];
}

/**
 * Сон без гибернации: SetSuspendState(Suspend, force=false, disableWakeEvent=false). Не `rundll32 powrprof.dll,SetSuspendState`:
 * при включённой гибернации тот уводит ПК в гибернацию. SetSuspendState возвращается только после пробуждения, поэтому
 * ответ Mac — как только процесс запустился.
 */
const SLEEP_SCRIPT = "Add-Type -AssemblyName System.Windows.Forms; [void][System.Windows.Forms.Application]::SetSuspendState('Suspend', $false, $false)";

function sleepArgs() {
  return ["-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", SLEEP_SCRIPT];
}

/** Код выхода shutdown.exe → ответ `ack`: null — получилось, иначе `win-<код>` (5 — нет прав, 1115/1190 — уже выключается). */
function exitToError(code) {
  if (code === 0) return null;
  return Number.isInteger(code) ? `win-${code}` : "win-exit";
}

/**
 * Выполнить команду. null — Windows приняла команду, строка — причина для `ack`.
 * run — для тестов (по умолчанию child_process.spawn); platform — чтобы тесты на Mac/Linux не трогали систему.
 */
function perform(action, { force = false, run = spawn, platform = process.platform, timeoutMs = 4000 } = {}) {
  if (!ACTIONS.includes(action)) return Promise.resolve("unsupported");
  if (platform !== "win32") return Promise.resolve("unsupported");
  const sleep = action === "sleep";
  const [file, args] = sleep ? ["powershell.exe", sleepArgs()] : ["shutdown.exe", shutdownArgs(action, force)];
  return new Promise((resolve) => {
    let done = false;
    const finish = (v) => { if (!done) { done = true; clearTimeout(timer); resolve(v); } };
    // shutdown.exe выходит сразу; не вышел за timeoutMs — ответим Mac, что не знаем (он покажет «ПК не подтвердил» сам).
    const timer = setTimeout(() => finish("win-timeout"), timeoutMs);
    let child;
    try { child = run(file, args, { windowsHide: true, stdio: "ignore" }); } catch (e) { return finish(String(e && e.message || e)); }
    child.on("error", (e) => finish(String(e && e.message || e)));
    if (sleep) child.on("spawn", () => finish(null));
    child.on("exit", (code) => finish(sleep ? (code === 0 ? null : exitToError(code)) : exitToError(code)));
  });
}

module.exports = { ACTIONS, shutdownArgs, sleepArgs, exitToError, perform, SLEEP_SCRIPT };
