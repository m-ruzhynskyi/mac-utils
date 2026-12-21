"use strict";
// Перезагрузка, выключение и сон ПК по команде человека с Mac (docs/mu-link-protocol.md §6.8). Решение 29.11 («Share ПК
// не выключает») отменено только для таких ручных команд: выключение при пропаже света — по-прежнему у ViewPower.
// Без окон и звука на ПК: shutdown.exe без отсчёта, сон — PowerShell без окна.
const { spawn } = require("child_process");
const path = require("path");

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
 * при включённой гибернации тот уводит ПК в гибернацию. SetSuspendState возвращается только после пробуждения (true) или
 * сразу с false — сон не вышел (запрещён политикой, Modern Standby): тогда код 2. Холодный PowerShell с Add-Type
 * стартует 1–3 с, поэтому скрипт печатает `SLEEP_MARK` прямо перед SetSuspendState: ответ Mac — через `SLEEP_SETTLE_MS`
 * после метки, если процесс ещё жив (ПК засыпает), или по коду выхода, если он вышел раньше. Всё — в `SLEEP_TIMEOUT_MS`,
 * меньше 6 с ожидания `ack` на Mac; не успели — `win-timeout` (Mac ждёт, пропадёт ли ПК).
 */
const SLEEP_MARK = "MU-SLEEP";
const SLEEP_SCRIPT = "Add-Type -AssemblyName System.Windows.Forms; [Console]::Out.WriteLine('" + SLEEP_MARK + "'); [Console]::Out.Flush(); " +
  "if (-not [System.Windows.Forms.Application]::SetSuspendState('Suspend', $false, $false)) { exit 2 }";
const SLEEP_SETTLE_MS = 1500;
const SLEEP_TIMEOUT_MS = 5000;

/**
 * Полный путь к программе Windows: короткое имя Windows ищет сначала в текущей папке и в PATH — там мог лежать чужой
 * shutdown.exe.
 */
function systemTool(name, env = process.env) {
  const sys32 = path.win32.join(env.SystemRoot || env.windir || "C:\\Windows", "System32");
  return name === "powershell.exe" ? path.win32.join(sys32, "WindowsPowerShell", "v1.0", name) : path.win32.join(sys32, name);
}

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
function perform(action, { force = false, run = spawn, platform = process.platform, timeoutMs, settleMs = SLEEP_SETTLE_MS, env = process.env } = {}) {
  if (!ACTIONS.includes(action)) return Promise.resolve("unsupported");
  if (platform !== "win32") return Promise.resolve("unsupported");
  const sleep = action === "sleep";
  const [file, args] = sleep ? [systemTool("powershell.exe", env), sleepArgs()] : [systemTool("shutdown.exe", env), shutdownArgs(action, force)];
  const limit = timeoutMs ?? (sleep ? SLEEP_TIMEOUT_MS : 4000);
  return new Promise((resolve) => {
    let done = false;
    const finish = (v) => { if (!done) { done = true; clearTimeout(timer); clearTimeout(settle); resolve(v); } };
    // shutdown.exe выходит сразу; не вышел за timeoutMs — ответим Mac, что не знаем (он ждёт, пропадёт ли ПК).
    const timer = setTimeout(() => finish("win-timeout"), limit);
    let settle = null;
    let child;
    const stdio = sleep ? ["ignore", "pipe", "ignore"] : "ignore";
    try { child = run(file, args, { windowsHide: true, stdio }); } catch (e) { return finish(String(e && e.message || e)); }
    child.on("error", (e) => finish(String(e && e.message || e)));
    // Сон: через settleMs после метки процесс жив — ПК засыпает; вышел раньше — по коду (2 — SetSuspendState вернул false).
    if (sleep && child.stdout) {
      let out = "";
      child.stdout.on("data", (chunk) => {
        if (settle !== null) return;
        out += String(chunk);
        if (out.includes(SLEEP_MARK)) settle = setTimeout(() => finish(null), settleMs);
      });
    }
    child.on("exit", (code) => finish(exitToError(code)));
  });
}

module.exports = { ACTIONS, shutdownArgs, sleepArgs, exitToError, perform, systemTool, SLEEP_SCRIPT, SLEEP_MARK, SLEEP_SETTLE_MS, SLEEP_TIMEOUT_MS };
