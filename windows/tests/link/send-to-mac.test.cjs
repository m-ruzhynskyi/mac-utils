"use strict";
// «Отправить на Mac» в Проводнике: какие ключи HKCU писать и убирать, ярлык в «Отправить», пути из командной строки,
// сбор нескольких запусков в один пакет. Реестр и ярлыки — только двойники (никаких настоящих reg.exe в тестах).
const test = require("node:test");
const assert = require("node:assert/strict");
const S = require("../../link/send-to-mac");

const EXE = "C:\\Users\\u\\AppData\\Local\\Programs\\MU Station\\MU Station.exe";

test("registryPlan: включено — пункт для файлов и папок только в HKCU, подпись, значок, по одной команде на файл", () => {
  const plan = S.registryPlan({ exe: EXE, label: "Надіслати на Mac", on: true });
  assert.ok(plan.every((s) => s.op === "add" && s.key.startsWith("HKCU\\Software\\Classes\\")), "без HKLM — без прав администратора");
  for (const base of S.KEYS) {
    assert.deepEqual(plan.filter((s) => s.key === base).map((s) => [s.value, s.data]),
      [["MUIVerb", "Надіслати на Mac"], ["Icon", `"${EXE}",0`], ["MultiSelectModel", "Player"]]);
    assert.deepEqual(plan.find((s) => s.key === `${base}\\command`), { op: "add", key: `${base}\\command`, data: `"${EXE}" --send-to-mac "%1"` });
  }
  assert.deepEqual(S.KEYS, ["HKCU\\Software\\Classes\\*\\shell\\MUStation.SendToMac", "HKCU\\Software\\Classes\\Directory\\shell\\MUStation.SendToMac"]);
  assert.deepEqual(S.registryPlan({ exe: EXE, label: "x", on: false }), S.KEYS.map((key) => ({ op: "delete", key })));
});

test("regArgs: значение по умолчанию — /ve; удаление — /f", () => {
  assert.deepEqual(S.regArgs({ op: "add", key: "HKCU\\K", value: "MUIVerb", data: "Надіслати" }), ["add", "HKCU\\K", "/v", "MUIVerb", "/t", "REG_SZ", "/d", "Надіслати", "/f"]);
  assert.deepEqual(S.regArgs({ op: "add", key: "HKCU\\K\\command", data: "\"a.exe\" --send-to-mac \"%1\"" }), ["add", "HKCU\\K\\command", "/ve", "/t", "REG_SZ", "/d", "\"a.exe\" --send-to-mac \"%1\"", "/f"]);
  assert.deepEqual(S.regArgs({ op: "delete", key: "HKCU\\K" }), ["delete", "HKCU\\K", "/f"]);
});

test("ярлык в «Отправить»: одно имя на всех языках (его убирает установщик), аргумент --send-to-mac", () => {
  const l = S.sendToShortcut({ appData: "C:\\Users\\u\\AppData\\Roaming", exe: EXE, label: "Send to Mac" });
  assert.equal(l.file, "C:\\Users\\u\\AppData\\Roaming\\Microsoft\\Windows\\SendTo\\Mac (MU Station).lnk");
  assert.deepEqual(l.options, { target: EXE, args: "--send-to-mac", description: "Send to Mac", icon: EXE, iconIndex: 0 });
  const nsh = require("fs").readFileSync(require("path").join(__dirname, "..", "..", "installer", "autostart.nsh"), "utf8");
  assert.ok(nsh.includes(S.SENDTO_NAME), "установщик убирает ярлык");
  for (const k of S.KEYS) assert.ok(nsh.includes(k.replace(/^HKCU\\/, "")), `установщик убирает ${k}`);
});

test("pathsFromArgv: пути после --send-to-mac; без флага — null", () => {
  assert.deepEqual(S.pathsFromArgv([EXE, "--send-to-mac", "C:\\a.pdf"]), ["C:\\a.pdf"]);
  assert.deepEqual(S.pathsFromArgv([EXE, "--allow-file-access", "--send-to-mac", "C:\\a", "D:\\b c"]), ["C:\\a", "D:\\b c"]);
  assert.equal(S.pathsFromArgv([EXE]), null);
  assert.deepEqual(S.pathsFromArgv([EXE, "--send-to-mac"]), []);
});

test("Gatherer: запуски Проводника на каждый файл — один пакет после тишины, без повторов", async () => {
  const got = [];
  const g = new S.Gatherer((p) => got.push(p), { ms: 40 });
  g.add(["C:\\a"]); g.add(["C:\\b"]); g.add(["c:\\A"]);
  await new Promise((r) => setTimeout(r, 15));
  g.add(["C:\\c"]);
  await new Promise((r) => setTimeout(r, 80));
  assert.deepEqual(got, [["C:\\a", "C:\\b", "C:\\c"]]);
});

test("ExplorerMenu: только установленная копия на Windows; повтор того же — без reg.exe; ярлык пишется и убирается", async () => {
  const calls = [], links = [], removed = [];
  const run = (file, args, opts, cb) => { calls.push({ file, args, opts }); setImmediate(() => cb(args[0] === "delete" ? new Error("нет ключа") : null)); };
  const shell = { writeShortcutLink: (f, mode, o) => { links.push({ f, mode, o }); return true; } };
  const fs = { rmSync: (f) => removed.push(f) };
  const m = new S.ExplorerMenu({ exe: EXE, packaged: true, platform: "win32", env: { SystemRoot: "C:\\Windows", APPDATA: "C:\\R" }, run, shell, fs });
  assert.equal(await m.apply({ on: true, label: "Надіслати на Mac" }), true);
  assert.equal(calls.length, 8);
  assert.equal(calls[0].file, "C:\\Windows\\System32\\reg.exe");
  assert.ok(calls.every((c) => c.opts.windowsHide));
  assert.equal(links[0].f, "C:\\R\\Microsoft\\Windows\\SendTo\\Mac (MU Station).lnk");
  await m.apply({ on: true, label: "Надіслати на Mac" });
  assert.equal(calls.length, 8, "то же состояние — без reg.exe");
  await m.apply({ on: true, label: "Send to Mac" });
  assert.equal(calls.length, 16, "сменился язык — подпись заново");
  assert.equal(await m.apply({ on: false, label: "Send to Mac" }), true, "удалять нечего — не ошибка");
  assert.deepEqual(calls.slice(16).map((c) => c.args[0]), ["delete", "delete"]);
  assert.deepEqual(removed, ["C:\\R\\Microsoft\\Windows\\SendTo\\Mac (MU Station).lnk"]);
  const dev = new S.ExplorerMenu({ exe: "electron.exe", packaged: false, platform: "win32", run: () => { throw new Error("нельзя"); } });
  assert.equal(await dev.apply({ on: true, label: "x" }), false);
  const mac = new S.ExplorerMenu({ packaged: true, platform: "darwin", run: () => { throw new Error("нельзя"); } });
  assert.equal(await mac.apply({ on: true, label: "x" }), false);
});
