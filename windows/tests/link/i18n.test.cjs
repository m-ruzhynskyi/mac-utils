"use strict";
// Связь с Mac и страница трансляции на трёх языках: словари windows/i18n/{link,relay}/{ru,uk,en}.js с одинаковыми ключами,
// окно «Связать с Mac» (pair-preload.js + pair.js), строки трея и ДБЖ, перевод страницы ретранслятора в preload.js
// (сам код preload — в vm с поддельными electron и DOM: в песочнице preload не может require своих модулей).
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const i18n = require("../../i18n");
const root = path.join(__dirname, "..", "..");
const dict = (area) => Object.fromEntries(i18n.LANGS.map((l) => [l, require(`../../i18n/${area}/${l}.js`)]));
const D = { link: dict("link"), relay: dict("relay") };
const params = (v) => [...String(v).matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort().join(",");

for (const area of ["link", "relay"]) {
  test(`словари ${area}: одинаковые ключи на uk/en/ru, ${area}.*, значения непустые, подстановки одни и те же`, () => {
    const ru = Object.keys(D[area].ru).sort();
    assert.ok(ru.length > 30, `ключей: ${ru.length}`);
    for (const l of i18n.LANGS) {
      assert.deepEqual(Object.keys(D[area][l]).sort(), ru, `ключи ${l}`);
      for (const [k, v] of Object.entries(D[area][l])) {
        assert.ok(k.startsWith(`${area}.`), k);
        assert.ok(typeof v === "string" && v.trim().length > 0, `${l}: ${k} пусто`);
        assert.equal(params(v), params(D[area].ru[k]), `${l}: ${k} подстановки`);
      }
    }
    for (const v of Object.values(D[area].uk)) assert.ok(!v.includes("'"), `украинский апостроф — ’: ${v}`);
  });
}

test("relay: ключ — «relay.» + русский текст страницы, русское значение совпадает с ним", () => {
  for (const [k, v] of Object.entries(D.relay.ru)) assert.equal(v, k.slice("relay.".length));
});

test("link: ключи из кода есть в словаре, разметка окна совпадает с русским словарём, запасные строки pair.js — тоже", () => {
  const files = ["index.js", "power.js", "server.js", "pair.js", "pair.html"].map((f) => fs.readFileSync(path.join(root, "link", f), "utf8"));
  const used = new Set(files.flatMap((s) => [...s.matchAll(/["'`](link\.[\w.]+)["'`]/g)].map((m) => m[1])));
  assert.ok(used.size > 30, `ключей в коде: ${used.size}`);
  for (const k of used) assert.ok(Object.hasOwn(D.link.ru, k), `нет ключа ${k}`);
  // Без моста window.i18n окно остаётся русским: текст в разметке = русский словарь.
  const html = files[4];
  for (const m of html.matchAll(/data-i18n="([\w.]+)">([^<]*)</g)) assert.equal(m[2], D.link.ru[m[1]], m[1]);
  const pairJs = files[3];
  const RU = vm.runInNewContext(`(${/const RU = (\{[\s\S]*?\n\});/.exec(pairJs)[1]})`);
  for (const [k, v] of Object.entries(RU)) assert.equal(v, D.link.ru[k], `pair.js RU ${k}`);
  // Протокол MU Link не переводится: коды и поля остаются в server.js как были.
  assert.match(files[2], /"pairing-closed"/);
});

test("трей и ДБЖ: строки на языке интерфейса, по умолчанию — русские", () => {
  const { describe } = require("../../link/index");
  const { describePower } = require("../../link/power");
  const state = { macs: [{ name: "MacBook Air", online: true, rtt: 18 }, { name: "Mac mini", online: false, rtt: null }], problem: "tailscale" };
  assert.equal(i18n.getLang(), "ru");
  assert.deepEqual(describe(state).lines, ["Mac «MacBook Air» на связи · 18 мс", "Mac «Mac mini» — нет связи"]);
  try {
    i18n.setLang("en");
    assert.deepEqual(describe(state).lines, ["Mac “MacBook Air” online · 18 ms", "Mac “Mac mini” — offline"]);
    assert.match(describe(state).problem, /^Tailscale isn’t connected yet/);
    assert.equal(describePower({ source: "battery", via: "nut", onBatterySec: 75, percent: 64, low: true }), "UPS: on battery 1:15 · 64 % · running low");
    i18n.setLang("uk");
    assert.deepEqual(describe(state).lines, ["Mac «MacBook Air» на зв’язку · 18 мс", "Mac «Mac mini» — немає зв’язку"]);
    assert.equal(describePower({ source: "ac", via: "viewpower" }), "ДБЖ: від мережі · ViewPower");
    assert.match(describe({ macs: [], problem: "Порт 47130 закритий або зайнятий" }).problem, /Norton/);
  } finally { i18n.setLang("ru"); }
});

// ---------- окно «Связать с Mac» ----------
function loadPairPreload(lang) {
  const exposed = {};
  const electron = {
    contextBridge: { exposeInMainWorld: (name, api) => { exposed[name] = api; } },
    ipcRenderer: { sendSync: (ch, area) => (ch === "i18n:dict" ? i18n.pageDict(area, lang) : undefined), invoke: async () => null, on() {}, removeAllListeners() {} },
  };
  vm.runInNewContext(fs.readFileSync(path.join(root, "link", "pair-preload.js"), "utf8"), { require: () => electron });
  return exposed;
}

async function runPairPage(windowI18n) {
  const els = new Map();
  const el = (id) => {
    if (!els.has(id)) els.set(id, { id, textContent: "", hidden: false, value: "", dataset: {}, children: [], className: "", type: "",
      addEventListener() {}, replaceChildren() { this.children = []; }, append(...c) { this.children.push(...c); }, setAttribute() {} });
    return els.get(id);
  };
  const state = { name: "PC", port: 47130, listening: ["100.64.0.2"], problem: null,
    pairing: { open: true, code: "123456", secondsLeft: 125, ended: null }, macs: [{ name: "Air", online: true, rtt: 9, pub: "k" }] };
  const window = { link: { state: async () => state, newCode: async () => state, unpair: async () => state, rename: async () => state, onState() {} } };
  if (windowI18n) window.i18n = windowI18n;
  const document = { getElementById: el, querySelectorAll: () => [], activeElement: null, documentElement: { lang: "ru" }, createElement: () => el(Symbol("x")) };
  vm.runInNewContext(fs.readFileSync(path.join(root, "link", "pair.js"), "utf8"), { window, document, setInterval: () => 0, console });
  await new Promise((r) => setImmediate(r));
  return { note: el("codeNote").textContent, address: el("address").textContent, mac: els.get("macs").children[0] };
}

test("окно «Связать с Mac»: без моста i18n — по-русски и без падения; с мостом — английский из словаря", async () => {
  const ru = await runPairPage(null);
  assert.equal(ru.note, "Действует ещё 2:05 · 5 неверных попыток — код сгорает");
  assert.equal(ru.address, "Mac подключается к: 100.64.0.2 (порт 47130)");
  const { i18n: bridge } = loadPairPreload("en");
  assert.equal(bridge.lang, "en");
  const en = await runPairPage(bridge);
  assert.equal(en.note, "Valid for 2:05 more · 5 wrong tries and the code burns out");
  assert.equal(en.address, "The Mac connects to: 100.64.0.2 (port 47130)");
  assert.equal(bridge.t("no.such.key"), "no.such.key");
});

// ---------- страница трансляции: перевод в preload.js ----------
class FakeNode {
  constructor(nodeType, nodeName) { this.nodeType = nodeType; this.nodeName = nodeName; this.childNodes = []; this.parentNode = null; }
  get firstChild() { return this.childNodes[0] || null; }
  get nextSibling() { const s = this.parentNode?.childNodes; return s ? s[s.indexOf(this) + 1] || null : null; }
  append(...nodes) { for (const n of nodes) { n.parentNode = this; this.childNodes.push(n); } return this; }
}
class FakeText extends FakeNode { constructor(v) { super(3, "#text"); this.nodeValue = v; } }
class FakeEl extends FakeNode {
  constructor(tag, attrs = {}) { super(1, tag.toUpperCase()); this.attrs = new Map(Object.entries(attrs)); }
  hasAttribute(n) { return this.attrs.has(n); }
  getAttribute(n) { return this.attrs.has(n) ? this.attrs.get(n) : null; }
  setAttribute(n, v) { this.attrs.set(n, String(v)); }
}
const h = (tag, attrs, ...kids) => new FakeEl(tag, attrs).append(...kids.map((k) => (typeof k === "string" ? new FakeText(k) : k)));

function loadBroadcastPreload(lang, doc) {
  const handlers = {}, exposed = {};
  let current = lang, observer = null;
  class Observer {
    constructor(cb) { this.cb = cb; this.on = false; observer = this; }
    observe(target, opts) { this.on = true; this.opts = opts; }
    disconnect() { this.on = false; }
  }
  const electron = {
    contextBridge: { exposeInMainWorld: (name, api) => { exposed[name] = api; } },
    ipcRenderer: {
      sendSync: (ch, area) => (ch === "version" ? "test" : ch === "i18n:dict" ? i18n.pageDict(area, current) : undefined),
      on: (ch, fn) => { handlers[ch] = fn; }, send() {}, invoke: async () => null, removeAllListeners() {},
    },
  };
  vm.runInNewContext(fs.readFileSync(path.join(root, "preload.js"), "utf8"), { require: () => electron, document: doc, MutationObserver: Observer });
  return {
    exposed,
    observer: () => observer,
    mutate: (records) => observer.on && observer.cb(records),
    switchTo: (l) => { current = l; handlers["i18n:changed"]?.({}, l); },
  };
}

function page() {
  const live = h("span", { id: "liveText" }, "В эфире · Видео · видеокарта · смотрят: Петя, Аня · монитор 2, выбор: Аня");
  const status = h("div", { id: "status" }, "Введите ID собеседника и нажмите «Смотреть» — или транслируйте свой экран.", h("br"),
    h("span", { class: "muted" }, "Свой ID сообщите тому, кто будет смотреть вас. Каждого зрителя вы сначала разрешаете."));
  const input = h("input", { id: "code", placeholder: "ID собеседника, 10 цифр", "aria-label": "ID собеседника" });
  const mute = h("button", { id: "muteButton", title: "Звук каких программ не передавать — можно менять прямо в эфире" }, "🔇 Звук");
  const tile = h("button", { "aria-label": "Монитор 2, основной, 3840 на 2160, 175 %, показывается сейчас", "data-tip": "Монитор 2 · 3840×2160 · 175 % · клавиша 2" }, "2");
  const request = h("p", { id: "requestText" }, "ID 123 456 7890. Зритель только смотрит и может ставить метки — управлять компьютером он не может. Отпечаток ключа: AB12. Ключ изменился: раньше был другой — проверьте у зрителя.");
  const script = h("script", {}, "status(\"Подключаюсь…\")");
  const title = h("title", {}, "Mac Utils — трансляция экрана");
  const html = h("html", { lang: "ru" }, h("head", {}, title, script), h("body", {}, h("b", {}, "Mac Utils · трансляция"), live, status, input, mute, tile, request,
    h("p", {}, "Имя «Видео» зрителя, не из словаря")));
  const doc = new FakeNode(9, "#document");
  doc.append(html);
  Object.assign(doc, { documentElement: html, readyState: "complete", addEventListener() {} });
  return { doc, html, title, live, status, input, mute, tile, request, script };
}

test("страница трансляции: русский — страница не тронута, наблюдателя нет", () => {
  const p = page();
  const host = loadBroadcastPreload("ru", p.doc);
  assert.equal(host.observer().on, false);
  assert.equal(p.title.firstChild.nodeValue, "Mac Utils — трансляция экрана");
  assert.equal(p.html.getAttribute("lang"), "ru");
  assert.equal(typeof host.exposed.mu.attention, "function", "мост window.mu на месте");
  assert.equal(host.exposed.i18n, undefined, "странице ретранслятора перевод не открываем");
});

test("страница трансляции: английский — тексты, подписи, склеенные строки; скрипты не трогаются", () => {
  const p = page();
  const host = loadBroadcastPreload("en", p.doc);
  assert.equal(p.html.getAttribute("lang"), "en");
  assert.equal(p.title.firstChild.nodeValue, "Mac Utils — screen broadcast");
  assert.equal(p.live.firstChild.nodeValue, "Live · Video · GPU · watching: Петя, Аня · monitor 2, chosen by Аня");
  assert.equal(p.status.firstChild.nodeValue, "Enter the other person’s ID and click “Watch” — or broadcast your own screen.");
  assert.equal(p.input.getAttribute("placeholder"), "Their ID, 10 digits");
  assert.equal(p.input.getAttribute("aria-label"), "Their ID");
  assert.equal(p.mute.firstChild.nodeValue, "🔇 Sound");
  assert.equal(p.mute.getAttribute("title"), "Which apps’ sound to keep out of the broadcast — you can change it while live");
  assert.equal(p.tile.getAttribute("aria-label"), "Monitor 2, primary, 3840 by 2160, 175 %, showing now");
  assert.equal(p.tile.getAttribute("data-tip"), "Monitor 2 · 3840×2160 · 175 % · key 2");
  assert.equal(p.request.firstChild.nodeValue,
    "ID 123 456 7890. The viewer can only watch and place markers — they can’t control the computer. Key fingerprint: AB12. The key has changed: it used to be a different one — check with the viewer.");
  assert.equal(p.script.firstChild.nodeValue, "status(\"Подключаюсь…\")");
  assert.equal(p.doc.documentElement.childNodes[1].childNodes.at(-1).firstChild.nodeValue, "Имя «Видео» зрителя, не из словаря", "незнакомое — как есть");
  assert.equal(host.observer().on, true);
});

test("страница трансляции: новые тексты страницы переводятся, свои правки не зацикливаются, смена языка — без перезагрузки", () => {
  const p = page();
  const host = loadBroadcastPreload("uk", p.doc);
  // Страница пишет новый текст (textContent → новый узел) и меняет подпись.
  const node = new FakeText("Ждём, пока 123 456 7890 разрешит подключение…");
  p.status.childNodes = []; p.status.append(node);
  p.mute.setAttribute("title", "Крестики-нолики со зрителем");
  host.mutate([{ type: "childList", target: p.status, addedNodes: [node] }, { type: "attributes", target: p.mute, attributeName: "title" }]);
  assert.equal(node.nodeValue, "Чекаємо, доки 123 456 7890 дозволить підключення…");
  assert.equal(p.mute.getAttribute("title"), "Хрестики-нулики з глядачем");
  // Запись о нашей же правке — ничего не меняет.
  host.mutate([{ type: "characterData", target: node }]);
  assert.equal(node.nodeValue, "Чекаємо, доки 123 456 7890 дозволить підключення…");
  // Страница вернула в узел русский текст — снова перевод.
  node.nodeValue = "Подключаюсь…";
  host.mutate([{ type: "characterData", target: node }]);
  assert.equal(node.nodeValue, "Підключаюся…");
  // Язык сменился: перевод заново от русского оригинала.
  host.switchTo("en");
  assert.equal(node.nodeValue, "Connecting…");
  assert.equal(p.mute.getAttribute("title"), "Tic-tac-toe with a viewer");
  assert.equal(p.title.firstChild.nodeValue, "Mac Utils — screen broadcast");
  // Обратно на русский: оригиналы на месте, наблюдатель снят.
  host.switchTo("ru");
  assert.equal(node.nodeValue, "Подключаюсь…");
  assert.equal(p.mute.getAttribute("title"), "Крестики-нолики со зрителем");
  assert.equal(p.live.firstChild.nodeValue, "В эфире · Видео · видеокарта · смотрят: Петя, Аня · монитор 2, выбор: Аня");
  assert.equal(p.input.getAttribute("placeholder"), "ID собеседника, 10 цифр");
  assert.equal(p.html.getAttribute("lang"), "ru");
  assert.equal(host.observer().on, false);
});

test("словарь relay целиком: каждая строка (и шаблон с подстановками) переводится движком preload так же, как в словаре", () => {
  for (const lang of ["uk", "en"]) {
    const sample = { n: "2", m: "1", w: "1920", h: "1080", i: "3", total: "20" };
    const cases = Object.keys(D.relay.ru).map((k) => {
      const src = k.slice("relay.".length);
      const p = Object.fromEntries([...src.matchAll(/\{(\w+)\}/g)].map((m) => [m[1], sample[m[1]] ?? "Q7"]));
      return { src: i18n.format(src, p, "ru"), want: i18n.format(D.relay[lang][k], p, lang) };
    });
    const nodes = cases.map((c) => new FakeText(c.src));
    const doc = new FakeNode(9, "#document");
    const html = h("html", { lang: "ru" }, h("body", {}, ...nodes.map((n) => h("p", {}, n))));
    doc.append(html);
    Object.assign(doc, { documentElement: html, readyState: "complete", addEventListener() {} });
    loadBroadcastPreload(lang, doc);
    cases.forEach((c, i) => assert.equal(nodes[i].nodeValue, c.want, `${lang}: «${c.src}»`));
  }
});

test("relay: все русские тексты разметки страницы ретранслятора и offline.html есть в словаре", () => {
  const files = [path.join(root, "..", "relay", "src", "index.html"), path.join(root, "offline.html")].filter((f) => fs.existsSync(f));
  assert.ok(files.length >= 1);
  const translate = new Set(Object.keys(D.relay.ru).map((k) => k.slice("relay.".length)));
  for (const f of files) {
    const markup = fs.readFileSync(f, "utf8").replace(/<script[\s\S]*?<\/script>/g, "").replace(/<style[\s\S]*?<\/style>/g, "");
    const found = [
      ...[...markup.matchAll(/>([^<>]*[А-Яа-яЁё][^<>]*)</g)].map((m) => m[1]),
      ...[...markup.matchAll(/(?:title|placeholder|aria-label)="([^"]*[А-Яа-яЁё][^"]*)"/g)].map((m) => m[1]),
    ].map((s) => s.replace(/^[^\p{L}«]+/u, "").trim()).filter(Boolean);
    for (const s of found) assert.ok(translate.has(s), `${path.basename(f)}: нет перевода «${s}»`);
  }
});
