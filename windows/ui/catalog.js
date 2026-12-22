"use strict";
// Каталог «Функции» MU Station — как в Mac Utils: одно правило «включено = есть везде (окно, трей, поиск), выключено = нет
// нигде (ни пунктов, ни клавиш, ни фоновых процессов)». Здесь — список функций, категории и выключатели, которых раньше
// не было: общий буфер, файлы, ДБЖ, «Удалённые подключения». Остальные выключатели живут там же, где жили (ссылки —
// links.json, трансляция — share-screen.json, «Зима» — winter-settings, автозапуск и обновления — server.json):
// main.js отдаёт их через adapters, второй копии настроек нет.
// Свои выключатели и тема окна — %APPDATA%\Mac Utils Share\station.json.

const fs = require("fs");
const { LANGS } = require("../i18n");

const CATEGORIES = [
  { id: "link" },
  { id: "server" },
  { id: "more" },
];

// icon — имя значка страницы (ui/page/icons.js); section — свой раздел в боковой панели, когда функция включена.
// Названия и описания — station.feature.<id>.name|desc, категории — station.cat.<id> (i18n/station/<язык>.js).
const FEATURES = [
  { id: "clip", cat: "link", icon: "clip" },
  { id: "files", cat: "link", icon: "file", section: "files" },
  // §7.3: «Отправить на Mac» в Проводнике (HKCU, link/send-to-mac.js) и зона в разделе «Файлы».
  { id: "sendToMac", cat: "link", icon: "send", isNew: true, section: "files" },
  { id: "links", cat: "link", icon: "globe" },
  // Выключен — в окне нет раздела «Сервер и RDP», плиток и пометок про сервер, чек-лист не читается (station.json, serverMode).
  // Сам модуль server/ работает всегда: сеанс, правила, обновления и status для Mac от показа не зависят.
  { id: "serverMode", cat: "server", icon: "server", configure: "server" },
  { id: "autostart", cat: "server", icon: "power", isNew: true },
  { id: "rdpRules", cat: "server", icon: "rdp", isNew: true, configure: "server", serverOnly: true },
  { id: "updates", cat: "server", icon: "update", isNew: true, configure: "server" },
  { id: "power", cat: "server", icon: "restart", isNew: true },
  { id: "broadcast", cat: "more", icon: "cast", section: "broadcast" },
  { id: "remote", cat: "more", icon: "list", section: "remote" },
  { id: "ups", cat: "more", icon: "bolt" },
  { id: "winter", cat: "more", icon: "snow", section: "winter" },
];
const IDS = FEATURES.map((f) => f.id);
// Свои выключатели каталога (остальные — у модулей). По умолчанию всё включено: так работало до каталога.
const OWN = ["clip", "files", "sendToMac", "ups", "remote", "power"];
const THEMES = ["system", "light", "dark"];
// Функции, которым нужен Mac: в «Просто ПК» выключены, без них (и без связанного Mac) раздела «Связь с Mac» нет.
const MAC_FEATURES = ["clip", "files", "sendToMac", "links", "power", "ups"];
// Как пользуются ПК — ответ на вопрос первого запуска: «Просто ПК», «ПК и мой Mac», «Сервер». Это набор выключателей:
// потом любую функцию включают в «Функциях». "ask" — новая установка, ещё не ответили (работает как «Просто ПК»).
const SETUPS = {
  pc: { mac: false, serverMode: false, updates: "idle" },
  mac: { mac: true, serverMode: false, updates: "idle" },
  server: { mac: true, serverMode: true, updates: "night" },
};

// «ДБЖ для Mac» у новой установки (upsAuto): "search" — выключен, но включится сам, если на ПК найдётся ДБЖ; "on" — включился сам;
// "" — решил человек (или установка прежняя): автоматика не трогает.
const UPS_AUTO = ["search", "on", ""];

class StationPrefs {
  constructor(file) {
    this.file = file || null;
    this.data = { features: Object.fromEntries(OWN.map((id) => [id, true])), theme: "system", seenAt: 0, lastVersion: "", since: 0, lang: "", setup: null, fresh: false, serverMode: true, upsAuto: "" };
    this.existed = !!this.file && fs.existsSync(this.file); // файл без setup — от прежней версии (initSetup)
    if (this.file) {
      try {
        const d = JSON.parse(fs.readFileSync(this.file, "utf8"));
        for (const id of OWN) if (typeof d?.features?.[id] === "boolean") this.data.features[id] = d.features[id];
        if (THEMES.includes(d?.theme)) this.data.theme = d.theme;
        if (Number.isFinite(d?.seenAt)) this.data.seenAt = d.seenAt;
        if (typeof d?.lastVersion === "string") this.data.lastVersion = d.lastVersion.slice(0, 40);
        if (Number.isFinite(d?.since)) this.data.since = d.since;
        if (d?.setup === "ask" || Object.hasOwn(SETUPS, d?.setup ?? "")) this.data.setup = d.setup;
        this.data.fresh = d?.fresh === true;
        if (UPS_AUTO.includes(d?.upsAuto)) this.data.upsAuto = d.upsAuto;
        if (typeof d?.serverMode === "boolean") this.data.serverMode = d.serverMode;
        if (LANGS.includes(d?.lang)) this.data.lang = d.lang; // "" — ещё не выбран (main берёт установщик или систему)
      } catch (_) {}
    }
  }

  /**
   * Первый запуск версии с вопросом. Уже стояла (upgraded или station.json без setup) — вопроса нет, всё как было. Новая — "ask", функции
   * для Mac выключены до ответа; fresh — «раньше называлась…» ей не говорим. Сохраняется сразу: со второго запуска настройки есть и у новой установки.
   */
  initSetup(upgraded) {
    if (this.data.setup !== null) return;
    this.set(upgraded || this.existed ? { setup: "server", serverMode: true }
      : { setup: "ask", fresh: true, serverMode: false, upsAuto: "search", features: Object.fromEntries(OWN.map((id) => [id, false])) });
  }

  /** Ещё ищем ДБЖ? */
  get upsWanted() { return this.data.upsAuto === "search" && !this.data.features.ups; }

  set(patch) {
    this.data = { ...this.data, ...patch, features: { ...this.data.features, ...(patch.features || {}) } };
    if (this.file) { try { fs.writeFileSync(this.file, JSON.stringify(this.data)); } catch (_) {} }
  }
}

/**
 * Выключатели всех функций. adapters: { id: { get() → bool, set(on) } } — для функций с настройкой у модуля; для своих
 * (OWN) — prefs. Модуль не поднялся (adapter.get бросил) — функция считается выключенной и недоступной (available: false).
 */
function createCatalog(prefs, adapters = {}, { log = () => {}, onChange = () => {} } = {}) {
  const has = (id) => Object.hasOwn(adapters, id);
  function isOn(id) {
    if (!IDS.includes(id)) return false;
    if (has(id)) { try { return !!adapters[id].get(); } catch (_) { return false; } }
    return prefs.data.features[id] !== false;
  }
  function available(id) {
    if (!IDS.includes(id)) return false;
    if (!has(id)) return OWN.includes(id);
    try { adapters[id].get(); return true; } catch (_) { return false; }
  }
  function set(id, on) {
    if (!IDS.includes(id) || !available(id)) return false;
    if (isOn(id) === !!on) return true;
    try {
      if (has(id)) adapters[id].set(!!on);
      else prefs.set({ features: { [id]: !!on } });
    } catch (e) { log(`ui: функция ${id} не переключилась: ${e && e.message}`); return false; }
    log(`ui: функция ${id} ${on ? "вкл" : "выкл"}`);
    try { onChange(id, !!on); } catch (_) {}
    return true;
  }
  const states = () => Object.fromEntries(IDS.map((id) => [id, isOn(id)]));
  return { isOn, available, set, states };
}

module.exports = { CATEGORIES, FEATURES, IDS, OWN, THEMES, SETUPS, MAC_FEATURES, StationPrefs, createCatalog };
