"use strict";
// Оверлей «Зимы»: страница получает от main только настройки, состояние и рамки окон (числа); отдаёт — сколько снега
// на земле (для сохранения сцены). Больше ничего: ни файлов, ни сети.
const { contextBridge, ipcRenderer } = require("electron");
const listen = (channel) => (callback) => ipcRenderer.on(channel, (_e, data) => callback(data));
contextBridge.exposeInMainWorld("winterHost", {
  onConfig: listen("winter:config"),
  onSurfaces: listen("winter:surfaces"),
  onCommand: listen("winter:command"),
  save: (data) => ipcRenderer.send("winter:saved", { key: String(data.key), ground: Number(data.ground) || 0 }),
});
