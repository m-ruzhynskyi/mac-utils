"use strict";
// Окно «Настройки зимы»: читает и меняет только настройки «Зимы» (winter-settings.json через main).
const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld("winterSettings", {
  get: () => ipcRenderer.invoke("winter:get"),
  set: (patch) => ipcRenderer.invoke("winter:set", patch),
  atmosphere: (name) => ipcRenderer.invoke("winter:atmosphere", String(name)),
  command: (name) => ipcRenderer.invoke("winter:command", String(name)),
  onChanged: (callback) => ipcRenderer.on("winter:changed", (_e, view) => callback(view)),
  onTab: (callback) => ipcRenderer.on("winter:tab", (_e, tab) => callback(String(tab))),
  // Обои: размер под самый большой монитор; PNG, нарисованный здесь же, — в main; вернуть прежние.
  wallpaperSize: () => ipcRenderer.invoke("winter:wallpaperSize"),
  setWallpaper: (id, bytes, size) => ipcRenderer.invoke("winter:wallpaper", String(id), bytes, size),
  restoreWallpaper: () => ipcRenderer.invoke("winter:wallpaperRestore"),
});
