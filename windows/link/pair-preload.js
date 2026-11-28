"use strict";
// Мост окна «Связать с Mac»: только состояние и четыре действия. Ключей и путей окно не видит.
const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld("link", {
  state: () => ipcRenderer.invoke("link:state"),
  newCode: () => ipcRenderer.invoke("link:newCode"),
  unpair: (pub) => ipcRenderer.invoke("link:unpair", String(pub)),
  rename: (name) => ipcRenderer.invoke("link:rename", String(name)),
  onState: (fn) => { ipcRenderer.removeAllListeners("link:state"); ipcRenderer.on("link:state", (_e, s) => fn(s)); },
});
