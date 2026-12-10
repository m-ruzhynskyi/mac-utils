"use strict";
// Мост окна «Выйти из MU Station?»: только ответ — выйти или остаться — и подписи на языке интерфейса.
const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld("muQuit", { answer: (quit) => ipcRenderer.send("server:quit", quit === true) });

// Переводы окна (windows/i18n): словарь области — у main, синхронно при загрузке.
const L = ipcRenderer.sendSync("i18n:dict", "station") || { lang: "ru", strings: {} };
const PR = new Intl.PluralRules(L.lang);
const tr = (key, p = {}) => { let v = L.strings[key]; if (v == null) return key; if (typeof v === "object") v = v[PR.select(Number(p.n))] ?? v.other ?? v.many ?? ""; return String(v).replace(/\{(\w+)\}/g, (m, k) => (p[k] != null ? String(p[k]) : m)); };
contextBridge.exposeInMainWorld("i18n", { lang: L.lang, t: tr });
