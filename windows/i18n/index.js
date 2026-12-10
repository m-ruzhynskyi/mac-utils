"use strict";
// Языки MU Station: українська, English, русский. Все строки интерфейса — по ключам из словарей i18n/<область>/<язык>.js,
// без библиотек: t(key, params) подставляет {имя} и выбирает форму множественного числа ({ one, few, many, other } для
// uk и ru, { one, other } для en — по Intl.PluralRules). Язык — только локальная настройка (station.json → lang):
// протокол с Mac и relay не меняются.
//
// Области: station — окно MU Station, трей, тосты, журнал, окно выхода; remote — «Удалённые подключения»; winter — «Зима»;
// link — окно связывания и тексты MU Link; relay — подписи страницы трансляции (переводятся в preload окна трансляции,
// сама страница relay не меняется).
// Окна с preload получают словарь своей области синхронно: ipc "i18n:dict" (область) → { lang, strings }. Сменился язык —
// окнам уходит "i18n:changed"; окна, которые не умеют перерисоваться сами, перезагружаются (reloadOnChange).

const LANGS = ["uk", "en", "ru"];
const NAMES = { uk: "Українська", en: "English", ru: "Русский" };
const AREAS = ["station", "remote", "winter", "link", "relay"];
const FALLBACK = "ru"; // источник: русский словарь полный, им же закрываются дыры (тест ключей не даёт им появиться)

function load(area, lang) {
  try { return require(`./${area}/${lang}.js`); } catch (e) { if (e && e.code === "MODULE_NOT_FOUND") return {}; throw e; }
}
const DICTS = Object.fromEntries(LANGS.map((lang) => [lang, Object.assign({}, ...AREAS.map((a) => load(a, lang)))]));

const valid = (lang) => LANGS.includes(lang);
const rulesCache = new Map();
const rules = (lang) => { if (!rulesCache.has(lang)) rulesCache.set(lang, new Intl.PluralRules(lang)); return rulesCache.get(lang); };

/** Значение словаря → строка: форма множественного числа по params.n, подстановка {имя}. */
function format(value, params, lang) {
  let v = value;
  if (v && typeof v === "object") v = v[rules(lang).select(Number(params?.n))] ?? v.other ?? v.many ?? "";
  return String(v).replace(/\{(\w+)\}/g, (m, k) => (params && params[k] != null ? String(params[k]) : m));
}

/** Переводчик для языка: t(key, params). Нет ключа — русский; нет и там — сам ключ (видно в тестах). t.has(key). */
function translator(lang) {
  const l = valid(lang) ? lang : FALLBACK;
  const d = DICTS[l], fb = DICTS[FALLBACK];
  const t = (key, params) => {
    if (Object.hasOwn(d, key)) return format(d[key], params, l);
    if (Object.hasOwn(fb, key)) return format(fb[key], params, FALLBACK);
    return key;
  };
  t.lang = l;
  t.has = (key) => Object.hasOwn(d, key) || Object.hasOwn(fb, key);
  return t;
}

// ---------- текущий язык процесса main ----------
let current = translator(FALLBACK);
const listeners = new Set();
const reloadable = new Set();

function getLang() { return current.lang; }
/** Сменить язык: переводчик, подписчики (окно, трей), окна с "i18n:changed"; reloadOnChange-окна перезагружаются. */
function setLang(lang) {
  if (!valid(lang) || lang === current.lang) return false;
  current = translator(lang);
  for (const fn of [...listeners]) { try { fn(current.lang); } catch (_) {} }
  for (const wc of [...reloadable]) {
    if (!wc || wc.isDestroyed?.()) { reloadable.delete(wc); continue; }
    try { wc.reload(); } catch (_) {}
  }
  return true;
}
const t = (key, params) => current(key, params);
t.has = (key) => current.has(key);
function onChange(fn) { listeners.add(fn); return () => listeners.delete(fn); }
/** Окно со старой разметкой: при смене языка — перезагрузить (preload заново возьмёт словарь). */
function reloadOnChange(win) {
  const wc = win?.webContents;
  if (!wc) return;
  reloadable.add(wc);
  try { win.once?.("closed", () => reloadable.delete(wc)); } catch (_) {}
}

/** Словарь области для окна: только её ключи (формы множественного числа — объектом, их выбирает preload). */
function pageDict(area, lang = current.lang) {
  const l = valid(lang) ? lang : FALLBACK;
  if (!AREAS.includes(area)) return { lang: l, strings: {} };
  const prefix = `${area}.`, out = {};
  for (const src of [DICTS[FALLBACK], DICTS[l]]) for (const [k, v] of Object.entries(src)) if (k.startsWith(prefix)) out[k] = v;
  return { lang: l, strings: out };
}

/** ipc для preload-окон: sendSync("i18n:dict", область). Один раз на ipcMain. */
const served = new WeakSet();
function serve(ipcMain) {
  if (!ipcMain || served.has(ipcMain)) return;
  served.add(ipcMain);
  ipcMain.on("i18n:dict", (event, area) => { event.returnValue = pageDict(String(area || "")); });
}
/** Всем окнам: язык сменился (страница трансляции перепереводит подписи сама). */
function broadcast(BrowserWindow) {
  for (const w of BrowserWindow?.getAllWindows?.() || []) { try { if (!reloadable.has(w.webContents)) w.webContents.send("i18n:changed", current.lang); } catch (_) {} }
}

// ---------- какой язык взять ----------
/** Первый из языков системы, который есть у нас (uk-UA → uk); нет — fallback. */
function detect(locales, fallback = "en") {
  for (const l of locales || []) {
    const base = String(l || "").toLowerCase().split(/[-_]/)[0];
    if (valid(base)) return base;
  }
  return fallback;
}

/** Выбор установщика (install-lang.txt): "uk" / "en" / "ru" или код Windows (1058 / 1033 / 1049). */
function parseInstallLang(text) {
  const s = String(text || "").trim().toLowerCase();
  if (valid(s)) return s;
  return { 1058: "uk", 1033: "en", 1049: "ru" }[Number(s)] || null;
}

/**
 * Язык при запуске. Выбор установщика (файл есть — его записал ручной запуск MUStation-Setup.exe; тихое обновление его не
 * пишет) → сохранённый → обновились с Mac Utils Share без языка: язык системы, иначе русский (как было) → новая установка:
 * язык системы, иначе English. → { lang, source }.
 */
function resolveLang({ saved, installed, upgraded, locales }) {
  const inst = parseInstallLang(installed);
  if (inst) return { lang: inst, source: "installer" };
  if (valid(saved)) return { lang: saved, source: "saved" };
  return { lang: detect(locales, upgraded ? "ru" : "en"), source: upgraded ? "upgrade" : "system" };
}

/** Все ключи всех словарей (тест: одинаковый набор у трёх языков, нет пустых, формы мн. числа полные). */
const dicts = () => DICTS;

module.exports = { LANGS, NAMES, AREAS, FALLBACK, t, translator, format, getLang, setLang, onChange, reloadOnChange, pageDict, serve, broadcast,
  detect, parseInstallLang, resolveLang, dicts };
