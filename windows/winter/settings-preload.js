"use strict";
// Окно «Настройки зимы»: читает и меняет только настройки «Зимы» (winter-settings.json через main).
const { contextBridge, ipcRenderer } = require("electron");
// Словарь «Зимы» на текущем языке (windows/i18n, ключи winter.*). Язык сменился — main перезагружает окно.
const L = ipcRenderer.sendSync("i18n:dict", "winter") || { lang: "ru", strings: {} };
const PR = new Intl.PluralRules(L.lang);
const tr = (key, p = {}) => { let v = L.strings[key]; if (v == null) return key; if (typeof v === "object") v = v[PR.select(Number(p.n))] ?? v.other ?? v.many ?? ""; return String(v).replace(/\{(\w+)\}/g, (m, k) => (p[k] != null ? String(p[k]) : m)); };
contextBridge.exposeInMainWorld("i18n", { lang: L.lang, t: tr });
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
