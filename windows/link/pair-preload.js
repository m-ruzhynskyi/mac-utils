"use strict";
// Мост окна «Связать с Mac»: только состояние и пять действий. Ключей и путей окно не видит.
const { contextBridge, ipcRenderer } = require("electron");
// Переводы окна (windows/i18n): словарь области — у main, синхронно при загрузке.
const L = ipcRenderer.sendSync("i18n:dict", "link") || { lang: "ru", strings: {} };
const PR = new Intl.PluralRules(L.lang);
const tr = (key, p = {}) => { let v = L.strings[key]; if (v == null) return key; if (typeof v === "object") v = v[PR.select(Number(p.n))] ?? v.other ?? v.many ?? ""; return String(v).replace(/\{(\w+)\}/g, (m, k) => (p[k] != null ? String(p[k]) : m)); };
contextBridge.exposeInMainWorld("i18n", { lang: L.lang, t: tr });
contextBridge.exposeInMainWorld("link", {
  state: () => ipcRenderer.invoke("link:state"),
  newCode: () => ipcRenderer.invoke("link:newCode"),
  unpair: (pub) => ipcRenderer.invoke("link:unpair", String(pub)),
  rename: (name) => ipcRenderer.invoke("link:rename", String(name)),
  allowOld: (on) => ipcRenderer.invoke("link:allowOld", on === true),
  onState: (fn) => { ipcRenderer.removeAllListeners("link:state"); ipcRenderer.on("link:state", (_e, s) => fn(s)); },
});
