"use strict";
// MU Link в Mac Utils Share: сервер канала (server.js), пункт «Связать с Mac…» в трее и окно с кодом.
// Без связанного Mac порт закрыт, ключ ПК не создаётся, Share работает как раньше. Удалённые функции (блокировка, позже —
// выключение, файлы, ссылки) — только связанному Mac (docs/mu-link-protocol.md §6.1).
const path = require("path");
const { spawn } = require("child_process");
const { Identity } = require("./identity");
const { LinkStore } = require("./store");
const { LinkServer } = require("./server");

const PRELOAD = path.join(__dirname, "pair-preload.js");
const PAGE = path.join(__dirname, "pair.html");

/** Заблокировать Windows (LockWorkStation). null — получилось, строка — причина. */
function lockWindows(run = spawn) {
  if (process.platform !== "win32") return Promise.resolve("unsupported");
  return new Promise((resolve) => {
    let child;
    try { child = run("rundll32.exe", ["user32.dll,LockWorkStation"], { windowsHide: true, stdio: "ignore" }); } catch (e) { return resolve(String(e.message || e)); }
    child.on("error", (e) => resolve(String(e.message || e)));
    child.on("exit", (code) => resolve(code === 0 ? null : `exit ${code}`));
  });
}

/**
 * Картинка в буфер Windows как изображение (§6.2): одна запись, буфер не держится и не отслеживается.
 * Буфер занят другой программой — 3 попытки с паузой 100 мс, потом `clipboard-busy`. null — положено.
 */
async function writeClipboardImage(electron, png, attempts = 3) {
  const image = electron.nativeImage.createFromBuffer(png);
  if (image.isEmpty()) return "bad-image";
  for (let i = 0; i < attempts; i++) {
    try {
      // Electron 44: запись в буфер асинхронная.
      await electron.clipboard.writeImage(image);
      return null;
    } catch (_) {
      await new Promise((r) => setTimeout(r, 100));
    }
  }
  return "clipboard-busy";
}

/** Ключ ПК создаётся при первой нужде (связывание), а не при запуске Share у всех. */
function lazyIdentity(file) {
  let id = null;
  const get = () => (id ||= new Identity(file));
  return { get publicKey() { return get().publicKey; }, sign: (m) => get().sign(m) };
}

/** Строки состояния для трея и окна (чистая функция — в тестах). */
function describe(state) {
  const lines = [];
  const online = state.macs.filter((m) => m.online);
  for (const m of state.macs) {
    lines.push(m.online ? `Mac «${m.name}» на связи${m.rtt != null ? ` · ${m.rtt} мс` : ""}` : `Mac «${m.name}» — нет связи`);
  }
  let problem = null;
  if (state.problem === "tailscale") problem = "Tailscale ещё не подключён: жду адрес 100.x (после загрузки ПК это нормально)";
  else if (state.problem) problem = `${state.problem}. Если стоит Norton — разрешите Mac Utils Share в его брандмауэре`;
  return { lines, problem, anyOnline: online.length > 0 };
}

function init(electron, options = {}) {
  const { app, BrowserWindow, ipcMain } = electron;
  const userData = options.userData || app.getPath("userData");
  const log = options.log || (() => {});
  const store = new LinkStore(path.join(userData, "mu-link.json"));
  const identity = lazyIdentity(path.join(userData, "mu-link-identity.json"));
  const server = new LinkServer({ identity, store, version: options.version || app.getVersion(), lock: () => lockWindows(), log,
    writeImage: (png) => writeClipboardImage(electron, png) });
  let win = null;
  const alive = (w) => w && !w.isDestroyed();
  const trusted = (event) => alive(win) && event?.sender === win.webContents;

  const view = () => { const st = server.state; return { ...st, ...describe(st) }; };
  server.on("state", () => {
    if (alive(win)) win.webContents.send("link:state", view());
    options.onTrayChange?.();
  });
  server.on("paired", ({ name }) => log(`link: связан с «${name}»`));

  function openWindow() {
    if (!server.pairing.isOpen) server.openPairing();
    if (alive(win)) { if (win.isMinimized()) win.restore(); win.show(); win.focus(); return win; }
    win = new BrowserWindow({ width: 460, height: 560, minWidth: 420, minHeight: 480, title: "Mac Utils Share · Связать с Mac",
      autoHideMenuBar: true, backgroundColor: "#0E1013", icon: options.icon,
      webPreferences: { preload: PRELOAD, contextIsolation: true, sandbox: true, nodeIntegration: false } });
    win.webContents.on?.("will-navigate", (e) => e.preventDefault());
    win.webContents.setWindowOpenHandler?.(() => ({ action: "deny" }));
    win.loadFile(PAGE);
    // Закрыли окно — код больше не нужен: порт закрывается, если связанных Mac нет.
    win.on("closed", () => { win = null; if (server.pairing.isOpen) server.closePairing(); });
    return win;
  }

  ipcMain.handle("link:state", (e) => (trusted(e) ? view() : null));
  ipcMain.handle("link:newCode", (e) => { if (trusted(e)) server.openPairing(); return trusted(e) ? view() : null; });
  ipcMain.handle("link:unpair", (e, pub) => { if (trusted(e) && typeof pub === "string") server.unpair(pub); return trusted(e) ? view() : null; });
  ipcMain.handle("link:rename", (e, name) => { if (trusted(e)) server.rename(String(name || "")); return trusted(e) ? view() : null; });

  function trayItems() {
    const d = describe(server.state);
    return [
      { label: "Связать с Mac…", click: openWindow },
      ...d.lines.map((label) => ({ label, enabled: false })),
    ];
  }

  server.start();
  return { server, store, trayItems, openWindow, view, dispose() { server.stop(); } };
}

module.exports = { init, lockWindows, describe, lazyIdentity, writeClipboardImage };
