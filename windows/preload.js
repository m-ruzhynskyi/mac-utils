const { contextBridge, ipcRenderer } = require("electron");

// Кнопка плашки. Старая страница ретранслятора её не знает: «Завершить» нажимает кнопку самой страницы.
let barCommand = null;
ipcRenderer.on("bar-command", (_e, command) => {
  if (barCommand) barCommand(command);
  else if (command?.type === "stop") document.getElementById("stop")?.click();
});

// То, что страница ретранслятора может попросить у приложения.
contextBridge.exposeInMainWorld("mu", {
  // В изолированном preload нельзя require локальных файлов — версию спрашиваем у приложения.
  version: ipcRenderer.sendSync("version"),
  attention: () => ipcRenderer.send("attention"),
  sources: () => ipcRenderer.invoke("sources"),
  choose: (id, audio, muted) => ipcRenderer.invoke("choose", id, audio, muted),
  // Не передавать звук выбранных программ: список программ со звуком и поток звука без них.
  audioApps: () => ipcRenderer.invoke("audioApps"),
  startAudio: (onChunk) => {
    ipcRenderer.removeAllListeners("audio");
    ipcRenderer.on("audio", (_e, data) => { try { onChunk(data); } finally { ipcRenderer.send("audio-ack", data.length); } });
    ipcRenderer.send("startAudio");
  },
  setMuted: (muted) => ipcRenderer.send("setMuted", muted),
  // Метки зрителей — на экран ведущего; трансляция закончилась — убрать окно меток.
  mark: (mark) => ipcRenderer.send("mark", mark),
  // Где ведущий видит метки: { screen: false, reason } — поверх экрана нельзя (исключение из захвата не встало), страница
  // рисует их у себя.
  onMarksState: (callback) => { ipcRenderer.removeAllListeners("marks-state"); ipcRenderer.on("marks-state", (_e, state) => callback(state)); },
  // Плашка транслирующего поверх экрана (share-bar.js): состояние эфира — приложению, кнопки плашки — странице.
  barState: (state) => ipcRenderer.send("bar-state", state),
  onBarCommand: (callback) => { barCommand = callback; },
  // Уведомление «Саша показывает экран» (share-people.js): люди из истории, кто в эфире; обратно — кого смотреть и о ком молчать.
  people: (list) => ipcRenderer.send("share-people", list),
  peopleGapMs: 270_000, // = GAP_MS в share-people.js
  peopleLive: (message) => ipcRenderer.send("share-people-live", message),
  onPeople: (callback) => { ipcRenderer.removeAllListeners("share-people"); ipcRenderer.on("share-people", (_e, message) => callback(message)); },
  unmutePerson: (id) => ipcRenderer.send("share-unmute", id),
  // Чем кончился просмотр или эфир: { kind, name, hosting } — приложение закроет окно или уведомит (share-event.js).
  shareEvent: (event) => ipcRenderer.send("share-event", event),
  stopped: () => { ipcRenderer.removeAllListeners("audio"); ipcRenderer.send("stopped"); },
  // Зрители переключают мониторы ведущего: список (без имён и ID устройств), его изменения, выбор монитора по номеру
  // и уведомление ведущему в окне меток.
  displays: () => ipcRenderer.invoke("displays"),
  onDisplays: (callback) => { ipcRenderer.removeAllListeners("displays-changed"); ipcRenderer.on("displays-changed", () => callback()); },
  switchTo: (n) => ipcRenderer.invoke("switchTo", n),
  notice: (data) => ipcRenderer.send("notice", data),
  // Журнал кодера трансляции (только коды и числа) — в overlay.log.
  log: (line) => ipcRenderer.send("page-log", String(line).slice(0, 400)),
});

// ---- Язык окна трансляции ----
// Страница — сайт ретранслятора (relay/src/index.html), по-русски; relay не меняем (деплой отдельно), подписи переводим
// здесь, в изолированном мире preload: текстовые узлы и подписи (title, placeholder, aria-label, alt, data-tip, value
// кнопок). Словарь — windows/i18n/relay: ключ «relay.» + русский текст, {имя} — шаблон. Узел помнит свой русский
// оригинал: смена языка ("i18n:changed") переводит заново без перезагрузки — эфир не прерывается. Русский — ничего не
// трогаем. Код страницы текстов из DOM не читает (сравнивает только style.display), поэтому подмена текста безопасна.
// Странице ничего нового не открываем: перевод живёт только здесь.
const RELAY_DIGITS = new Set(["n", "m", "w", "h", "i", "total"]); // эти подстановки — только цифры
const RELAY_CYR = /[А-Яа-яЁё]/;

/** Словарь области relay → translate(text): перевод или null (не наша строка / уже не русская). */
function relayTranslator(strings) {
  const exact = new Map(), templates = [];
  for (const [key, value] of Object.entries(strings || {})) {
    if (!key.startsWith("relay.") || typeof value !== "string" || !value) continue;
    const src = key.slice("relay.".length);
    if (!/\{\w+\}/.test(src)) { exact.set(src, value); continue; }
    const names = [];
    const body = src.split(/(\{\w+\})/).map((part) => {
      const m = /^\{(\w+)\}$/.exec(part);
      if (!m) return part.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      names.push(m[1]);
      return RELAY_DIGITS.has(m[1]) ? "(\\d+)" : "([\\s\\S]+?)";
    }).join("");
    templates.push({ re: new RegExp(`^${body}$`), names, value, weight: src.replace(/\{\w+\}/g, "").length });
  }
  templates.sort((a, b) => b.weight - a.weight); // сначала шаблоны с самым длинным постоянным текстом
  const one = (text) => {
    if (exact.has(text)) return exact.get(text);
    for (const t of templates) {
      const m = t.re.exec(text);
      if (!m) continue;
      const p = {};
      t.names.forEach((name, i) => { p[name] = exact.get(m[i + 1]) ?? m[i + 1]; }); // «Зритель», «другой» — тоже переводятся
      return t.value.replace(/\{(\w+)\}/g, (s, k) => (p[k] != null ? p[k] : s));
    }
    const icon = /^([^\p{L}\p{N}«"(]+)(\p{L}[\s\S]*)$/u.exec(text); // «🔇 Звук», «◎ Метка», «🖥 Мониторы: можно»
    if (icon) { const rest = one(icon[2]); if (rest != null) return icon[1] + rest; }
    return null;
  };
  // Склеенные страницей строки: предложения подряд (запрос зрителя), «a · b · c» (строка эфира), «x, y, z» (монитор).
  const sentences = (text) => {
    const parts = text.split(/(?<=[.!?…])\s+(?=[«"(\p{Lu}])/u);
    if (parts.length < 2) return null;
    const out = parts.map((s) => one(s) ?? s);
    return out.some((s, i) => s !== parts[i]) ? out.join(" ") : null;
  };
  const piece = (text) => {
    const whole = one(text);
    if (whole != null) return whole;
    if (text.includes(" · ")) {
      const parts = text.split(" · "), out = parts.map((s) => one(s) ?? sentences(s) ?? s);
      if (out.some((s, i) => s !== parts[i])) return out.join(" · ");
    }
    if (text.includes(", ")) { // всё или ничего: обычную фразу с запятой наполовину не переводим
      const parts = text.split(", "), out = parts.map((s) => (RELAY_CYR.test(s) ? one(s) : s));
      if (out.every((s) => s != null) && out.some((s, i) => s !== parts[i])) return out.join(", ");
    }
    return sentences(text);
  };
  const cache = new Map();
  return function translate(text) {
    if (typeof text !== "string" || !RELAY_CYR.test(text)) return null;
    if (cache.has(text)) return cache.get(text);
    const m = /^(\s*)([\s\S]*?)(\s*)$/.exec(text);
    let r = piece(m[2]);
    if (r == null && m[2].includes("\n")) { // подсказка «кто смотрит» — строка на зрителя
      const lines = m[2].split("\n"), out = lines.map((l) => piece(l) ?? l);
      if (out.some((l, i) => l !== lines[i])) r = out.join("\n");
    }
    const result = r == null ? null : m[1] + r + m[3];
    if (cache.size > 2000) cache.clear();
    cache.set(text, result);
    return result;
  };
}

const RELAY_ATTRS = ["title", "placeholder", "aria-label", "alt", "data-tip", "value"];
const RELAY_SKIP = new Set(["SCRIPT", "STYLE", "NOSCRIPT", "TEXTAREA"]);

/** Перевод документа: apply(словарь) — сейчас и для всего, что страница добавит потом (MutationObserver). */
function relayPageI18n(doc, Observer) {
  let translate = null; // null — русский: ничего не трогаем
  const texts = new WeakMap(); // текстовый узел → { src, shown }
  const attrs = new WeakMap(); // элемент → Map(атрибут → { src, shown })
  // Текущее значение: если это наш перевод — исходник прежний; иначе страница написала новое (русское).
  const next = (rec, cur) => {
    const src = rec && cur === rec.shown ? rec.src : cur;
    const tr = translate ? translate(src) : null;
    return { src, shown: tr ?? src, tracked: tr != null };
  };
  const text = (node) => {
    if (RELAY_SKIP.has(node.parentNode?.nodeName)) return;
    const rec = texts.get(node), cur = node.nodeValue, n = next(rec, cur);
    if (n.shown !== cur) node.nodeValue = n.shown;
    if (n.tracked || rec) texts.set(node, { src: n.src, shown: n.shown });
  };
  const attr = (el, name) => {
    if (!el.hasAttribute?.(name)) return;
    if (name === "value" && !(el.nodeName === "INPUT" && /^(button|submit|reset)$/i.test(el.getAttribute("type") || ""))) return;
    let map = attrs.get(el);
    const rec = map?.get(name), cur = el.getAttribute(name), n = next(rec, cur);
    if (n.shown !== cur) el.setAttribute(name, n.shown);
    if (n.tracked || rec) { if (!map) attrs.set(el, (map = new Map())); map.set(name, { src: n.src, shown: n.shown }); }
  };
  const walk = (node) => {
    if (node.nodeType === 3) return text(node);
    if (node.nodeType === 1) { if (RELAY_SKIP.has(node.nodeName)) return; for (const a of RELAY_ATTRS) attr(node, a); }
    else if (node.nodeType !== 9 && node.nodeType !== 11) return;
    for (let c = node.firstChild; c; c = c.nextSibling) walk(c);
  };
  const observer = new Observer((records) => {
    for (const r of records) {
      if (r.type === "characterData") text(r.target);
      else if (r.type === "attributes") attr(r.target, r.attributeName);
      else for (const n of r.addedNodes) walk(n);
    }
  });
  let watching = false, touched = false;
  function apply(dict) {
    const lang = dict && typeof dict.lang === "string" ? dict.lang : "ru";
    translate = lang === "ru" ? null : relayTranslator(dict.strings);
    const root = doc.documentElement;
    if (!root || (!translate && !touched)) return; // русский с самого начала — страницу не трогаем
    touched = true;
    root.setAttribute("lang", lang);
    walk(doc); // русский после другого языка — вернуть оригиналы
    if (translate && !watching) {
      observer.observe(root, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: RELAY_ATTRS });
      watching = true;
    } else if (!translate && watching) { observer.disconnect(); watching = false; }
  }
  return { apply };
}

function relayDict() {
  try { return ipcRenderer.sendSync("i18n:dict", "relay") || { lang: "ru", strings: {} }; } catch (_) { return { lang: "ru", strings: {} }; }
}
if (typeof document !== "undefined" && typeof MutationObserver !== "undefined") {
  const page = relayPageI18n(document, MutationObserver);
  let dict = relayDict(), ready = false;
  const run = () => { try { page.apply(dict); } catch (_) {} };
  const start = () => { ready = true; run(); };
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start, { once: true }); else start();
  ipcRenderer.on("i18n:changed", () => { dict = relayDict(); if (ready) run(); });
}
