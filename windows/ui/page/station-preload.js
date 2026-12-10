"use strict";
// Мост окна MU Station: модель (ui/view.js) и имена действий — проверяет и выполняет main (ui/index.js).
const { contextBridge, ipcRenderer } = require("electron");

const plain = (v) => (v === undefined ? null : JSON.parse(JSON.stringify(v)));
contextBridge.exposeInMainWorld("station", {
  get: () => ipcRenderer.invoke("station:get"),
  act: (name, arg) => ipcRenderer.invoke("station:act", String(name), plain(arg)),
  onView: (cb) => { ipcRenderer.on("station:view", (_e, v) => cb(v)); },
  onSection: (cb) => { ipcRenderer.on("station:section", (_e, s) => cb(String(s))); },
});
