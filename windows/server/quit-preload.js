"use strict";
// Мост окна «Выйти из Mac Utils Share?»: только ответ — выйти или остаться.
const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld("muQuit", { answer: (quit) => ipcRenderer.send("server:quit", quit === true) });
