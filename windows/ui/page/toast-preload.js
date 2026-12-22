"use strict";
// Мост тоста MU Station: показать (от main), размер, «держать» под мышью, закрыть, номер нажатой кнопки.
const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("toast", {
  onShow: (cb) => { ipcRenderer.on("toast:show", (_e, t) => cb(t)); },
  onClear: (cb) => { ipcRenderer.on("toast:clear", () => cb()); },
  size: (h) => ipcRenderer.send("toast:size", Number(h)),
  hold: (on) => ipcRenderer.send("toast:hold", !!on),
  close: () => ipcRenderer.send("toast:close"),
  act: (i) => ipcRenderer.send("toast:act", Number(i)),
});
