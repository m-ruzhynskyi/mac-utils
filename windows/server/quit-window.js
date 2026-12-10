"use strict";
// Подтверждение «Выйти» своим окном (не системным диалогом): Mac на связи потеряет ПК. Одно окно; повторный «Выйти» —
// поднимает его. Ответ — только от этого окна (ipc server:quit). Закрыли крестиком — «Остаться».
const path = require("path");
const i18n = require("../i18n");

const PAGE = path.join(__dirname, "quit.html");
const PRELOAD = path.join(__dirname, "quit-preload.js");
let win = null, onQuit = null;
const listening = new WeakSet(); // ipcMain, где обработчик уже стоит (в тестах у каждого запуска свой)
const alive = (w) => w && !w.isDestroyed();

function confirm(electron, { icon, log = () => {}, onQuit: quitFn } = {}) {
  const { BrowserWindow, ipcMain } = electron;
  onQuit = quitFn;
  if (!listening.has(ipcMain)) {
    listening.add(ipcMain);
    ipcMain.on("server:quit", (event, yes) => {
      if (!alive(win) || event?.sender !== win.webContents) return;
      const w = win; win = null;
      try { w.close(); } catch (_) {}
      log(`server: окно выхода — ${yes === true ? "выйти" : "остаться"}`);
      if (yes === true) onQuit?.();
    });
  }
  if (alive(win)) { if (win.isMinimized?.()) win.restore(); win.show(); win.focus(); return win; }
  win = new BrowserWindow({ width: 460, height: 210, resizable: false, minimizable: false, maximizable: false, fullscreenable: false,
    title: `MU Station · ${i18n.t("station.quit.title")}`, autoHideMenuBar: true, backgroundColor: "#0E1013", icon,
    webPreferences: { preload: PRELOAD, contextIsolation: true, sandbox: true, nodeIntegration: false } });
  try { win.setContentProtection?.(true); } catch (_) {} // нажали «Выйти» в эфире — окно не попадает в трансляцию
  win.webContents.on?.("will-navigate", (e) => e.preventDefault());
  win.webContents.setWindowOpenHandler?.(() => ({ action: "deny" }));
  win.loadFile(PAGE);
  i18n.reloadOnChange(win);
  const mine = win;
  win.on("closed", () => { if (win === mine) win = null; });
  return win;
}

function close() { if (alive(win)) { const w = win; win = null; try { w.close(); } catch (_) {} } }

module.exports = { confirm, close, get window() { return win; } };
