"use strict";
// «Зима» на трёх языках: словари windows/i18n/winter/{ru,uk,en}.js с одинаковыми ключами, без пустых строк;
// каждый ключ из кода «Зимы» есть в словаре; меню трея и строки состояния переключаются вместе с языком.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");

const i18n = require("../../i18n");
const D = Object.fromEntries(i18n.LANGS.map((l) => [l, require(`../../i18n/winter/${l}.js`)]));
const root = path.join(__dirname, "..", "..", "winter");

test("словари «Зимы»: одинаковые ключи на uk/en/ru, все winter.*, значения непустые", () => {
  const ru = Object.keys(D.ru).sort();
  assert.ok(ru.length > 150);
  for (const l of i18n.LANGS) {
    assert.deepEqual(Object.keys(D[l]).sort(), ru, `ключи ${l}`);
    for (const [k, v] of Object.entries(D[l])) {
      assert.match(k, /^winter\./, k);
      assert.ok(typeof v === "string" && v.trim().length > 0, `${l}: ${k} пусто`);
    }
  }
  // Подстановки {name} одни и те же во всех языках.
  const params = (v) => [...v.matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort().join(",");
  for (const k of ru) for (const l of i18n.LANGS) assert.equal(params(D[l][k]), params(D.ru[k]), `${l}: ${k} параметры`);
});

test("ключи из кода «Зимы» и все варианты настроек, пауз, гостей, зверей и обоев есть в словаре", () => {
  const src = ["menu.js", "index.js", "geometry.js", "settings-page.js", "settings.html"].map((f) => fs.readFileSync(path.join(root, f), "utf8")).join("\n");
  const used = new Set([...src.matchAll(/["'`](winter\.[\w.-]+)["'`]/g)].map((m) => m[1]));
  for (const m of src.matchAll(/P\("(\w+)"\)/g)) used.add(`winter.page.${m[1]}`);
  assert.ok(used.size > 50, `ключей в коде: ${used.size}`);
  for (const k of used) assert.ok(Object.hasOwn(D.ru, k), `нет ключа ${k}`);

  const { WinterTitles: T } = require("../../winter/core/settings");
  const groups = { wind: T.WIND, garlandMode: T.GARLAND_MODE, palette: T.PALETTE, brightness: T.BRIGHTNESS, performance: T.PERFORMANCE, atmosphere: T.ATMOSPHERE,
    pause: require("../../winter/core/policy").PAUSE_TITLES, guest: require("../../winter/core/guests").GUEST_TITLES, glow: require("../../winter/core/glow").GLOW_TITLES };
  for (const [g, ids] of Object.entries(groups)) for (const id of Object.keys(ids)) assert.ok(Object.hasOwn(D.ru, `winter.${g}.${id}`), `winter.${g}.${id}`);
  for (const w of require("../../winter/wallpapers").list) assert.equal(D.ru[`winter.wallpaper.${w.id}`], w.title);
  for (const tab of ["snow", "lights", "guests", "glow", "sound", "wallpaper", "displays", "general"]) assert.ok(D.ru[`winter.tab.${tab}`]);
});

test("русский словарь повторяет прежние подписи ядра (ничего не потерялось при переносе)", () => {
  const { WinterTitles: T } = require("../../winter/core/settings");
  for (const [k, v] of Object.entries(T.ATMOSPHERE)) assert.equal(D.ru[`winter.atmosphere.${k}`], v);
  for (const [k, v] of Object.entries(T.PERFORMANCE)) assert.equal(D.ru[`winter.performance.${k}`], v);
  for (const [k, v] of Object.entries(require("../../winter/core/policy").PAUSE_TITLES)) assert.equal(D.ru[`winter.pause.${k}`], v);
  for (const [k, v] of Object.entries(require("../../winter/core/guests").GUEST_TITLES)) assert.equal(D.ru[`winter.guest.${k}`], v);
});

test("меню трея и подписи мониторов — на выбранном языке; без кириллицы по-английски", () => {
  const { winterMenu } = require("../../winter/menu");
  const G = require("../../winter/geometry");
  const act = { toggle() {}, pause() {}, atmosphere() {}, set() {}, clearSnow() {}, openSettings() {} };
  const { defaultWinterSettings } = require("../../winter/core/settings");
  const s = { ...defaultWinterSettings(), enabled: true };
  const labels = (items) => items.flatMap((i) => [i.label, i.toolTip, ...(i.submenu ? labels(i.submenu) : [])]).filter((x) => typeof x === "string");
  const dc = { canTree: true, canSnowman: true, has: true, canCallGlow: () => true, canCallGuest: () => true, callGlow() {}, callGuest() {}, addTree() {}, addSnowman() {}, remove() {} };
  try {
    i18n.setLang("en");
    const en = labels(winterMenu({ state: "paused", reason: "rdp" }, s, { ...act, decor: dc }));
    assert.equal(en[0], "Winter");
    assert.ok(en.includes("Paused in the RDP session"));
    assert.deepEqual(en.filter((x) => /[А-Яа-яЁёІіЇїЄєҐґ]/.test(x)), []);
    assert.equal(G.displayTitle({ id: 3, size: { width: 1920, height: 1080 }, scaleFactor: 1 }, 0, 3), "Display 1 · main · 1920×1080");
    i18n.setLang("uk");
    assert.equal(winterMenu({ state: "off" }, { ...s, enabled: false }, act)[0].submenu[0].label, "Увімкнути зиму");
  } finally { i18n.setLang("ru"); }
  assert.equal(winterMenu({ state: "off" }, { ...s, enabled: false }, act)[0].label, "Зима");
});

test("«Обои…» в трее открывает вкладку по id; старые русские имена вкладок тоже понимаются", () => {
  const { winterMenu } = require("../../winter/menu");
  const { defaultWinterSettings } = require("../../winter/core/settings");
  const opened = [];
  const act = { toggle() {}, pause() {}, atmosphere() {}, set() {}, clearSnow() {}, openSettings: (tab) => opened.push(tab) };
  const items = winterMenu({ state: "running" }, { ...defaultWinterSettings(), enabled: true }, act)[0].submenu;
  items.find((i) => i.label === "Обои…").click();
  assert.deepEqual(opened, ["wallpaper"]);
  const idx = fs.readFileSync(path.join(root, "index.js"), "utf8");
  assert.match(idx, /"Обои": "wallpaper"/);
});

test("окно настроек: preload берёт словарь winter, страница не держит русских строк в коде", () => {
  const pre = fs.readFileSync(path.join(root, "settings-preload.js"), "utf8");
  assert.match(pre, /sendSync\("i18n:dict", "winter"\)/);
  assert.match(pre, /exposeInMainWorld\("i18n"/);
  const page = fs.readFileSync(path.join(root, "settings-page.js"), "utf8")
    .split(/\r?\n/).filter((l) => !/^\s*(\/\/|\/\*\*|\*)/.test(l)).map((l) => l.replace(/\/\/.*$/, "")).join("\n");
  assert.deepEqual(page.match(/[А-Яа-яЁё]+/g) || [], []);
  const idx = fs.readFileSync(path.join(root, "index.js"), "utf8");
  assert.match(idx, /i18n\.reloadOnChange\(settingsWindow\)/);
});
