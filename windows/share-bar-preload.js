"use strict";
// Мост окон плашки транслирующего: вид от main, имя нажатой кнопки, размер; холсту — перо и команды.
const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("bar", {
  onView: (cb) => { ipcRenderer.on("bar:view", (_e, v) => cb(v)); },
  onTools: (cb) => { ipcRenderer.on("bar:tools", (_e, v) => cb(v)); },
  // Защита от захвата подтверждена — содержимое можно показать.
  onSafe: (cb) => { ipcRenderer.on("bar:safe", (_e, on) => cb(on === true)); },
  onPen: (cb) => { ipcRenderer.on("draw:pen", (_e, p) => cb(p)); },
  onUndo: (cb) => { ipcRenderer.on("draw:undo", () => cb()); },
  onClear: (cb) => { ipcRenderer.on("draw:clear", () => cb()); },
  act: (name, arg) => ipcRenderer.send("bar:act", String(name), arg),
  drag: (phase) => ipcRenderer.send("bar:drag", String(phase)), // start | move | end; где курсор, main знает сам
  size: (w, h) => ipcRenderer.send("bar:size", { w: Number(w), h: Number(h) }),
});
