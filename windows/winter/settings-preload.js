"use strict";
// Окно «Настройки зимы»: читает и меняет только настройки «Зимы» (winter-settings.json через main).
const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld("winterSettings", {
  get: () => ipcRenderer.invoke("winter:get"),
  set: (patch) => ipcRenderer.invoke("winter:set", patch),
  atmosphere: (name) => ipcRenderer.invoke("winter:atmosphere", String(name)),
  command: (name) => ipcRenderer.invoke("winter:command", String(name)),
  onChanged: (callback) => ipcRenderer.on("winter:changed", (_e, view) => callback(view)),
});
