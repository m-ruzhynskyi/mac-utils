"use strict";
// Мост скрытой страницы ретранслятора (share-people.js): только люди из истории и кто из них в эфире. Транслировать,
// выбирать экран и открывать окна отсюда нельзя.
const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("mu", {
  version: "",
  peopleGapMs: 270_000, // = GAP_MS в share-people.js
  people: (list) => ipcRenderer.send("share-people", list),
  peopleLive: (message) => ipcRenderer.send("share-people-live", message),
  onPeople: () => {},
});
