"use strict";
// Языки MU Station (i18n/): словари uk / en / ru всех областей — одинаковый набор ключей, без пустых значений, полные формы
// множественного числа, одинаковые подстановки {имя}; ядро t(); выбор языка при запуске; preload-кусок окон = format();
// модель окна на en/uk — без русских строк; каждый ключ из кода MU Station есть в словаре.

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const ROOT = path.join(__dirname, "..");
const i18n = require("../i18n");

const PLURAL = { uk: ["one", "few", "many", "other"], ru: ["one", "few", "many", "other"], en: ["one", "other"] };
const params = (v) => [...new Set((typeof v === "object" ? Object.values(v).join(" ") : String(v)).match(/\{\w+\}/g) || [])].sort();

function areaDict(area, lang) {
  const file = path.join(ROOT, "i18n", area, `${lang}.js`);
  return fs.existsSync(file) ? require(file) : null;
}

test("словари: у uk, en, ru каждой области один набор ключей, ключи — с префиксом области, значения не пустые", () => {
  let total = 0;
  for (const area of i18n.AREAS) {
    const d = Object.fromEntries(i18n.LANGS.map((l) => [l, areaDict(area, l)]));
    if (!d.ru) continue; // область ещё без словарей — проверять нечего
    const keys = Object.keys(d.ru).sort();
    total += keys.length;
    for (const lang of i18n.LANGS) {
      assert.ok(d[lang], `${area}/${lang}.js есть`);
      assert.deepEqual(Object.keys(d[lang]).sort(), keys, `${area}: ключи ${lang} = ключи ru`);
      for (const [k, v] of Object.entries(d[lang])) {
        assert.ok(k.startsWith(`${area}.`), `${area}/${lang}: ${k} — с префиксом области`);
        if (v && typeof v === "object") {
          assert.deepEqual(Object.keys(v).sort(), [...PLURAL[lang]].sort(), `${area}/${lang}: ${k} — формы ${PLURAL[lang].join(", ")}`);
          for (const [form, s] of Object.entries(v)) assert.ok(typeof s === "string" && s.trim(), `${area}/${lang}: ${k}.${form} не пустое`);
        } else assert.ok(typeof v === "string" && v.trim(), `${area}/${lang}: ${k} не пустое`);
      }
    }
  }
  assert.ok(total > 300, `ключей всего: ${total}`);
});

test("словари: подстановки {имя} одинаковые на трёх языках; украинский — с ’, без ' в словах", () => {
  for (const area of i18n.AREAS) {
    const ru = areaDict(area, "ru");
    if (!ru) continue;
    for (const lang of ["uk", "en"]) {
      const d = areaDict(area, lang);
      for (const k of Object.keys(ru)) assert.deepEqual(params(d[k]), params(ru[k]), `${area}/${lang}: ${k} — те же {…}`);
    }
    const uk = areaDict(area, "uk");
    for (const [k, v] of Object.entries(uk)) {
      const s = typeof v === "object" ? Object.values(v).join(" ") : v;
      assert.ok(!/[а-яіїєґ]'[а-яіїєґ]/i.test(s), `uk: ${k} — апостроф ’`);
    }
  }
});

test("t(): подстановка, множественное число по языку, нет ключа — русский, нет и там — сам ключ", () => {
  const uk = i18n.translator("uk"), en = i18n.translator("en"), ru = i18n.translator("ru");
  assert.equal(ru("station.server.tips", { n: 1 }), "1 совет");
  assert.equal(ru("station.server.tips", { n: 3 }), "3 совета");
  assert.equal(ru("station.server.tips", { n: 11 }), "11 советов");
  assert.equal(ru("station.server.tips", { n: 21 }), "21 совет");
  assert.equal(uk("station.server.tips", { n: 2 }), "2 поради");
  assert.equal(uk("station.server.tips", { n: 5 }), "5 порад");
  assert.equal(en("station.server.tips", { n: 1 }), "1 tip");
  assert.equal(en("station.server.tips", { n: 2 }), "2 tips");
  assert.equal(en("station.common.online", { name: "MacBook" }), "MacBook online");
  assert.equal(en("station.common.online", {}), "{name} online", "нет параметра — {имя} остаётся (видно)");
  assert.equal(en("нет.такого"), "нет.такого");
  assert.equal(i18n.translator("de").lang, "ru", "неизвестный язык — русский");
  assert.ok(en.has("station.head.ok") && !en.has("station.nope"));
});

test("setLang: подписчики, перезагрузка старых окон, i18n:changed — остальным; тот же язык — ничего", () => {
  const before = i18n.getLang();
  const seen = [];
  const off = i18n.onChange((l) => seen.push(l));
  const reloaded = [];
  const old = { webContents: { reload: () => reloaded.push("old"), isDestroyed: () => false }, once() {} };
  i18n.reloadOnChange(old);
  try {
    i18n.setLang("ru");
    assert.equal(i18n.setLang("ru"), false, "тот же язык");
    assert.equal(i18n.setLang("xx"), false, "чужой язык");
    assert.equal(i18n.setLang("uk"), true);
    assert.equal(i18n.t("station.head.ok"), "Усе працює");
    assert.deepEqual(seen.slice(-1), ["uk"]);
    assert.ok(reloaded.length >= 1, "окно со старой разметкой перезагружено");
    const sent = [];
    const live = { webContents: { send: (ch, l) => sent.push([ch, l]) } };
    i18n.broadcast({ getAllWindows: () => [old, live] });
    assert.deepEqual(sent, [["i18n:changed", "uk"]], "окну трансляции — сигнал, старому окну — нет (его перезагрузили)");
    const d = i18n.pageDict("station", "en");
    assert.equal(d.lang, "en");
    assert.ok(Object.keys(d.strings).every((k) => k.startsWith("station.")));
    assert.deepEqual(i18n.pageDict("../etc", "en").strings, {}, "чужая область — пусто");
  } finally { off(); i18n.setLang(before); }
});

test("язык при запуске: установщик → сохранённый → язык Windows; обновление с Mac Utils Share — иначе русский", () => {
  assert.equal(i18n.parseInstallLang("1058"), "uk");
  assert.equal(i18n.parseInstallLang(" 1033\r\n"), "en");
  assert.equal(i18n.parseInstallLang("1049"), "ru");
  assert.equal(i18n.parseInstallLang("en"), "en");
  assert.equal(i18n.parseInstallLang("1031"), null);
  assert.equal(i18n.parseInstallLang(""), null);
  assert.equal(i18n.detect(["de-DE", "uk-UA"]), "uk");
  assert.equal(i18n.detect(["de-DE"]), "en");
  assert.equal(i18n.detect(["de-DE"], "ru"), "ru");
  assert.deepEqual(i18n.resolveLang({ installed: "1058", saved: "en", locales: ["ru-RU"] }), { lang: "uk", source: "installer" });
  assert.deepEqual(i18n.resolveLang({ installed: null, saved: "en", locales: ["ru-RU"] }), { lang: "en", source: "saved" });
  assert.deepEqual(i18n.resolveLang({ upgraded: true, locales: ["uk-UA"] }), { lang: "uk", source: "upgrade" });
  assert.deepEqual(i18n.resolveLang({ upgraded: true, locales: ["de-DE"] }), { lang: "ru", source: "upgrade" }, "1.3.92 был на русском");
  assert.deepEqual(i18n.resolveLang({ upgraded: false, locales: ["de-DE"] }), { lang: "en", source: "system" });
});

test("preload-кусок окон (sandbox, без require) выбирает форму и подставляет так же, как format()", () => {
  const src = fs.readFileSync(path.join(ROOT, "server", "quit-preload.js"), "utf8");
  for (const lang of i18n.LANGS) {
    const exposed = {};
    const electron = {
      contextBridge: { exposeInMainWorld: (k, v) => { exposed[k] = v; } },
      ipcRenderer: { send() {}, sendSync: (ch, area) => (ch === "i18n:dict" ? i18n.pageDict(area, lang) : null) },
    };
    vm.runInNewContext(src, { require: (m) => (m === "electron" ? electron : null), Intl });
    const t = i18n.translator(lang);
    assert.equal(exposed.i18n.lang, lang);
    for (const n of [0, 1, 2, 5, 11, 21, 1.5]) assert.equal(exposed.i18n.t("station.server.tips", { n }), t("station.server.tips", { n }), `${lang}: n=${n}`);
    assert.equal(exposed.i18n.t("station.quit.heading"), t("station.quit.heading"));
    assert.equal(exposed.i18n.t("station.nope"), "station.nope");
  }
});

// Ключи из кода MU Station (окно, трей, тосты, журнал, выход) — все есть в словаре.
test("каждый ключ station.* из кода есть в словаре; каждая подпись страницы S(\"…\") — в station.page.*", () => {
  const files = ["main.js", "tray.js", "ui/index.js", "ui/view.js", "ui/tray-menu.js", "ui/toast.js", "server/quit-window.js", "server/quit.html", "server/quit-page.js"];
  const t = i18n.translator("ru");
  for (const f of files) {
    const src = fs.readFileSync(path.join(ROOT, f), "utf8");
    for (const [, k] of src.matchAll(/["'`](station\.[A-Za-z0-9.-]+[A-Za-z0-9])["'`]/g)) if (!/^station\.(json|html)$/.test(k)) assert.ok(t.has(k) || t.has(`${k}.title`), `${f}: ${k}`);
  }
  const page = fs.readFileSync(path.join(ROOT, "ui", "page", "station.js"), "utf8");
  for (const [, k] of page.matchAll(/S\("(\w+)"/g)) assert.ok(t.has(`station.page.${k}`), `station.js: S("${k}")`);
  assert.ok(!/["'`][^"'`\n]*[А-Яа-яЁёІіЇїЄєҐґ][^"'`\n]*["'`]/.test(page.replace(/\/\/[^\n]*/g, "")), "в station.js нет русских строк — только ключи");
});

test("модель окна и трей на en и uk: всё по словарю, русских строк нет (кроме имени папки «С Mac»)", () => {
  const view = require("../ui/view");
  const catalog = require("../ui/catalog");
  const checklist = require("../ui/checklist");
  const now = Date.now();
  const s = {
    now, since: now - 86400e3, appName: "MU Station", version: "1.4.7", theme: "system",
    host: { name: "WORKSTATION", os: "Windows 11 Pro", uptimeSec: 3 * 86400 },
    features: Object.fromEntries(catalog.IDS.map((id) => [id, true])), available: {},
    link: { macs: [{ name: "MacBook", online: true, rtt: 12 }], paired: true },
    session: { kind: "rdp", state: "locked", client: "MACBOOK", width: 2560, height: 1600 }, rules: { winter: "eco", clipboardViaRdp: true, fromLinkedMac: true, broadcastBlocked: true },
    power: { source: "battery", percent: 80, minutesLeft: 12, via: "nut" }, load: { cpu: 12, mem: 40, diskFreeGB: 100 }, loadHistory: [10, 20],
    update: { pending: "1.4.9", mode: "idle" }, server: { autostartActive: false, winterRdp: "pause", rdpRules: true },
    checklist: checklist.items({ os: "Windows 11 Home", sleepAc: 600, autostart: false, autoLogon: "0" }),
    broadcast: { open: true, live: true }, winter: { state: "paused", lines: [] }, remote: { hotkey: "Ctrl+Alt+A", hotkeyOk: false, hasFile: true, fileName: "c.xlsx", counts: { favorites: 1, recents: 2 } },
    journal: { away: true, items: [
      { at: now - 3600e3, kind: "file", key: "station.ev.file", params: { name: "a.pdf", size: " · 2 KB" }, path: "x" },
      { at: now - 7200e3, kind: "rdp", key: "station.ev.rdpOffWinterClip" },
      { at: now - 9000e3, kind: "info", title: "Старое событие", body: "до языков" },
    ] },
  };
  const strings = (o, out = []) => {
    if (typeof o === "string") out.push(o);
    else if (o && typeof o === "object") for (const [k, v] of Object.entries(o)) if (!["act", "arg", "icon", "id", "kind"].includes(k)) strings(v, out);
    return out;
  };
  for (const lang of ["en", "uk"]) {
    const m = view.build({ ...s, lang });
    assert.equal(m.lang, lang);
    assert.equal(m.params.lang, lang);
    assert.deepEqual(m.langs.map((l) => l.title), ["Українська", "English", "Русский"]);
    const left = strings(m).filter((x) => /[ЁёЫыЭэЪъ]|[А-Яа-я]/.test(x) && !/С Mac|Старое событие|до языков|Українська|Русский/.test(x));
    if (lang === "en") assert.deepEqual(left, [], "en: без кириллицы");
    else assert.deepEqual(left.filter((x) => /[ЁёЫыЭэЪъ]/.test(x)), [], "uk: без русских букв ё, ы, э, ъ");
    assert.ok(!strings(m).some((x) => /^station\./.test(x)), `${lang}: ключ без перевода не виден`);
    assert.equal(m.overview.events.items[2].title, "Старое событие", "запись до языков — как записана");
  }
  assert.equal(view.build({ ...s, lang: "en" }).overview.events.title, "While you were away");
  assert.equal(view.build({ ...s, lang: "uk" }).overview.events.items[1].body, "«Зима» схована, буфер MU Link знову працює.");
  // Трей: те же ключи.
  const tray = require("../ui/tray-menu");
  const m = tray.build({ headline: () => "ok", open() {}, groups: [], update: () => ({ pending: "1.4.9" }), features() {}, params() {}, quit() {}, t: i18n.translator("en") });
  const labels = [...m.sections.flatMap((f) => f()), ...m.core()].map((x) => x.label).filter(Boolean);
  assert.ok(labels.includes("Open MU Station") && labels.includes("Quit MU Station…") && labels.includes("Update 1.4.9 downloaded"), labels.join(" | "));
});

// en без кириллицы — кроме явных исключений: имя папки на диске «С Mac» и цитаты интерфейса Mac Utils (он только по-русски,
// человек ищет на Mac ровно эти слова).
test("en: кириллица только в исключениях — папка «С Mac» и цитаты меню Mac Utils", () => {
  const ALLOWED = new Set(["station.ev.file.body", "station.feature.files.desc", "station.linkPage.noteFiles", "station.files.receiveSub", "station.files.whereDefault",
    "link.pair.howBefore", "link.pair.howPc", "link.pair.howAfter", "link.pair.helpTitle"]);
  for (const area of i18n.AREAS) { // relay — тоже: ключи там русские (исходный текст страницы), значения — нет
    const en = areaDict(area, "en");
    if (!en) continue;
    for (const [k, v] of Object.entries(en)) {
      const s = typeof v === "object" ? Object.values(v).join(" ") : v;
      if (ALLOWED.has(k)) continue;
      assert.ok(!/[А-Яа-яЁёІіЇїЄєҐґ]/.test(s), `en: ${k} — без кириллицы`);
    }
  }
});
