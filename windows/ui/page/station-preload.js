"use strict";
// Мост окна MU Station: модель (ui/view.js) и имена действий — проверяет и выполняет main (ui/index.js).
const { contextBridge, ipcRenderer, webUtils } = require("electron");

const plain = (v) => (v === undefined ? null : JSON.parse(JSON.stringify(v)));
contextBridge.exposeInMainWorld("station", {
  get: () => ipcRenderer.invoke("station:get"),
  act: (name, arg) => ipcRenderer.invoke("station:act", String(name), plain(arg)),
  onView: (cb) => { ipcRenderer.on("station:view", (_e, v) => cb(v)); },
  // Зона «Перетащите сюда» (раздел «Файлы»): только пути брошенных файлов; что с ними делать — решает main (sendFiles).
  pathsOf: (files) => Array.from(files || []).slice(0, 1000).map((f) => { try { return webUtils.getPathForFile(f); } catch (_) { return ""; } }).filter(Boolean),
  onSection: (cb) => { ipcRenderer.on("station:section", (_e, s) => cb(String(s))); },
});
