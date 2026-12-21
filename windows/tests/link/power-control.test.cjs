"use strict";
// §6.8: команды питания с Mac — аргументы shutdown.exe, коды выхода, сон. shutdown.exe и PowerShell здесь не запускаются.
const test = require("node:test");
const assert = require("node:assert/strict");
const { EventEmitter } = require("events");
const pc = require("../../link/power-control");

/** Подставной spawn: запоминает вызов и отдаёт процесс, который «выходит» с кодом. */
function fakeRun({ code = 0, spawnEvent = true, exit = true, error = null, exitAfterMs = 0, markAfterMs = null } = {}) {
  const calls = [];
  const run = (file, args, opts) => {
    calls.push({ file, args, opts });
    const child = new EventEmitter();
    child.stdout = new EventEmitter();
    // Сон: PowerShell печатает метку перед SetSuspendState (кусками — как бывает с конвейером).
    if (markAfterMs !== null) setTimeout(() => { child.stdout.emit("data", Buffer.from("MU-")); child.stdout.emit("data", Buffer.from("SLEEP\r\n")); }, markAfterMs);
    setImmediate(() => {
      if (error) return child.emit("error", new Error(error));
      if (spawnEvent) child.emit("spawn");
      if (exit) setTimeout(() => child.emit("exit", code), exitAfterMs);
    });
    return child;
  };
  return { run, calls };
}

test("аргументы: мягко без /f и без отсчёта; /f — только force: true; /s — полное выключение", () => {
  assert.deepEqual(pc.shutdownArgs("restart"), ["/r", "/t", "0", "/d", "p:0:0"]);
  assert.deepEqual(pc.shutdownArgs("shutdown"), ["/s", "/t", "0", "/d", "p:0:0"]);
  assert.deepEqual(pc.shutdownArgs("shutdown", true), ["/s", "/t", "0", "/d", "p:0:0", "/f"]);
  assert.deepEqual(pc.shutdownArgs("restart", "true"), ["/r", "/t", "0", "/d", "p:0:0"], "строка — не force");
  assert.equal(pc.shutdownArgs("sleep"), null);
  assert.ok(!pc.shutdownArgs("shutdown").includes("/hybrid"));
});

test("коды выхода shutdown.exe → ack", () => {
  assert.equal(pc.exitToError(0), null);
  assert.equal(pc.exitToError(5), "win-5");
  assert.equal(pc.exitToError(1190), "win-1190");
  assert.equal(pc.exitToError(null), "win-exit");
});

test("перезагрузка и выключение: shutdown.exe без окна; ответ — по коду выхода", async () => {
  const ok = fakeRun();
  assert.equal(await pc.perform("restart", { run: ok.run, platform: "win32", env: { SystemRoot: "C:\\Windows" } }), null);
  assert.equal(ok.calls[0].file, "C:\\Windows\\System32\\shutdown.exe", "полный путь — не чужой shutdown.exe из PATH");
  assert.deepEqual(ok.calls[0].args, ["/r", "/t", "0", "/d", "p:0:0"]);
  assert.equal(ok.calls[0].opts.windowsHide, true);
  const denied = fakeRun({ code: 5 });
  assert.equal(await pc.perform("shutdown", { force: true, run: denied.run, platform: "win32" }), "win-5");
  assert.ok(denied.calls[0].args.includes("/f"));
  const broken = fakeRun({ error: "ENOENT" });
  assert.equal(await pc.perform("shutdown", { run: broken.run, platform: "win32" }), "ENOENT");
});

test("сон: PowerShell без окна, SetSuspendState Suspend (не гибернация); процесс жив — ПК засыпает", async () => {
  const f = fakeRun({ exit: false, markAfterMs: 5 });
  assert.equal(await pc.perform("sleep", { run: f.run, platform: "win32", timeoutMs: 1000, settleMs: 30, env: { SystemRoot: "D:\\Win" } }), null,
    "не ждём пробуждения");
  assert.deepEqual(f.calls[0].opts.stdio, ["ignore", "pipe", "ignore"], "метку читаем из stdout");
  assert.equal(f.calls[0].file, "D:\\Win\\System32\\WindowsPowerShell\\v1.0\\powershell.exe");
  const script = f.calls[0].args.at(-1);
  assert.match(script, /SetSuspendState\('Suspend', \$false, \$false\)/);
  assert.match(script, /exit 2/, "SetSuspendState вернул false — код 2");
  assert.ok(script.indexOf(pc.SLEEP_MARK) < script.indexOf("SetSuspendState('Suspend'"), "метка — прямо перед SetSuspendState");
  assert.ok(!/rundll32|Hibernate/i.test(f.calls[0].args.join(" ")));
});

test("сон не вышел (SetSuspendState false, политика, Modern Standby) — win-2, а не «засыпает»", async () => {
  const f = fakeRun({ code: 2, exitAfterMs: 20, markAfterMs: 5 });
  assert.equal(await pc.perform("sleep", { run: f.run, platform: "win32", timeoutMs: 1000, settleMs: 200 }), "win-2");
  // Холодный PowerShell: метка через 300 мс после запуска, false — ещё через 50 мс. Отсчёт от метки — не «засыпает».
  const slow = fakeRun({ code: 2, exitAfterMs: 350, markAfterMs: 300 });
  assert.equal(await pc.perform("sleep", { run: slow.run, platform: "win32", timeoutMs: 2000, settleMs: 200 }), "win-2");
  const quick = fakeRun({ code: 0, exitAfterMs: 20, markAfterMs: 5 });
  assert.equal(await pc.perform("sleep", { run: quick.run, platform: "win32", timeoutMs: 1000, settleMs: 200 }), null,
    "вышел с 0 — уже проснулся");
});

test("полные пути: SystemRoot, иначе windir, иначе C:\\Windows", () => {
  assert.equal(pc.systemTool("shutdown.exe", { windir: "E:\\W" }), "E:\\W\\System32\\shutdown.exe");
  assert.equal(pc.systemTool("shutdown.exe", {}), "C:\\Windows\\System32\\shutdown.exe");
});

test("не Windows и незнакомое — unsupported, ничего не запускается", async () => {
  const f = fakeRun();
  assert.equal(await pc.perform("restart", { run: f.run, platform: "darwin" }), "unsupported");
  assert.equal(await pc.perform("reboot", { run: f.run, platform: "win32" }), "unsupported");
  assert.equal(f.calls.length, 0);
});

test("сон: метки нет за отведённое время — win-timeout (Mac ждёт, пропадёт ли ПК); предел меньше 6 с ack на Mac", async () => {
  const f = fakeRun({ exit: false });
  assert.equal(await pc.perform("sleep", { run: f.run, platform: "win32", timeoutMs: 60, settleMs: 10 }), "win-timeout");
  assert.ok(pc.SLEEP_TIMEOUT_MS + 500 < 6000);
});

test("shutdown.exe завис — win-timeout, а не вечное ожидание", async () => {
  const f = fakeRun({ exit: false, spawnEvent: false });
  assert.equal(await pc.perform("restart", { run: f.run, platform: "win32", timeoutMs: 50 }), "win-timeout");
});
