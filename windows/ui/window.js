"use strict";
// Окно MU Station (макет b–d): «Обзор · Функции · Сервер и RDP», разделы включённых функций и «Параметры». Локальная
// страница ui/page/station.html: CSP без внешних адресов, sandbox, переходы и новые окна запрещены. Страница получает
// модель (ui/view.js) и присылает имена действий — их проверяет ui/index.js; ответы — только этому окну.

const path = require("path");

const SECTIONS = ["overview", "features", "server", "link", "remote", "broadcast", "winter", "params"];

function createStationWindow(electron, options = {}) {
  const { BrowserWindow, ipcMain, nativeTheme } = electron;
  let win = null;
  const alive = () => win && !win.isDestroyed();
  const mine = (e) => alive() && e?.sender === win.webContents;
  const dark = () => { const t = options.theme?.(); return t === "dark" || (t !== "light" && !!nativeTheme?.shouldUseDarkColors); };

  function open(section) {
    const want = SECTIONS.includes(section) ? section : null;
    if (alive()) {
      if (win.isMinimized()) win.restore();
      win.show(); win.focus();
      if (want) win.webContents.send("station:section", want);
      return win;
    }
    win = new BrowserWindow({ width: 1080, height: 780, minWidth: 820, minHeight: 600, show: false, title: "MU Station",
      icon: options.icon, autoHideMenuBar: true, backgroundColor: dark() ? "#111418" : "#EEF0EB",
      webPreferences: { preload: path.join(__dirname, "page", "station-preload.js"), contextIsolation: true, sandbox: true, nodeIntegration: false } });
    try { win.setMenu?.(null); } catch (_) {}
    win.webContents.on("will-navigate", (e) => e.preventDefault());
    win.webContents.setWindowOpenHandler?.(() => ({ action: "deny" }));
    win.once("ready-to-show", () => { if (alive()) { win.show(); win.focus(); } });
    win.on("focus", () => { try { options.onFocus?.(); } catch (_) {} });
    // Windows завершает сеанс — событие приходит окнам; окна трансляции может не быть, журнал пишет это окно.
    win.on("session-end", (e) => { try { options.onSessionEnd?.(e); } catch (_) {} });
    win.on("closed", () => { win = null; try { options.onClosed?.(); } catch (_) {} });
    Promise.resolve(win.loadFile(path.join(__dirname, "page", "station.html"), want ? { query: { section: want } } : undefined)).catch(() => {});
    return win;
  }

  ipcMain.handle("station:get", (e) => (mine(e) ? options.view() : null));
  ipcMain.handle("station:act", async (e, name, arg) => (mine(e) ? options.act(String(name || ""), arg) : null));

  return {
    open,
    isOpen: alive,
    isFocused: () => alive() && win.isVisible() && win.isFocused(),
    push(view) { if (alive()) { try { win.webContents.send("station:view", view); } catch (_) {} } },
    setBackground() { if (alive()) { try { win.setBackgroundColor(dark() ? "#111418" : "#EEF0EB"); } catch (_) {} } },
    dispose() {
      try { ipcMain.removeHandler("station:get"); ipcMain.removeHandler("station:act"); } catch (_) {}
      try { if (alive()) win.destroy(); } catch (_) {}
    },
  };
}

module.exports = { createStationWindow, SECTIONS };
