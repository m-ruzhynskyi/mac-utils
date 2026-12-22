"use strict";
// Страница окна MU Station: рисует модель (ui/view.js) и шлёт имена действий в main. Тексты — только textContent;
// innerHTML — только значки из icons.js (константы). Раздел и поиск живут здесь, остальное — в main.

const $nav = document.getElementById("nav");
const $main = document.getElementById("main");
const $live = document.getElementById("live");
const SECTIONS = ["overview", "features", "server", "link", "files", "remote", "broadcast", "winter", "params"];
let model = null;
let section = SECTIONS.includes(new URLSearchParams(location.search).get("section")) ? new URLSearchParams(location.search).get("section") : "overview";
let pick = null; // вопрос первого запуска: "pc" | "mac" | "server"; null — как советует модель
let query = "";
let filter = "all"; // каталог: all | on | off
const opened = new Set(); // раскрытые «Как» в чек-листе

// Строки страницы — из модели (station.page.* на языке интерфейса, ui/view.js); {имя} подставляется здесь.
const S = (key, p) => String(model?.strings?.[key] ?? key).replace(/\{(\w+)\}/g, (m, k) => (p && p[k] != null ? String(p[k]) : m));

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
const featureToggle = (c) => toggle(c.on, c.name, (on) => act("feature", { id: c.id, on }).then(() => say(S("toggled", { name: c.name, state: S(on ? "on" : "off") }))), c.available === false);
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
  const search = h("input", { type: "search", placeholder: S("search"), "aria-label": S("searchFeatures"), value: query,
    on: { input: (e) => { query = e.target.value; if (query && section !== "features") section = "features"; render(); document.querySelector(".nsearch input")?.focus(); } } });
  $nav.replaceChildren(...[
    h("div", { class: "me" }, logo("av"), h("div", {}, h("b", {}, v.me.name), h("small", {}, v.me.sub))),
    h("label", { class: "nsearch" }, search, ic("search")),
    navItem("overview", S("overview"), "home"),
    navItem("features", S("features"), "grid", { tail: v.nav.featuresTail }),
    v.nav.server ? navItem("server", S("server"), "server", { dot: v.nav.serverDot }) : null,
    h("div", { class: "ngl" }, S("enabledGroup")),
    v.nav.sections.map((s) => navItem(s.id, s.title, s.icon, { tail: s.tail, dot: s.dot })),
    h("div", { class: "grow" }),
    navItem("params", S("params"), "gear"),
  ].flat().filter(Boolean));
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
    head(S("overview"), o.subtitle, chip(o.chip)),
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
  const seg = h("div", { class: "seg", role: "group", "aria-label": S("show") },
    [["all", S("all")], ["on", S("onlyOn")], ["off", S("onlyOff")]].map(([id, t]) => h("button", { type: "button", "aria-pressed": filter === id ? "true" : "false", on: { click: () => { filter = id; render(); } } }, t)));
  const input = h("input", { type: "search", placeholder: S("searchFeatures"), "aria-label": S("searchFeatures"), value: query,
    on: { input: (e) => { query = e.target.value; render(); document.querySelector(".fsearch input")?.focus(); } } });
  return [
    head(S("features"), f.summary),
    h("div", { class: "toolbar" }, h("label", { class: "fsearch" }, ic("search"), input), seg),
    cats.length ? cats.map((c) => h("section", { class: "cat", "aria-label": c.title }, h("div", { class: "cathead" }, h("h2", {}, c.title), c.note ? h("span", { class: "count" }, c.note) : null),
      h("div", { class: "grid" }, c.cards.map((card) => h("div", { class: `card${card.on ? "" : " off"}` },
        h("div", { class: "top" }, h("span", { class: "ci" }, ic(card.icon)), h("span", { class: "name" }, card.name), card.isNew ? h("span", { class: "pill new" }, S("new")) : null),
        h("div", { class: "desc" }, card.desc),
        h("div", { class: "foot" }, pill(card.pill), card.kbd ? h("span", { class: "kbd" }, card.kbd) : null, card.note ? h("span", { class: "small" }, card.note) : null,
          card.action ? button(card.action) : null,
          card.configure && card.on ? button({ act: "section", arg: card.configure, label: S("configure"), kind: "" }) : null, featureToggle(card)))))))
      : h("p", { class: "nothing" }, S("nothing")),
  ];
}

function sessionBlock(s) {
  return h("section", { class: "block", "aria-label": S("sessionNow") }, h("h2", {}, S("sessionNow")),
    h("div", { class: "sess" }, h("div", { class: `scr${model.overview.tiles.find((t) => t.id === "session")?.on ? "" : " off"}` }, ic(s.icon || "mac")),
      h("div", {}, h("div", { class: "big" }, s.big), h("div", { class: "small" }, s.sub)), h("div", { class: "end" }, s.chips.map((c) => chip({ ...c, icon: false })))));
}

function checklistBlock(c) {
  return h("section", { class: "block", "aria-label": c.title }, h("h2", {}, c.title),
    c.items.length ? c.items.map((i) => h("div", { class: "chk" },
      h("div", { class: "row" }, h("span", { class: `st ${i.state}` }, ic(i.state === "ok" ? "check" : i.state === "warn" ? "warn" : "q")),
        h("div", {}, h("b", {}, i.title), i.detail ? h("span", { class: "d" }, ` — ${i.detail}`) : null),
        i.how ? h("span", { class: "end" }, h("button", { type: "button", class: "btn g sm", "aria-expanded": opened.has(i.id) ? "true" : "false",
          on: { click: () => { opened.has(i.id) ? opened.delete(i.id) : opened.add(i.id); render(); } } }, i.state === "warn" ? S("howFix") : S("how"))) : null),
      i.how && opened.has(i.id) ? h("div", { class: "how" }, i.how) : null))
      : h("div", { class: "chk" }, h("span", { class: "d" }, S("reading"))),
    h("div", { class: "actions" }, button({ act: "refreshChecklist", label: S("recheck"), kind: "g" })));
}

function updatesBlock(u, title = S("updatesTitle")) {
  return h("section", { class: "block", "aria-label": title }, h("h2", {}, title),
    h("div", { role: "radiogroup", "aria-label": S("updatesWhen") }, u.options.map((o) => h("button", { type: "button", class: "radio", role: "radio", "aria-checked": u.value === o.id ? "true" : "false",
      on: { click: () => act("setUpdateMode", o.id) } }, h("span", { class: "r" }), h("div", {}, h("b", {}, o.title), h("small", {}, o.sub))))),
    u.pending ? h("div", { class: "actions" }, h("span", { class: "small" }, S("downloaded", { v: u.pending })), button({ act: "installUpdate", label: S("updateNow"), kind: "p" })) : null);
}

function server() {
  const s = model.server;
  const r = s.rules;
  return [
    head(S("server"), S("serverSub")),
    sessionBlock(s.session),
    h("section", { class: "block", "aria-label": S("rulesTitle") }, h("h2", {}, S("rulesTitle")),
      r.off ? h("p", { class: "note" }, S("rulesOff")) : null,
      h("table", { class: "rules" }, h("thead", {}, h("tr", {}, h("th", {}, S("colFeature")), h("th", {}, S("colRdp")), h("th", {}, S("colAway")), h("th", {}, S("colConsole")))),
        h("tbody", {}, r.rows.map((row) => h("tr", { class: row.dim ? "dim" : null }, h("td", {}, ic(row.icon), row.name), h("td", {}, cell(row.rdp, S("cellRdp", { name: row.name }))), h("td", {}, cell(row.away, S("cellAway", { name: row.name }))), h("td", {}, h("span", { class: "small" }, row.console))))))),
    h("div", { class: "two" }, updatesBlock(s.updates), checklistBlock(s.checklist)),
  ];
}

function link() {
  const l = model.sections.link;
  return [
    head(S("link"), S("linkSub"), button({ act: "openPair", label: l.paired ? S("pairMore") : S("pair"), kind: "p" })),
    h("section", { class: "block list", "aria-label": "Mac" }, h("h2", {}, "Mac"),
      l.macs.length ? l.macs.map((m) => h("div", { class: "item" }, h("span", { class: `pdot${m.online ? " on" : ""}` }), h("b", {}, m.name), h("span", { class: "end" }, m.line)))
        : h("div", { class: "item" }, h("span", { class: "small" }, S("notPaired"))),
      l.problem ? h("p", { class: "note" }, l.problem) : null),
    h("section", { class: "block rows", "aria-label": S("whatWorks") }, h("h2", {}, S("whatWorks")),
      l.toggles.map((t) => h("div", { class: "frow" }, h("span", { class: "l" }, t.name), h("span", { class: "d" }, t.on ? S("on") : S("off")), h("span", { class: "end" }, featureToggle({ ...t, available: true }))))),
    l.notes.length ? h("ul", { class: "lines" }, l.notes.map((n) => h("li", {}, n))) : null,
  ];
}

// «Файлы» (§7.2, §7.3): два выключателя, зона «Перетащите сюда» (пути берёт preload, проверяет и отправляет main), что идёт
// сейчас — с «Отменить», последние передачи из журнала.
let dragDepth = 0;
function files() {
  const f = model.sections.files;
  const drop = h("div", { class: `drop${f.drop.enabled ? "" : " off"}`, role: "region", "aria-label": S("filesDrop"), "aria-disabled": f.drop.enabled ? null : "true",
    on: {
      dragenter: (e) => { e.preventDefault(); if (f.drop.enabled) { dragDepth++; e.currentTarget.classList.add("over"); } },
      dragleave: (e) => { if (--dragDepth <= 0) { dragDepth = 0; e.currentTarget.classList.remove("over"); } },
      dragover: (e) => { e.preventDefault(); e.dataTransfer.dropEffect = f.drop.enabled ? "copy" : "none"; },
      drop: (e) => {
        e.preventDefault(); dragDepth = 0; e.currentTarget.classList.remove("over");
        if (!f.drop.enabled) return;
        const paths = window.station.pathsOf(e.dataTransfer.files);
        if (paths.length) act("sendFiles", paths).then((ok) => say(ok ? S("filesQueued") : f.drop.line));
      },
    } }, ic("upload", "i big"), h("b", {}, S("filesDrop")), h("small", {}, f.drop.line));
  const s = f.sending;
  return [
    head(S("files"), S("filesSub")),
    h("section", { class: "block rows", "aria-label": S("files") }, h("h2", {}, S("files")),
      f.toggles.map((t) => h("div", { class: "frow" }, h("span", { class: "l" }, t.name), h("span", { class: "d" }, t.sub), h("span", { class: "end" }, featureToggle({ ...t, available: true }))))),
    drop,
    s ? h("section", { class: "block", "aria-label": S("filesNow") }, h("h2", {}, S("filesNow")),
      h("div", { class: "frow" }, h("span", { class: "l" }, s.line), h("span", { class: "end" }, button(s.cancel))),
      s.waiting ? null : h("div", { class: "bar" }, h("i", { style: { width: `${s.pct}%` } }))) : null,
    h("section", { class: "events", "aria-label": S("filesRecent") }, h("h2", {}, S("filesRecent")),
      f.recent.length ? f.recent.map((e) => h("div", { class: "ev" }, h("span", { class: "t" }, e.when), ic(e.out ? "send" : "file"),
        h("span", { class: "txt" }, h("b", {}, e.title), e.body ? h("span", {}, ` — ${e.body}`) : null)))
        : h("div", { class: "ev empty" }, f.empty)),
  ];
}
// Файл, брошенный мимо зоны, не открывается в окне (Electron иначе показал бы его вместо страницы).
document.addEventListener("dragover", (e) => e.preventDefault());
document.addEventListener("drop", (e) => e.preventDefault());

function remote() {
  const r = model.sections.remote;
  return [
    head(S("remote"), S("remoteSub"), h("span", { class: "kbd" }, r.hotkey)),
    h("section", { class: "block rows", "aria-label": S("list") }, h("h2", {}, S("list")),
      h("div", { class: "frow" }, h("span", { class: "l" }, S("file")), h("span", { class: "d" }, r.hasFile ? r.fileName : S("noFile")), h("span", { class: "end" }, button({ act: "openRemote", label: S("openList"), kind: "" }))),
      h("div", { class: "frow" }, h("span", { class: "l" }, S("search")), h("span", { class: "d" }, S(r.hotkeyOk ? "hotkeyOk" : "hotkeyBusy", { hotkey: r.hotkey })), h("span", { class: "end" }, button({ act: "openPalette", label: S("openSearch"), kind: "" }))),
      r.counts ? h("div", { class: "frow" }, h("span", { class: "l" }, S("inTray")), h("span", { class: "d" }, S("trayCounts", { fav: r.counts.favorites, rec: r.counts.recents }))) : null),
  ];
}

function broadcast() {
  const b = model.sections.broadcast;
  return [
    head(S("broadcast"), b.line, chip(b.live ? { kind: "ok", text: S("live") } : b.blocked ? { kind: "warn", text: S("rdpOff") } : null)),
    h("section", { class: "block", "aria-label": S("broadcastScreen") }, h("h2", {}, S("broadcastScreen")),
      h("p", { class: "note" }, S("broadcastNote")),
      h("div", { class: "actions" }, button({ act: "openBroadcast", label: b.open ? S("broadcastShow") : S("broadcastOpen"), kind: "p" }))),
  ];
}

function winter() {
  const w = model.sections.winter;
  return [
    head(S("winter"), w.line),
    h("section", { class: "block rows", "aria-label": S("winter") }, h("h2", {}, S("winter")),
      w.rdp && h("div", { class: "frow" }, h("span", { class: "l" }, S("underRdp")), h("span", { class: "d" }, S("underRdpSub")), h("span", { class: "end" }, select(w.rdp, S("winterUnderRdp")))),
      h("div", { class: "frow" }, h("span", { class: "l" }, S("winterLook")), h("span", { class: "d" }, S("winterLookSub")), h("span", { class: "end" }, button({ act: "openWinterSettings", label: S("winterSettings"), kind: "" })))),
    w.lines.length ? h("ul", { class: "lines" }, w.lines.map((n) => h("li", {}, n))) : null,
  ];
}

function params() {
  const p = model.params;
  const themes = [["system", S("themeSystem")], ["light", S("themeLight")], ["dark", S("themeDark")]];
  return [
    head(S("params"), model.app.subtitle),
    h("section", { class: "block rows", "aria-label": S("thisPc") }, h("h2", {}, S("thisPc")),
      h("div", { class: "frow" }, h("span", { class: "l" }, S("serverMode")), h("span", { class: "d" }, S("serverModeSub")),
        h("span", { class: "end" }, featureToggle({ id: "serverMode", name: S("serverMode"), on: p.serverMode, available: true })))),
    h("section", { class: "block rows", "aria-label": S("startup") }, h("h2", {}, S("startup")),
      h("div", { class: "frow" }, h("span", { class: "l" }, S("autostart")), h("span", { class: "d" }, p.autostart.blocked ? S("autostartBlocked") : S("autostartSub")),
        h("span", { class: "end" }, featureToggle({ id: "autostart", name: S("autostart"), on: p.autostart.on, available: true })))),
    updatesBlock({ value: p.updates, options: model.server.updates.options, pending: model.server.updates.pending }, S("updates")),
    h("section", { class: "block rows", "aria-label": S("look") }, h("h2", {}, S("look")),
      // Язык — сразу, без перезапуска: модель приходит уже на новом языке (ui/index.js → setLang).
      h("div", { class: "frow" }, h("span", { class: "l" }, S("language")), h("span", { class: "d" }, S("languageSub")),
        h("span", { class: "end" }, select({ act: "setLang", value: p.lang, options: model.langs }, S("language")))),
      h("div", { class: "frow" }, h("span", { class: "l" }, S("theme")), h("div", { class: "seg", role: "group", "aria-label": S("theme") },
        themes.map(([id, t]) => h("button", { type: "button", "aria-pressed": p.theme === id ? "true" : "false", on: { click: () => act("setTheme", id) } }, t))))),
    h("section", { class: "block rows", "aria-label": S("about") }, h("h2", {}, S("about")),
      h("div", { class: "frow" }, logo("av"), h("span", { class: "d" }, p.about)),
      h("div", { class: "frow" }, h("span", { class: "l" }, S("logs")), h("span", { class: "d" }, S("logsSub")), h("span", { class: "end" }, button({ act: "openLogs", label: S("openFolder"), kind: "" }))),
      h("div", { class: "frow" }, h("span", { class: "l" }, S("quit")), h("span", { class: "d" }, S(p.link ? "quitSub" : "quitSubPc")), h("span", { class: "end" }, button({ act: "quit", label: S("quitButton"), kind: "" })))),
  ];
}

// Первый запуск новой установки: один вопрос вместо окна (ui/view.js first). Ответ — chooseSetup, дальше обычное окно.
function firstRun() {
  const cur = pick || model.first.suggest;
  const option = (id, iconName, title, sub, lines) => h("button", { type: "button", class: "pick", role: "radio", "data-focus": id, "aria-checked": cur === id ? "true" : "false",
    on: { click: () => { pick = id; render(); } } }, h("span", { class: `ti${cur === id ? " on" : ""}` }, ic(iconName)), h("b", {}, title), h("span", { class: "small" }, sub),
    lines.map((l) => h("span", { class: "li" }, l)));
  return [h("div", { class: "fr" }, logo("av"), h("h1", {}, S("firstTitle")), h("p", {}, S("firstSub")),
    h("div", { class: "picks", role: "radiogroup", "aria-label": S("firstTitle") },
      option("pc", "mac", S("firstPc"), S("firstPcSub"), [S("firstPc1"), S("firstPc2")]),
      option("mac", "link", S("firstMac"), S("firstMacSub"), [S("firstMac1"), S("firstMac2"), S("firstMac3")]),
      option("server", "server", S("firstServer"), S("firstServerSub"), [S("firstServer1"), S("firstServer2"), S("firstServer3")])),
    h("div", { class: "go" }, h("button", { type: "button", class: "btn p", "data-focus": "go", on: { click: () => act("chooseSetup", cur) } }, S("firstGo"))))];
}

const PAGES = { overview, features, server, link, files, remote, broadcast, winter, params };

function applyTheme() {
  const t = model?.theme || "system";
  const dark = t === "dark" || (t !== "light" && matchMedia("(prefers-color-scheme: dark)").matches);
  document.documentElement.dataset.theme = dark ? "dark" : "light";
}

function render() {
  if (!model) return;
  applyTheme();
  document.documentElement.lang = model.lang || "ru";
  document.body.classList.toggle("first", !!model.first);
  if (model.first) {
    const focus = document.activeElement?.dataset?.focus;
    $nav.replaceChildren();
    $main.replaceChildren(...firstRun());
    if (focus) document.querySelector(`[data-focus="${focus}"]`)?.focus();
    document.title = "MU Station";
    return;
  }
  if (section === "server" && !model.nav.server) section = "overview";
  // Раздел выключенной функции пропал из навигации — на «Обзор».
  if (["files", "remote", "broadcast", "winter"].includes(section) && !model.nav.sections.some((s) => s.id === section)) section = "overview";
  const active = document.activeElement;
  const keep = active && active.tagName === "INPUT" ? { cls: active.closest("label")?.className, pos: active.selectionStart } : null;
  renderNav();
  $main.replaceChildren(...PAGES[section]().flat().filter(Boolean));
  document.title = section === "overview" ? "MU Station" : `MU Station · ${S({ features: "features", server: "server", link: "link", files: "files", remote: "remote", broadcast: "broadcast", winter: "winter", params: "params" }[section])}`;
  if (keep?.cls) { const i = document.querySelector(`.${keep.cls.split(" ")[0]} input`); if (i) { i.focus(); try { i.setSelectionRange(keep.pos, keep.pos); } catch (_) {} } }
}

window.station.onView((v) => { model = v; render(); });
window.station.onSection((s) => go(s));
matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => render());
window.station.get().then((v) => { model = v; render(); });
