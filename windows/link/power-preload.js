"use strict";
// Мост окна «Выключение через 60 с»: только отсчёт и два действия.
const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld("power", {
  state: () => ipcRenderer.invoke("power:state"),
  cancel: () => ipcRenderer.invoke("power:cancel"),
  now: () => ipcRenderer.invoke("power:now"),
  onState: (fn) => { ipcRenderer.removeAllListeners("power:state"); ipcRenderer.on("power:state", (_e, s) => fn(s)); },
});
