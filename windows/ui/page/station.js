"use strict";
// Страница окна MU Station: рисует модель (ui/view.js) и шлёт имена действий в main. Тексты — только textContent;
// innerHTML — только значки из icons.js (константы). Раздел и поиск живут здесь, остальное — в main.

const $nav = document.getElementById("nav");
const $main = document.getElementById("main");
const $live = document.getElementById("live");
const SECTIONS = ["overview", "features", "server", "link", "remote", "broadcast", "winter", "params"];
let model = null;
let section = SECTIONS.includes(new URLSearchParams(location.search).get("section")) ? new URLSearchParams(location.search).get("section") : "overview";
let query = "";
let filter = "all"; // каталог: all | on | off
const opened = new Set(); // раскрытые «Как» в чек-листе

// ---------- DOM ----------
function h(tag, attrs, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === "class") e.className = v;
    else if (k === "text") e.textContent = v;
    else if (k === "style") Object.assign(e.style, v); // CSSOM: CSP окна не пускает атрибут style
    else if (k === "on") for (const [ev, fn] of Object.entries(v)) e.addEventListener(ev, fn);
    else e.setAttribute(k, v === true ? "" : v);
  }
  for (const k of kids.flat()) if (k != null && k !== false) e.append(k instanceof Node ? k : document.createTextNode(String(k)));
  return e;
}
const ic = (name, cls = "i") => { const s = h("span", { class: cls, "data-i": "" }); s.innerHTML = icon(name); return s; };
const logo = (cls) => { const s = h("span", { class: cls }); s.innerHTML = LOGO; return s; };
const chip = (c) => (c ? h("span", { class: `chip ${c.kind || "mute"}` }, c.kind === "ok" && c.icon !== false ? ic("check") : null, c.text) : null);
const pill = (p) => (p ? h("span", { class: `pill ${p.kind}` }, p.text) : null);
const say = (text) => { $live.textContent = ""; setTimeout(() => { $live.textContent = text; }, 30); };

async function act(name, arg) {
  const r = await window.station.act(name, arg);
  if (r?.view) { model = r.view; render(); }
  return r?.ok;
}
function go(s) {
  if (!SECTIONS.includes(s)) return;
  section = s;
  render();
  $main.scrollTop = 0;
  $main.focus({ preventScroll: true });
}
function button(a) {
  if (!a) return null;
  const cls = `btn sm${a.kind === "p" ? " p" : a.kind === "g" ? " g" : ""}`;
  return h("button", { type: "button", class: cls, on: { click: () => (a.act === "section" ? go(a.arg) : act(a.act, a.arg)) } }, a.label);
}
function toggle(on, label, onChange, disabled) {
  return h("button", { type: "button", class: "sw push", role: "switch", "aria-checked": on ? "true" : "false", "aria-label": label, disabled,
    on: { click: () => onChange(!on) } });
}
const featureToggle = (c) => toggle(c.on, c.name, (on) => act("feature", { id: c.id, on }).then(() => say(`${c.name}: ${on ? "включено" : "выключено"}`)), c.available === false);
function select(sel, label) {
  const s = h("select", { class: "dd", "aria-label": label, on: { change: (e) => act(sel.act, e.target.value) } },
    sel.options.map((o) => h("option", { value: o.id, selected: o.id === sel.value }, o.title)));
  return s;
}
const cell = (v, label) => (v && typeof v === "object" ? select(v, label) : h("span", { class: "cell" }, v));

// ---------- навигация ----------
function navItem(id, title, iconName, extra = {}) {
  return h("button", { type: "button", class: `nv${section === id ? " sel" : ""}`, "aria-current": section === id ? "page" : null, on: { click: () => go(id) } },
    ic(iconName), title, extra.tail ? h("span", { class: "tail" }, extra.tail) : null, extra.dot ? h("span", { class: `dot${extra.dot === "warn" ? " warn" : ""}` }) : null);
}
function renderNav() {
  const v = model;
  const search = h("input", { type: "search", placeholder: "Поиск", "aria-label": "Поиск функций", value: query,
    on: { input: (e) => { query = e.target.value; if (query && section !== "features") section = "features"; render(); document.querySelector(".nsearch input")?.focus(); } } });
  $nav.replaceChildren(...[
    h("div", { class: "me" }, logo("av"), h("div", {}, h("b", {}, v.me.name), h("small", {}, v.me.sub))),
    h("label", { class: "nsearch" }, search, ic("search")),
    navItem("overview", "Обзор", "home"),
    navItem("features", "Функции", "grid", { tail: v.nav.featuresTail }),
    navItem("server", "Сервер и RDP", "server", { dot: v.nav.serverDot }),
    h("div", { class: "ngl" }, "Включено"),
    v.nav.sections.map((s) => navItem(s.id, s.title, s.icon, { tail: s.tail, dot: s.dot })),
    h("div", { class: "grow" }),
    navItem("params", "Параметры", "gear"),
  ].flat());
}

// ---------- разделы ----------
const head = (title, sub, end) => h("div", { class: "ph" }, h("div", {}, h("h1", {}, title), sub ? h("p", {}, sub) : null), end ? h("div", { class: "end" }, end) : null);

function tile(t) {
  const th = h("div", { class: "th" }, h("span", { class: `ti${t.on ? " on" : ""}` }, ic(t.icon)), h("b", {}, t.title), t.chip ? chip({ ...t.chip, icon: false }) : t.note ? h("span", { class: "small note" }, t.note) : null);
  const body = [];
  if (t.spark) {
    const max = 100, pts = t.spark.map((v, i) => `${(i / (t.spark.length - 1)) * 200},${28 - (Math.max(0, Math.min(max, v ?? 0)) / max) * 26}`).join(" ");
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("class", "spark"); svg.setAttribute("viewBox", "0 0 200 30"); svg.setAttribute("preserveAspectRatio", "none"); svg.setAttribute("aria-hidden", "true");
    const pl = document.createElementNS("http://www.w3.org/2000/svg", "polyline");
    pl.setAttribute("fill", "none"); pl.setAttribute("stroke", "var(--accLine)"); pl.setAttribute("stroke-width", "2"); pl.setAttribute("points", pts);
    svg.append(pl); body.push(svg);
  }
  if (t.meters) {
    body.push(h("div", { class: "meters" }, t.meters.map((m) => h("div", { class: "meter" }, h("small", {}, m.label, h("b", {}, m.value)),
      m.bar != null ? h("div", { class: "bar" }, h("i", { style: { width: `${Math.max(0, Math.min(100, m.bar))}%` } })) : null))));
  }
  if (t.big) body.push(h("div", { class: "big" }, t.big));
  if (t.sub) body.push(h("div", { class: "sub" }, t.sub));
  const foot = [pill(t.pill), ...(t.actions || []).map(button)].filter(Boolean);
  return h("section", { class: "tile", "aria-label": t.title }, th, body, foot.length ? h("div", { class: "foot" }, foot) : null);
}

function overview() {
  const o = model.overview;
  const ev = o.events;
  return [
    head("Обзор", o.subtitle, chip(o.chip)),
    h("div", { class: "tiles" }, o.tiles.map(tile)),
    h("section", { class: "events", "aria-label": ev.title }, h("h2", {}, ev.title),
      ev.items.length ? ev.items.map((e) => h("div", { class: "ev" }, h("span", { class: "t" }, e.when), ic(e.icon),
        h("span", { class: "txt" }, h("b", {}, e.title), e.body ? h("span", {}, ` — ${e.body}`) : null), e.action ? h("span", { class: "end" }, button({ ...e.action, kind: "g" })) : null))
        : h("div", { class: "ev empty" }, ev.empty)),
  ];
}

function features() {
  const f = model.features;
  const q = query.trim().toLowerCase();
  const match = (c) => (!q || `${c.name} ${c.desc}`.toLowerCase().includes(q)) && (filter === "all" || (filter === "on") === c.on);
  const cats = f.categories.map((c) => ({ ...c, cards: c.cards.filter(match) })).filter((c) => c.cards.length);
  const seg = h("div", { class: "seg", role: "group", "aria-label": "Показать" },
    [["all", "Все"], ["on", "Включённые"], ["off", "Выключенные"]].map(([id, t]) => h("button", { type: "button", "aria-pressed": filter === id ? "true" : "false", on: { click: () => { filter = id; render(); } } }, t)));
  const input = h("input", { type: "search", placeholder: "Поиск функций", "aria-label": "Поиск функций", value: query,
    on: { input: (e) => { query = e.target.value; render(); document.querySelector(".fsearch input")?.focus(); } } });
  return [
    head("Функции", f.summary),
    h("div", { class: "toolbar" }, h("label", { class: "fsearch" }, ic("search"), input), seg),
    cats.length ? cats.map((c) => h("section", { class: "cat", "aria-label": c.title }, h("div", { class: "cathead" }, h("h2", {}, c.title), c.note ? h("span", { class: "count" }, c.note) : null),
      h("div", { class: "grid" }, c.cards.map((card) => h("div", { class: `card${card.on ? "" : " off"}` },
        h("div", { class: "top" }, h("span", { class: "ci" }, ic(card.icon)), h("span", { class: "name" }, card.name), card.isNew ? h("span", { class: "pill new" }, "новое") : null),
        h("div", { class: "desc" }, card.desc),
        h("div", { class: "foot" }, pill(card.pill), card.kbd ? h("span", { class: "kbd" }, card.kbd) : null, card.note ? h("span", { class: "small" }, card.note) : null,
          card.configure && card.on ? button({ act: "section", arg: card.configure, label: "Настроить", kind: "" }) : null, featureToggle(card)))))))
      : h("p", { class: "nothing" }, "Ничего не нашлось."),
  ];
}

function sessionBlock(s) {
  return h("section", { class: "block", "aria-label": "Сеанс сейчас" }, h("h2", {}, "Сеанс сейчас"),
    h("div", { class: "sess" }, h("div", { class: `scr${model.overview.tiles.find((t) => t.id === "session")?.on ? "" : " off"}` }, ic(s.icon || "mac")),
      h("div", {}, h("div", { class: "big" }, s.big), h("div", { class: "small" }, s.sub)), h("div", { class: "end" }, s.chips.map((c) => chip({ ...c, icon: false })))));
}

function checklistBlock(c) {
  return h("section", { class: "block", "aria-label": c.title }, h("h2", {}, c.title),
    c.items.length ? c.items.map((i) => h("div", { class: "chk" },
      h("div", { class: "row" }, h("span", { class: `st ${i.state}` }, ic(i.state === "ok" ? "check" : i.state === "warn" ? "warn" : "q")),
        h("div", {}, h("b", {}, i.title), i.detail ? h("span", { class: "d" }, ` — ${i.detail}`) : null),
        i.how ? h("span", { class: "end" }, h("button", { type: "button", class: "btn g sm", "aria-expanded": opened.has(i.id) ? "true" : "false",
          on: { click: () => { opened.has(i.id) ? opened.delete(i.id) : opened.add(i.id); render(); } } }, i.state === "warn" ? "Как исправить" : "Как")) : null),
      i.how && opened.has(i.id) ? h("div", { class: "how" }, i.how) : null))
      : h("div", { class: "chk" }, h("span", { class: "d" }, "Читаю настройки Windows…")),
    h("div", { class: "actions" }, button({ act: "refreshChecklist", label: "Проверить снова", kind: "g" })));
}

function updatesBlock(u, title = "Обновления MU Station") {
  return h("section", { class: "block", "aria-label": title }, h("h2", {}, title),
    h("div", { role: "radiogroup", "aria-label": "Когда ставить обновления" }, u.options.map((o) => h("button", { type: "button", class: "radio", role: "radio", "aria-checked": u.value === o.id ? "true" : "false",
      on: { click: () => act("setUpdateMode", o.id) } }, h("span", { class: "r" }), h("div", {}, h("b", {}, o.title), h("small", {}, o.sub))))),
    u.pending ? h("div", { class: "actions" }, h("span", { class: "small" }, `Скачана версия ${u.pending}.`), button({ act: "installUpdate", label: "Обновить сейчас", kind: "p" })) : null);
}

function server() {
  const s = model.server;
  const r = s.rules;
  return [
    head("Сервер и RDP", "Этот ПК работает без монитора, вы подключаетесь к нему по RDP"),
    sessionBlock(s.session),
    h("section", { class: "block", "aria-label": "Что делать в каждом сеансе" }, h("h2", {}, "Что делать в каждом сеансе"),
      r.off ? h("p", { class: "note" }, "«Правила под RDP» выключены в «Функциях» — «Зима» как настроена. Буфер через RDP с этого Mac остаётся: иначе дубли.") : null,
      h("table", { class: "rules" }, h("thead", {}, h("tr", {}, h("th", {}, "Функция"), h("th", {}, "RDP с этого Mac"), h("th", {}, "RDP отключён (никто не смотрит)"), h("th", {}, "Консоль / Moonlight"))),
        h("tbody", {}, r.rows.map((row) => h("tr", { class: row.dim ? "dim" : null }, h("td", {}, ic(row.icon), row.name), h("td", {}, cell(row.rdp, `${row.name} в RDP`)), h("td", {}, cell(row.away, `${row.name}: RDP отключён`)), h("td", {}, h("span", { class: "small" }, row.console))))))),
    h("div", { class: "two" }, updatesBlock(s.updates), checklistBlock(s.checklist)),
  ];
}

function link() {
  const l = model.sections.link;
  return [
    head("Связь с Mac", "MU Link: прямой канал с Mac через Tailscale", button({ act: "openPair", label: l.paired ? "Связать ещё Mac…" : "Связать с Mac…", kind: "p" })),
    h("section", { class: "block list", "aria-label": "Mac" }, h("h2", {}, "Mac"),
      l.macs.length ? l.macs.map((m) => h("div", { class: "item" }, h("span", { class: `pdot${m.online ? " on" : ""}` }), h("b", {}, m.name), h("span", { class: "end" }, m.line)))
        : h("div", { class: "item" }, h("span", { class: "small" }, "Mac ещё не связан. Нажмите «Связать с Mac…» и введите код на Mac.")),
      l.problem ? h("p", { class: "note" }, l.problem) : null),
    h("section", { class: "block rows", "aria-label": "Что работает" }, h("h2", {}, "Что работает"),
      l.toggles.map((t) => h("div", { class: "frow" }, h("span", { class: "l" }, t.name), h("span", { class: "d" }, t.on ? "включено" : "выключено"), h("span", { class: "end" }, featureToggle({ ...t, available: true }))))),
    l.notes.length ? h("ul", { class: "lines" }, l.notes.map((n) => h("li", {}, n))) : null,
  ];
}

function remote() {
  const r = model.sections.remote;
  return [
    head("Удалённые подключения", "AnyDesk, TeamViewer, RDP и VPN из вашей таблицы", h("span", { class: "kbd" }, r.hotkey)),
    h("section", { class: "block rows", "aria-label": "Список" }, h("h2", {}, "Список"),
      h("div", { class: "frow" }, h("span", { class: "l" }, "Файл"), h("span", { class: "d" }, r.hasFile ? r.fileName : "не выбран — выберите в окне списка"), h("span", { class: "end" }, button({ act: "openRemote", label: "Открыть список", kind: "" }))),
      h("div", { class: "frow" }, h("span", { class: "l" }, "Поиск"), h("span", { class: "d" }, r.hotkeyOk ? `${r.hotkey} — палитра поверх окон` : `${r.hotkey} занята другой программой — смените в окне списка`), h("span", { class: "end" }, button({ act: "openPalette", label: "Открыть поиск", kind: "" }))),
      r.counts ? h("div", { class: "frow" }, h("span", { class: "l" }, "В трее"), h("span", { class: "d" }, `избранное: ${r.counts.favorites}, недавние: ${r.counts.recents}`)) : null),
  ];
}

function broadcast() {
  const b = model.sections.broadcast;
  return [
    head("Трансляция", b.line, chip(b.live ? { kind: "ok", text: "в эфире" } : b.blocked ? { kind: "warn", text: "RDP отключён" } : null)),
    h("section", { class: "block", "aria-label": "Трансляция экрана" }, h("h2", {}, "Трансляция экрана"),
      h("p", { class: "note" }, "Трансляция и просмотр — в своём окне (страница ретранслятора): «Транслировать свой экран» по ID, «Смотреть» чужой эфир. Закрыли окно — MU Station остаётся в трее."),
      h("div", { class: "actions" }, button({ act: "openBroadcast", label: b.open ? "Показать окно трансляции" : "Открыть окно трансляции", kind: "p" }))),
  ];
}

function winter() {
  const w = model.sections.winter;
  return [
    head("Зима", w.line),
    h("section", { class: "block rows", "aria-label": "Зима" }, h("h2", {}, "Зима"),
      h("div", { class: "frow" }, h("span", { class: "l" }, "Под RDP"), h("span", { class: "d" }, "что делать, когда вы подключены по RDP"), h("span", { class: "end" }, select(w.rdp, "Зима под RDP"))),
      h("div", { class: "frow" }, h("span", { class: "l" }, "Снег, гирлянда, обои"), h("span", { class: "d" }, "атмосферы, мониторы, звери, звук"), h("span", { class: "end" }, button({ act: "openWinterSettings", label: "Настройки зимы…", kind: "" })))),
    w.lines.length ? h("ul", { class: "lines" }, w.lines.map((n) => h("li", {}, n))) : null,
  ];
}

function params() {
  const p = model.params;
  const themes = [["system", "Как в Windows"], ["light", "Светлая"], ["dark", "Тёмная"]];
  return [
    head("Параметры", model.app.subtitle),
    h("section", { class: "block rows", "aria-label": "Запуск" }, h("h2", {}, "Запуск"),
      h("div", { class: "frow" }, h("span", { class: "l" }, "Автозапуск"), h("span", { class: "d" }, p.autostart.blocked ? "включён здесь, но выключен в «Диспетчере задач → Автозагрузка» — включите там" : "при входе в Windows, без окна — MU Station в трее"),
        h("span", { class: "end" }, featureToggle({ id: "autostart", name: "Автозапуск", on: p.autostart.on, available: true })))),
    updatesBlock({ value: p.updates, options: model.server.updates.options, pending: model.server.updates.pending }, "Обновления"),
    h("section", { class: "block rows", "aria-label": "Вид" }, h("h2", {}, "Вид"),
      h("div", { class: "frow" }, h("span", { class: "l" }, "Тема окна"), h("div", { class: "seg", role: "group", "aria-label": "Тема окна" },
        themes.map(([id, t]) => h("button", { type: "button", "aria-pressed": p.theme === id ? "true" : "false", on: { click: () => act("setTheme", id) } }, t))))),
    h("section", { class: "block rows", "aria-label": "О программе" }, h("h2", {}, "О программе"),
      h("div", { class: "frow" }, logo("av"), h("span", { class: "d" }, p.about)),
      h("div", { class: "frow" }, h("span", { class: "l" }, "Журналы"), h("span", { class: "d" }, "mu-link.log и winter.log — шаги и числа, без содержимого"), h("span", { class: "end" }, button({ act: "openLogs", label: "Открыть папку", kind: "" }))),
      h("div", { class: "frow" }, h("span", { class: "l" }, "Выход"), h("span", { class: "d" }, "Mac потеряет связь, файлы и ссылки не дойдут, пока MU Station не запустится"), h("span", { class: "end" }, button({ act: "quit", label: "Выйти из MU Station…", kind: "" })))),
  ];
}

const PAGES = { overview, features, server, link, remote, broadcast, winter, params };

function applyTheme() {
  const t = model?.theme || "system";
  const dark = t === "dark" || (t !== "light" && matchMedia("(prefers-color-scheme: dark)").matches);
  document.documentElement.dataset.theme = dark ? "dark" : "light";
}

function render() {
  if (!model) return;
  applyTheme();
  // Раздел выключенной функции пропал из навигации — на «Обзор».
  if (["remote", "broadcast", "winter"].includes(section) && !model.nav.sections.some((s) => s.id === section)) section = "overview";
  const active = document.activeElement;
  const keep = active && active.tagName === "INPUT" ? { cls: active.closest("label")?.className, pos: active.selectionStart } : null;
  renderNav();
  $main.replaceChildren(...PAGES[section]().flat().filter(Boolean));
  document.title = section === "overview" ? "MU Station" : `MU Station · ${{ features: "Функции", server: "Сервер и RDP", link: "Связь с Mac", remote: "Удалённые подключения", broadcast: "Трансляция", winter: "Зима", params: "Параметры" }[section]}`;
  if (keep?.cls) { const i = document.querySelector(`.${keep.cls.split(" ")[0]} input`); if (i) { i.focus(); try { i.setSelectionRange(keep.pos, keep.pos); } catch (_) {} } }
}

window.station.onView((v) => { model = v; render(); });
window.station.onSection((s) => go(s));
matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => render());
window.station.get().then((v) => { model = v; render(); });
