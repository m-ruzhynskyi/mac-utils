"use strict";
// Оверлей «Зимы»: страница получает от main только настройки, состояние, рамки окон, «зажат ли Alt», где курсор и что играть (числа и флаги);
// отдаёт — сколько снега на земле и какие стоят снеговики (для сохранения сцены), сколько их (для меню трея) и нужна ли
// ей мышь в этой точке (над фигурой — да, иначе клики идут насквозь). Больше ничего: ни файлов, ни сети.
const { contextBridge, ipcRenderer } = require("electron");
const listen = (channel) => (callback) => ipcRenderer.on(channel, (_e, data) => callback(data));
contextBridge.exposeInMainWorld("winterHost", {
  onConfig: listen("winter:config"),
  onSurfaces: listen("winter:surfaces"),
  onCommand: listen("winter:command"),
  onAlt: listen("winter:alt"),
  onPointer: listen("winter:pointer"),
  onSound: listen("winter:sound"),
  save: (data) => ipcRenderer.send("winter:saved", { key: String(data.key), ground: Number(data.ground) || 0, decor: Array.isArray(data.decor) ? data.decor : undefined }),
  mouse: (on) => ipcRenderer.send("winter:mouse", !!on),
  counts: (c) => ipcRenderer.send("winter:decor", { snowmen: Number(c.snowmen) || 0, trees: Number(c.trees) || 0, total: Number(c.total) || 0, guests: Number(c.guests) || 0, glow: Number(c.glow) || 0 }),
});
