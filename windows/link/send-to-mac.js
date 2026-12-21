"use strict";
// «Отправить на Mac» в Проводнике (§7.3): пункт контекстного меню файлов и папок (HKCU\Software\Classes, без прав
// администратора) и ярлык в «Отправить» (%APPDATA%\Microsoft\Windows\SendTo). В Windows 11 оба — в «Показать
// дополнительные параметры» (Shift+F10): короткое меню требует подписанного MSIX (отдельным шагом).
// Есть, только когда Mac связан и «Отправить на Mac» включено; отвязали, выключили — убираем. Удаление MU Station убирает
// их скриптом установщика (installer/autostart.nsh). Что писать и что убирать — чистые функции (тесты); реестр — reg.exe.
// Несколько файлов: Проводник запускает команду на каждый файл — single-instance MU Station собирает их (Gatherer) в один пакет.

const path = require("path");
const { execFile } = require("child_process");
const { systemTool } = require("./power-control");

const VERB = "MUStation.SendToMac";
const KEYS = [`HKCU\\Software\\Classes\\*\\shell\\${VERB}`, `HKCU\\Software\\Classes\\Directory\\shell\\${VERB}`];
const ARG = "--send-to-mac";
// Ярлык в «Отправить»: одно имя на всех языках (установщик удаляет его по имени).
const SENDTO_NAME = "Mac (MU Station).lnk";
const GATHER_MS = 500;

/** Шаги реестра: [{ op: "add", key, value?, data }] или [{ op: "delete", key }]. value отсутствует — «(По умолчанию)». */
function registryPlan({ exe, label, on }) {
  if (!on) return KEYS.map((key) => ({ op: "delete", key }));
  const steps = [];
  for (const key of KEYS) {
    steps.push({ op: "add", key, value: "MUIVerb", data: String(label) });
    steps.push({ op: "add", key, value: "Icon", data: `"${exe}",0` });
    // Одна команда на файл, сколько бы ни выбрали (без предела в 15 файлов у «Document»).
    steps.push({ op: "add", key, value: "MultiSelectModel", data: "Player" });
    steps.push({ op: "add", key: `${key}\\command`, data: `"${exe}" ${ARG} "%1"` });
  }
  return steps;
}

/** Аргументы reg.exe для шага. */
function regArgs(step) {
  if (step.op === "delete") return ["delete", step.key, "/f"];
  return ["add", step.key, ...(step.value ? ["/v", step.value] : ["/ve"]), "/t", "REG_SZ", "/d", step.data, "/f"];
}

/** Ярлык в «Отправить»: путь и параметры для shell.writeShortcutLink. */
function sendToShortcut({ appData, exe, label }) {
  return { file: path.win32.join(appData, "Microsoft", "Windows", "SendTo", SENDTO_NAME),
    options: { target: exe, args: ARG, description: String(label), icon: exe, iconIndex: 0 } };
}

/** Пути из командной строки: всё после «--send-to-mac» (Проводник: по одному пути; «Отправить» — все выбранные). */
function pathsFromArgv(argv) {
  const list = Array.isArray(argv) ? argv.map(String) : [];
  const i = list.indexOf(ARG);
  if (i < 0) return null;
  return list.slice(i + 1).filter((a) => a && !a.startsWith("--"));
}

/** Собирает пути из нескольких запусков в один пакет: тишина GATHER_MS — отдать всё разом. */
class Gatherer {
  constructor(onBatch, { ms = GATHER_MS, timers = { setTimeout, clearTimeout } } = {}) {
    Object.assign(this, { onBatch, ms, timers });
    this.paths = []; this.timer = null;
  }
  add(paths) {
    for (const p of paths || []) if (typeof p === "string" && p && !this.paths.some((x) => x.toLowerCase() === p.toLowerCase())) this.paths.push(p);
    this.timers.clearTimeout(this.timer);
    this.timer = this.timers.setTimeout(() => { const all = this.paths; this.paths = []; this.timer = null; if (all.length) this.onBatch(all); }, this.ms);
    this.timer?.unref?.();
  }
}

/**
 * Применить: on — пункт нужен (Mac связан и функция включена). Не Windows или не установленная копия (exe — electron.exe
 * разработчика) — ничего не делаем. Повтор с тем же состоянием — без reg.exe. run — execFile (тесты).
 */
class ExplorerMenu {
  constructor({ exe = process.execPath, packaged = false, platform = process.platform, env = process.env, run = execFile, shell = null, fs = require("fs"), log = () => {} } = {}) {
    Object.assign(this, { exe, packaged, platform, env, run, shell, fs, log });
    this.applied = null; // { on, label }
  }

  get supported() { return this.platform === "win32" && this.packaged; }

  async apply({ on, label }) {
    if (!this.supported) return false;
    if (this.applied && this.applied.on === on && (!on || this.applied.label === label)) return true;
    const steps = registryPlan({ exe: this.exe, label, on });
    let ok = true;
    for (const step of steps) {
      const err = await new Promise((resolve) => {
        try { this.run(systemTool("reg.exe", this.env), regArgs(step), { windowsHide: true, timeout: 5000 }, (e) => resolve(e)); } catch (e) { resolve(e); }
      });
      // Удалять нечего — не ошибка.
      if (err && step.op === "add") ok = false;
    }
    const appData = this.env.APPDATA;
    if (appData) {
      const lnk = sendToShortcut({ appData, exe: this.exe, label });
      try {
        if (on) { if (this.shell?.writeShortcutLink && !this.shell.writeShortcutLink(lnk.file, "replace", lnk.options)) ok = false; }
        else this.fs.rmSync(lnk.file, { force: true });
      } catch (_) { ok = false; }
    }
    this.log(`files-out: «Отправить на Mac» в Проводнике ${on ? "добавлено" : "убрано"}${ok ? "" : " (не всё вышло)"}`);
    this.applied = ok ? { on, label } : null;
    return ok;
  }
}

module.exports = { VERB, KEYS, ARG, SENDTO_NAME, GATHER_MS, registryPlan, regArgs, sendToShortcut, pathsFromArgv, Gatherer, ExplorerMenu };
