"use strict";
// Тосты MU Station вместо балунов трея (макет e): маленькое окно в правом нижнем углу, без фокуса, без звука, поверх окон,
// исключено из захвата (в трансляцию не попадает). По одному, очередью, 7 с (наведена мышь — ждёт). Кнопки — только
// действия, которые main знает (actions[i] из своей очереди); страница присылает номер кнопки, не путь и не команду.
// В отключённом сеансе RDP тост не показывается (его некому видеть) — он уже записан в «Пока вас не было» (ui/index.js).

const path = require("path");

const WIDTH = 380, MIN_H = 84, MAX_H = 220, MARGIN = 12, SHOW_MS = 7000, QUEUE_MAX = 5;

/** Куда поставить тост: правый нижний угол рабочей области (над панелью задач). */
function placeToast(workArea, height) {
  const h = Math.max(MIN_H, Math.min(MAX_H, Math.round(height) || MIN_H));
  return { x: Math.round(workArea.x + workArea.width - WIDTH - MARGIN), y: Math.round(workArea.y + workArea.height - h - MARGIN), width: WIDTH, height: h };
}

function createToaster(electron, options = {}) {
  const { BrowserWindow, ipcMain, screen } = electron;
  const log = options.log || (() => {});
  const canShow = () => { try { return options.canShow ? !!options.canShow() : true; } catch (_) { return true; } };
  const queue = [];
  let win = null, ready = false, current = null, timer = null, hold = false, height = MIN_H, disposed = false;
  const alive = () => win && !win.isDestroyed();
  const mine = (e) => alive() && e?.sender === win.webContents;

  function create() {
    win = new BrowserWindow({ width: WIDTH, height: MIN_H, show: false, frame: false, transparent: true, resizable: false, movable: false,
      minimizable: false, maximizable: false, fullscreenable: false, skipTaskbar: true, focusable: false, hasShadow: false,
      backgroundColor: "#00000000", title: "MU Station · Уведомление",
      webPreferences: { preload: path.join(__dirname, "page", "toast-preload.js"), contextIsolation: true, sandbox: true, nodeIntegration: false } });
    try { win.setAlwaysOnTop(true, "pop-up-menu"); } catch (_) {}
    try { win.setContentProtection(true); } catch (_) {}
    win.webContents.on("will-navigate", (e) => e.preventDefault());
    win.webContents.setWindowOpenHandler?.(() => ({ action: "deny" }));
    win.on("closed", () => { win = null; ready = false; current = null; clearTimeout(timer); });
    win.webContents.once("did-finish-load", () => { ready = true; next(); });
    Promise.resolve(win.loadFile(path.join(__dirname, "page", "toast.html"))).catch(() => {});
  }

  function place() {
    try { win.setBounds(placeToast(screen.getPrimaryDisplay().workArea, height)); } catch (_) {}
  }

  function hide() {
    clearTimeout(timer); timer = null; current = null; hold = false;
    if (alive()) { try { win.hide(); } catch (_) {} }
    setTimeout(next, 250).unref?.();
  }

  function arm() {
    clearTimeout(timer);
    timer = setTimeout(() => { if (hold) arm(); else hide(); }, SHOW_MS);
    timer.unref?.();
  }

  function next() {
    if (disposed || current || !queue.length) return;
    if (!canShow()) { queue.length = 0; return; }
    if (!alive()) { create(); return; }
    if (!ready) return;
    current = queue.shift();
    height = MIN_H;
    win.webContents.send("toast:show", { title: current.title, body: current.body, group: current.group, closeLabel: current.closeLabel || "",
      actions: current.actions.map((a, i) => ({ i, label: a.label, primary: i === 0 })), theme: options.theme?.() || "system" });
    place();
    try { win.showInactive(); } catch (_) {}
    arm();
  }

  ipcMain.on("toast:size", (e, h) => { if (mine(e) && Number.isFinite(h)) { height = h; place(); } });
  ipcMain.on("toast:hold", (e, on) => { if (mine(e)) { hold = !!on; if (!hold) arm(); } });
  ipcMain.on("toast:close", (e) => { if (mine(e)) hide(); });
  ipcMain.on("toast:act", (e, i) => {
    if (!mine(e) || !current || !Number.isInteger(i) || !current.actions[i]) return;
    const a = current.actions[i];
    hide();
    try { options.onAction?.(a); } catch (err) { log(`ui: тост: ${err && err.message}`); }
  });

  return {
    /** { title, body, group, actions: [{ label, act, arg }] } — показать (в очередь). */
    show(t) {
      if (disposed || !t?.title) return;
      if (queue.length >= QUEUE_MAX) queue.shift();
      queue.push({ title: String(t.title).slice(0, 120), body: String(t.body || "").slice(0, 240), group: String(t.group || "").slice(0, 60), closeLabel: String(t.closeLabel || "").slice(0, 30),
        actions: (Array.isArray(t.actions) ? t.actions : []).slice(0, 2).map((a) => ({ label: String(a.label).slice(0, 30), act: a.act, arg: a.arg })) });
      next();
    },
    dispose() {
      disposed = true; clearTimeout(timer); queue.length = 0;
      for (const ch of ["toast:size", "toast:hold", "toast:close", "toast:act"]) { try { ipcMain.removeAllListeners(ch); } catch (_) {} }
      try { if (alive()) win.destroy(); } catch (_) {}
    },
  };
}

module.exports = { createToaster, placeToast, WIDTH, SHOW_MS };
