"use strict";
// Каталог «Функции» MU Station — как в Mac Utils: одно правило «включено = есть везде (окно, трей, поиск), выключено = нет
// нигде (ни пунктов, ни клавиш, ни фоновых процессов)». Здесь — список функций, категории и выключатели, которых раньше
// не было: общий буфер, файлы, ДБЖ, «Удалённые подключения». Остальные выключатели живут там же, где жили (ссылки —
// links.json, трансляция — share-screen.json, «Зима» — winter-settings, автозапуск и обновления — server.json):
// main.js отдаёт их через adapters, второй копии настроек нет.
// Свои выключатели и тема окна — %APPDATA%\Mac Utils Share\station.json.

const fs = require("fs");

const CATEGORIES = [
  { id: "link", title: "Связь с Mac" },
  { id: "server", title: "Сервер и RDP" },
  { id: "more", title: "Трансляция · Подключения · Питание · Оформление" },
];

// icon — имя значка страницы (ui/page/icons.js); section — свой раздел в боковой панели, когда функция включена.
const FEATURES = [
  { id: "clip", cat: "link", icon: "clip", name: "Общий буфер", desc: "Скопировали на Mac — вставили на ПК, и обратно. Текст и картинки." },
  { id: "files", cat: "link", icon: "file", name: "Файлы с Mac", desc: "Перетащили на значок ПК на Mac — файл в «Рабочий стол\\С Mac»." },
  { id: "links", cat: "link", icon: "globe", name: "Ссылки с Mac", desc: "Ссылка с Mac открывается в браузере ПК. Блокировка Windows с Mac работает всегда." },
  { id: "autostart", cat: "server", icon: "power", name: "Автозапуск", isNew: true, desc: "MU Station стартует при входе в Windows — и после перезагрузки тоже." },
  { id: "rdpRules", cat: "server", icon: "rdp", name: "Правила под RDP", isNew: true, desc: "«Зима» под RDP — эко или пауза, в отключённом сеансе — спрятана. Выключить — «Зима» как настроена.", configure: "server" },
  { id: "updates", cat: "server", icon: "update", name: "Тихие обновления", isNew: true, desc: "Без окон «Перезапустить?»: ставятся, когда никто не работает.", configure: "server" },
  { id: "broadcast", cat: "more", icon: "cast", name: "Трансляция экрана", desc: "Показать экран и звук ПК зрителям по ID, смотреть чужие трансляции.", section: "broadcast" },
  { id: "remote", cat: "more", icon: "list", name: "Удалённые подключения", desc: "AnyDesk, TeamViewer, RDP, VPN из таблицы; пароли — в буфер на 30 с.", section: "remote" },
  { id: "ups", cat: "more", icon: "bolt", name: "ДБЖ для Mac", desc: "Состояние ДБЖ из ViewPower или NUT → окно «Пропал свет» на Mac." },
  { id: "winter", cat: "more", icon: "snow", name: "Зима", desc: "Снег, гирлянда и ёлка поверх окон; свои обои.", section: "winter" },
];
const IDS = FEATURES.map((f) => f.id);
// Свои выключатели каталога (остальные — у модулей). По умолчанию всё включено: так работало до каталога.
const OWN = ["clip", "files", "ups", "remote"];
const THEMES = ["system", "light", "dark"];

class StationPrefs {
  constructor(file) {
    this.file = file || null;
    this.data = { features: Object.fromEntries(OWN.map((id) => [id, true])), theme: "system", seenAt: 0, lastVersion: "", since: 0 };
    if (this.file) {
      try {
        const d = JSON.parse(fs.readFileSync(this.file, "utf8"));
        for (const id of OWN) if (typeof d?.features?.[id] === "boolean") this.data.features[id] = d.features[id];
        if (THEMES.includes(d?.theme)) this.data.theme = d.theme;
        if (Number.isFinite(d?.seenAt)) this.data.seenAt = d.seenAt;
        if (typeof d?.lastVersion === "string") this.data.lastVersion = d.lastVersion.slice(0, 40);
        if (Number.isFinite(d?.since)) this.data.since = d.since;
      } catch (_) {}
    }
  }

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
    log(`ui: функция «${FEATURES.find((f) => f.id === id).name}» ${on ? "включена" : "выключена"}`);
    try { onChange(id, !!on); } catch (_) {}
    return true;
  }
  const states = () => Object.fromEntries(IDS.map((id) => [id, isOn(id)]));
  return { isOn, available, set, states };
}

module.exports = { CATEGORIES, FEATURES, IDS, OWN, THEMES, StationPrefs, createCatalog };
