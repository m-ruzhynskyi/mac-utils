// Окно «Удалённые подключения» и палитра (Win+Shift+A по умолчанию). Данные приходят готовыми из основного процесса; всё, что из файла
// (названия, группы, заметки, метки, логины, «Доступ»), вставляется только как textContent. Вид строки и подробностей — по макету
// .audit/rc-tags-design (Main / Details), как на Mac.
"use strict";

const $ = (id) => document.getElementById(id);
const palette = location.hash === "#palette";
document.body.classList.toggle("palette", palette);

// Переводы (windows/i18n, область remote): словарь даёт preload; без него — ключи вместо текста, но окно работает. Язык сменился —
// окно перезагружается целиком (i18n.reloadOnChange), поэтому подписи ниже можно собирать один раз при загрузке.
const I18N = window.i18n || { lang: "ru", t: (key) => key };
const tr = (key, params) => I18N.t(key, params);
document.documentElement.lang = I18N.lang;
for (const e of document.querySelectorAll("[data-i18n]")) e.textContent = tr(e.dataset.i18n);
for (const e of document.querySelectorAll("[data-i18n-attr]")) {
  for (const pair of e.dataset.i18nAttr.split(";")) { const [attr, key] = pair.split(":").map((x) => x.trim()); if (attr && key) e.setAttribute(attr, tr(key)); }
}

const SVG = {
  monitor: '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M8 20h8M12 16v4"/>',
  key: '<circle cx="8" cy="15" r="4"/><path d="M11 12l9-9M17 6l3 3"/>',
  nokey: '<circle cx="8" cy="15" r="4"/><path d="m11 12 8-8M16 7l3 3M4 4l16 16"/>',
  star: '<path d="m12 3 2.7 5.6 6.1.9-4.4 4.3 1 6.1L12 17l-5.4 2.9 1-6.1L3.2 9.500l6.1-.9z"/>',
  folder: '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
  clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
  search: '<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>',
  shield: '<path d="M12 3l7 3v5c0 4.5-3 8-7 10-4-2-7-5.5-7-10V6z"/>',
  person: '<circle cx="12" cy="8" r="4"/><path d="M4 21c1.5-4 4.5-6 8-6s6.5 2 8 6"/>',
  note: '<path d="M5 4h14v12l-4 4H5z"/><path d="M15 20v-4h4"/>',
  info: '<circle cx="12" cy="12" r="9"/><path d="M12 11v6M12 7.5v.5"/>',
  back: '<path d="M15 5l-7 7 7 7"/>',
  eye: '<path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/>',
  eyeOff: '<path d="M2 12s3.5-7 10-7c2 0 3.8.7 5.2 1.6M22 12s-3.5 7-10 7c-2 0-3.8-.7-5.2-1.6M4 4l16 16"/>',
  copy: '<rect x="9" y="9" width="12" height="12" rx="2"/><path d="M5 15V5a2 2 0 0 1 2-2h10"/>',
  check: '<path d="M5 12l5 5 9-10"/>',
  phone: '<path d="M5 4h4l2 5-2.5 1.5a11 11 0 0 0 5 5L15 13l5 2v4a2 2 0 0 1-2 2A16 16 0 0 1 3 6a2 2 0 0 1 2-2z"/>',
};
function icon(name, cls) {
  const ns = "http://www.w3.org/2000/svg", svg = document.createElementNS(ns, "svg");
  svg.setAttribute("viewBox", "0 0 24 24"); svg.setAttribute("aria-hidden", "true");
  if (cls) svg.setAttribute("class", cls);
  svg.innerHTML = SVG[name];   // внутренняя разметка — только константы выше
  return svg;
}
function el(tag, cls, text) { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; }
function button(cls, text, onClick, label) {
  const b = el("button", cls, text); b.type = "button";
  if (label) { b.title = label; b.setAttribute("aria-label", label); }
  if (onClick) b.onclick = onClick;
  return b;
}

// mode: list | details | edit | settings. selectedTags — ключи выбранных меток (все сразу); detailsKey — запись в подробностях.
let view = null, filter = "all", selected = 0, rows = [], diagOpen = false, mode = "list";
let selectedTags = new Set(), tagsExpanded = false, detailsKey = null;

// Текст с подсветкой совпадений: marks = [{start,end}].
function marked(parent, text, marks) {
  let at = 0;
  for (const m of marks || []) {
    if (m.start > at) parent.append(text.slice(at, m.start));
    const mark = document.createElement("mark"); mark.textContent = text.slice(m.start, m.end); parent.append(mark);
    at = m.end;
  }
  if (at < text.length) parent.append(text.slice(at));
}

async function refresh() {
  view = await window.rc.view($("query").value, filter, [...selectedTags]);
  if (mode === "details") return renderDetails();
  if (mode === "list") render();
}

// Причины пропуска строк и названия полей — remote.skip.<код>, remote.field.<поле>.
const skipReason = (code) => tr(`remote.skip.${code}`);
const fieldTitle = (field) => tr(`remote.field.${field}`);
const PROGRAM_FILTERS = [["all", tr("remote.filter.all")], ["anyDesk", "AnyDesk"], ["teamViewer", "TeamViewer"], ["other", tr("remote.filter.other")]];

function emptyState(v) {
  const box = el("div", "empty");
  const code = v.error ? v.error.code : "noFile";
  const known = ["noFile", "unavailable", "locked", "type", "tooLarge", "noSheet", "missingColumns", "corrupt"].includes(code);
  const found = (v.error && v.error.found && v.error.found.length) ? v.error.found.join(", ") : "—";
  const title = known ? tr(`remote.empty.${code}.title`) : tr("remote.empty.none");
  const body = !known ? "" : code === "corrupt" ? (v.error && v.error.detail) || tr("remote.empty.corrupt.body")
    : tr(`remote.empty.${code}.body`, { list: found });
  box.append(el("h2", null, title), el("div", null, body));
  const actions = el("div"); actions.style.cssText = "margin-top:14px;display:flex;gap:8px;justify-content:center";
  const choose = el("button", "btn pri", tr("remote.tray.chooseFile")); choose.onclick = async () => { await window.rc.chooseFile(); refresh(); };
  actions.append(choose);
  if (!v.error || v.error.code === "noFile") {
    for (const kind of ["xlsx", "xml"]) { const t = el("button", "btn", tr("remote.tray.template", { ext: kind })); t.onclick = async () => { await window.rc.createTemplate(kind); refresh(); }; actions.append(t); }
  }
  box.append(actions);
  return box;
}

// Фильтр — только программа подключения: «Все / AnyDesk / TeamViewer», «Другое» (RDP, VPN и записи не через программу) — только
// если такие записи есть (или фильтр уже выбран). Значки VPN/RDP остаются в строке.
function visibleFilters(v) {
  return PROGRAM_FILTERS.filter(([id]) => id !== "other" || (v.counts[id] || 0) > 0 || filter === id);
}

function setFilter(id) { filter = id; selected = 0; refresh(); $("query").focus(); }

function renderChips(v) {
  const chips = $("chips"); chips.textContent = "";
  if (v.status !== "ready") return;
  for (const [id, title] of visibleFilters(v)) {
    const b = el("button", "chip" + (filter === id ? " sel" : "")); b.type = "button";
    if (id === "other") b.title = tr("remote.filter.otherHint");
    b.append(`${title} ${v.counts[id] ?? 0}`);
    b.setAttribute("aria-pressed", String(filter === id));
    b.onclick = () => setFilter(id);
    chips.append(b);
  }
}

// Метка: «Рег» — синяя, «Фито» — зелёная, остальные — серые; с точкой.
// large — размер строки «МЕТКИ» и подробностей; filterChip — кнопка фильтра (выбранная — с обводкой).
function labelChip(title, kind, { large = false, count = null, selectedChip = false, filterChip = false } = {}) {
  const chip = el(filterChip ? "button" : "span", `lab ${kind}` + (large ? " lg" : "") + (selectedChip ? " on" : ""));
  chip.append(el("i"), count == null ? title : `${title} ${count}`);
  if (filterChip) { chip.type = "button"; chip.setAttribute("aria-pressed", String(selectedChip)); }
  return chip;
}
// Значок «VPN» (оранжевый щит) или «RDP» (фиолетовый монитор).
function badge(kind, large = false) {
  const b = el(large ? "span" : "button", `bdg ${kind}` + (large ? " lg" : ""));
  b.append(icon(kind === "vpn" ? "shield" : "monitor"), kind === "vpn" ? "VPN" : "RDP");
  b.title = tr(kind === "vpn" ? "remote.badge.vpn" : "remote.badge.rdp");
  if (!large) b.type = "button";
  return b;
}

// Строка «МЕТКИ»: Рег, Фито, остальные по частоте; видны 4 (и выбранные), остальные — «ещё N». Можно выбрать несколько.
function renderTagRow(v) {
  const box = $("tagRow"); box.textContent = "";
  const tags = v.status === "ready" ? v.tags || [] : [];
  box.hidden = !tags.length;
  if (!tags.length) return;
  box.append(el("span", "cap", tr("remote.tags.caption")));
  const shown = tagsExpanded ? tags : [...tags.slice(0, 4), ...tags.slice(4).filter((t) => selectedTags.has(t.key))];
  for (const t of shown) {
    const chip = labelChip(t.title, t.kind, { large: true, count: t.count, selectedChip: selectedTags.has(t.key), filterChip: true });
    chip.onclick = () => { if (selectedTags.has(t.key)) selectedTags.delete(t.key); else selectedTags.add(t.key); selected = 0; refresh(); };
    box.append(chip);
  }
  const hidden = tags.length - shown.length;
  if (hidden > 0) { const more = button("lab more lg", tr("remote.tags.more", { n: hidden }), () => { tagsExpanded = true; renderTagRow(view); }); box.append(more); }
}

function render() {
  const v = view;
  $("hotkeyHint").textContent = v.hotkey;
  renderChips(v);
  renderTagRow(v);
  const hint = $("layoutHint");
  hint.hidden = !v.hint;
  if (v.hint) { hint.textContent = ""; hint.append(`${v.hint.typed} → `, Object.assign(el("b"), { textContent: v.hint.converted })); }
  // Плашка в одну строку: программы нет на компьютере (ни в Program Files, ни портативной в «Загрузках»/на Рабочем столе, ни по
  // реестру). «Указать …exe…» — свой путь (programPaths): плашка уходит, записи не приглушены.
  const banner = $("banner"); banner.textContent = "";
  for (const p of ["anyDesk", "teamViewer"]) {
    if (!v.installed[p] && (v.counts[p] || 0) > 0) {
      const b = el("div", "banner warning slim");
      const text = el("div", "tx", tr("remote.banner.missing", { program: v.titles[p] })); text.title = tr("remote.banner.missingHint", { program: v.titles[p] });
      const pick = el("button", "btn c", tr("remote.banner.pick", { program: v.titles[p] })); pick.onclick = async () => { if ((await window.rc.pickProgram(p))?.ok) refresh(); };
      const get = el("button", "btn c", tr("remote.common.download")); get.onclick = () => window.rc.edit("download", p);
      b.append(text, pick, get); banner.append(b);
    }
  }
  const list = $("list"); list.textContent = "";
  rows = [];
  if (v.status !== "ready") { list.append(emptyState(v)); }
  else if (!v.sections.some((s) => s.records.length)) {
    const box = el("div", "empty"); box.append(el("h2", null, tr(v.query || selectedTags.size ? "remote.list.notFound" : "remote.list.empty")),
      el("div", null, tr(v.query || selectedTags.size ? "remote.list.notFoundHint" : "remote.list.emptyHint")));
    list.append(box);
  } else {
    for (const s of v.sections) {
      if (!s.records.length) continue;
      const head = el("div", "sec");
      head.append(icon(s.kind === "favorites" ? "star" : s.kind === "recents" ? "clock" : s.kind === "results" ? "search" : "folder"));
      head.append(document.createTextNode(["favorites", "recents", "results", "ungrouped"].includes(s.kind) ? tr(`remote.section.${s.kind}`) : s.title), el("span", null, String(s.records.length)));
      const card = el("div", "card");
      list.append(head, card);
      for (const r of s.records) {
        const index = rows.length; rows.push(r);
        card.append(rowElement(r, index, s.kind));
      }
    }
    selected = Math.min(selected, rows.length - 1);
    highlight();
    fitAllLabels();
  }
  renderSummary();
  $("addBtn").hidden = palette || !(v.status === "ready" && v.canEdit);
}

const KIND = { anyDesk: ["ad", "AD"], teamViewer: ["tv", "TV"], rdp: ["rdp", "RDP"], vpn: ["vpn", "VPN"], other: ["oth", tr("remote.filter.other")] };

// Строка (макет Main): название и значки VPN/RDP; ID (никогда не переносится) и логин учётки; метки одной строкой; заметка;
// справа — программа, «i» (подробности) и ключ.
function rowElement(r, index, kind) {
  const row = el("div", "row" + (r.dim ? " dim" : "")); row.dataset.index = index; row.setAttribute("role", "option");
  const tile = el("div", "tile"); tile.append(icon("monitor"));
  const text = el("div", "t");
  const l1 = el("div", "l1"); const name = el("span", "nm"); marked(name, r.name, r.nameMarks); l1.append(name);
  for (const b of [r.needsVPN && "vpn", r.usesRDP && "rdp"].filter(Boolean)) {
    const chip = badge(b); chip.onclick = (e) => { e.stopPropagation(); openDetails(r.key); }; l1.append(chip);
  }
  const l2 = el("div", "l2");
  const id = el("span", "rid" + (r.id ? "" : " none"));
  if (r.id) marked(id, r.id, r.idMarks); else id.textContent = tr("remote.row.noId");
  l2.append(id);
  if (r.account) {
    const login = el("span", "login"); login.title = tr("remote.row.account"); login.append(icon("person"));
    const t = el("span", "tx"); marked(t, r.account, r.accountMarks); login.append(t); l2.append(login);
  } else if (r.group && ["favorites", "recents", "results"].includes(kind)) {
    // Группа видна в заголовке секции; в «Избранном», «Недавних» и результатах — рядом с ID (ужимается она, а не ID).
    l2.append(el("span", "grp", `· ${r.group}`));
  }
  text.append(l1, l2);
  if (r.labels.length) { const labels = el("div", "labels"); labels.labels = r.labels; text.append(labels); }
  if (r.noteLine) {
    const note = el("div", "note"); note.title = r.note; note.append(icon("note"));
    const t = el("span", "tx"); marked(t, r.noteLine, r.noteMarks); note.append(t); text.append(note);
  }
  const side = el("div", "side");
  const [cls, short] = KIND[r.method || r.program] || KIND.anyDesk;
  const prov = el("span", `prov ${cls}` + (r.dim ? " dim" : "")); prov.append(el("i"), document.createTextNode(short)); prov.title = r.dim ? tr("remote.row.notInstalled", { program: r.programTitle }) : r.programTitle;
  const btns = el("div", "btns");
  const info = button("ib", null, (e) => { e.stopPropagation(); openDetails(r.key); }, tr("remote.common.details")); info.append(icon("info"));
  const pw = el("span", "ib pw" + (r.hasPassword ? " on" : "")); pw.append(icon(r.hasPassword ? "key" : "nokey"));
  pw.title = tr(r.hasPassword ? "remote.row.hasPassword" : "remote.row.noPassword"); pw.setAttribute("aria-label", tr(r.hasPassword ? "remote.row.hasPasswordShort" : "remote.row.noPasswordShort"));
  btns.append(info, pw);
  side.append(prov, btns);
  row.append(tile, text, side);
  row.onclick = () => { selected = index; highlight(); };
  row.ondblclick = () => activate(r, false);
  row.oncontextmenu = (e) => { e.preventDefault(); selected = index; highlight(); window.rc.rowMenu(r.key); };
  return row;
}

// Метки одной строкой: сколько влезло (не больше 6) + «+N», в подсказке — остальные. Сначала все чипы в строке, затем одно
// измерение ширин на весь список и одна запись — без перекладки на каждую строку.
function fitAllLabels() {
  const boxes = [...document.querySelectorAll(".row .labels")];
  for (const box of boxes) {
    box.textContent = "";
    for (const l of box.labels.slice(0, 6)) box.append(labelChip(l.title, l.kind));
    box.append(el("span", "lab more", `+${box.labels.length}`));
  }
  const measured = boxes.map((box) => ({ box, width: box.clientWidth, chips: [...box.children].map((c) => c.offsetWidth) }));
  for (const { box, width, chips } of measured) {
    const labels = box.labels, more = chips.pop(), gap = 5;
    let k = Math.min(labels.length, 6);
    const fits = (n) => chips.slice(0, n).reduce((sum, w) => sum + w, 0) + Math.max(0, n - 1) * gap + (n < labels.length ? (n ? gap : 0) + more : 0) <= width;
    while (k > 0 && !fits(k)) k--;
    while (box.children.length > k) box.lastChild.remove();
    if (k < labels.length) {
      const rest = el("span", "lab more", `+${labels.length - k}`);
      rest.title = labels.slice(k).map((l) => l.title).join(", ");
      box.append(rest);
    }
  }
}
let resizeTimer = null;
window.addEventListener("resize", () => { clearTimeout(resizeTimer); resizeTimer = setTimeout(() => { if (mode === "list") fitAllLabels(); }, 80); });

function highlight() {
  document.querySelectorAll(".row").forEach((r) => r.classList.toggle("sel", Number(r.dataset.index) === selected));
  document.querySelector(".row.sel")?.scrollIntoView({ block: "nearest" });
}

// Строка «Загружено N · пропущено …» с диагностикой — только в окне списка; в палитре внизу лишь «Обновить».
function renderSummary() {
  const v = view, s = $("summary"), box = $("diagBox");
  box.textContent = "";
  if (palette) { s.textContent = ""; return; }
  if (v.status !== "ready" || !v.diagnostics) { s.textContent = ""; return; }
  const d = v.diagnostics;
  const extra = (d.vpn ? ` · VPN ${d.vpn}` : "") + (d.rdp ? ` · RDP ${d.rdp}` : "");
  s.textContent = d.clean ? tr("remote.summary.loaded", { n: d.loaded }) + extra
    : `${tr("remote.summary.problems", { n: d.loaded, skipped: d.skippedCount, duplicates: d.duplicateCount })} ${diagOpen ? "⌄" : "›"}`;
  s.onclick = s.onkeydown = (e) => { if (e.type === "keydown" && e.key !== "Enter") return; if (d.clean) return; diagOpen = !diagOpen; renderSummary(); };
  if (!diagOpen || d.clean) return;
  const panel = el("div", "diag");
  const section = (title, items) => { if (!items.length) return; panel.append(el("h4", null, title)); const ul = el("ul"); for (const t of items) ul.append(el("li", null, t)); panel.append(ul); };
  section(tr("remote.diag.columns"), d.columns.map((c) => `${c.letter ? c.letter + " · " : ""}${c.title} → ${fieldTitle(c.field)}`));
  section(tr("remote.diag.skipped"), d.skipped.map((x) => `${tr("remote.diag.row", { n: x.row })}: ${skipReason(x.reason)}${x.value ? ` («${x.value}»)` : ""}`));
  section(tr("remote.diag.duplicates"), d.duplicates.map((g) => `${tr("remote.diag.rows", { list: g.rows.join(", ") })}: ${g.names.join(" / ")}`));
  section(tr("remote.diag.unrecognized"), d.unrecognizedColumns);
  section(tr("remote.diag.lossy"), d.lossyIDRows.map((n) => tr("remote.diag.row", { n })));
  section(tr("remote.diag.ambiguous"), d.ambiguousProgramRows.map((n) => tr("remote.diag.row", { n })));
  box.append(panel);
}

// Enter / двойной щелчок: AnyDesk/TeamViewer — подключиться; RDP с адресом — mstsc; VPN, «Другое», RDP без адреса — подробности.
async function activate(record, noPassword) {
  if (!record) return;
  if (record.method && !record.rdpHost) return openDetails(record.key);
  if (palette) window.rc.closePalette();
  const result = await window.rc.connect(record.key, noPassword);
  if (result && result.error === "details") openDetails(record.key);
}

function move(delta) {
  if (!rows.length) return;
  selected = (selected + delta + rows.length) % rows.length;
  highlight();
}

$("query").addEventListener("input", () => { selected = 0; refresh(); });
document.addEventListener("keydown", (e) => {
  if (mode === "settings" || mode === "edit") return;
  if (mode === "details") {
    if (e.key === "Escape") { e.preventDefault(); closeDetails(); }
    else if (e.key === "Enter" && !e.target.closest?.("button")) {
      const r = currentDetails, rdp = currentCard && currentCard.card && currentCard.card.rdp;
      if (r && rdp && rdp.canOpen) { e.preventDefault(); openRDPFromDetails(r, rdp.fromAccess); }
    }
    return;
  }
  if (e.key === "ArrowDown") { e.preventDefault(); move(1); }
  else if (e.key === "ArrowUp") { e.preventDefault(); move(-1); }
  else if (e.key === "Enter") { e.preventDefault(); activate(rows[selected], e.ctrlKey || e.metaKey); }
  else if (e.key === "Tab") {
    e.preventDefault();
    const order = visibleFilters(view).map(([id]) => id);
    filter = order[(order.indexOf(filter) + (e.shiftKey ? order.length - 1 : 1)) % order.length]; selected = 0; refresh();
  }
  else if ((e.key === "f" || e.key === "F") && e.ctrlKey) { e.preventDefault(); if (rows[selected]) window.rc.toggleFavorite(rows[selected].key); }
  else if ((e.key === "i" || e.key === "I") && e.ctrlKey) { e.preventDefault(); if (rows[selected]) openDetails(rows[selected].key); }
  else if (e.key === "Escape") { if (palette) window.rc.closePalette(); else if ($("query").value) { $("query").value = ""; refresh(); } }
});
$("addBtn").hidden = true;
$("addBtn").onclick = () => openEditor(null);
$("openFile").onclick = () => window.rc.openFile();
$("folderBtn").append(icon("folder"));
$("folderBtn").onclick = () => window.rc.showFolder();
$("reload").onclick = () => window.rc.reload();
$("settingsBtn").onclick = () => openSettings();

// ---- подробности записи (макеты Details и Accounts): экран вместо списка ----
// Пароли и ключи в карточку не приходят: только «••••••••»; 👁 — значение на 10 с, ⧉ — копия (оба — запросом к основному процессу,
// файл читается заново). «Доступ · как в файле» — по «Показать», пароли под маской. Шаги, учётки и контакты — из файла при
// открытии экрана; всё это живёт, только пока открыт этот экран: при уходе с экрана (и при перечитывании файла) убирается.
let currentDetails = null, currentCard = null;

async function openDetails(key) {
  detailsKey = key;
  mode = "details";
  $("page").hidden = true;
  await renderDetails();
}

function closeDetails() {
  forgetSecrets();
  detailsKey = null; currentDetails = null; currentCard = null;
  $("detailsBox")?.remove();   // вместе с ним — показанный «Доступ»
  $("page").hidden = false;
  mode = "list";
  refresh().then(() => $("query").focus());
}

function openRDPFromDetails(r, fromAccess = false) {
  if (palette) window.rc.closePalette();
  window.rc.openRDP(r.key, fromAccess);
}

async function renderDetails() {
  const key = detailsKey;
  const [r, info] = key ? await Promise.all([window.rc.details(key), window.rc.cardInfo(key)]) : [null, null];
  if (mode !== "details" || key !== detailsKey) return;
  if (!r) return closeDetails();   // записи больше нет в файле
  forgetSecrets();
  currentDetails = r; currentCard = info && info.ok ? info : null;
  const card = currentCard ? currentCard.card : { vpn: null, rdp: null, accounts: [] };
  const contacts = currentCard ? currentCard.contacts : [];
  $("detailsBox")?.remove();
  const box = el("div", "details"); box.id = "detailsBox"; box.setAttribute("role", "region"); box.setAttribute("aria-label", tr("remote.details.label", { name: r.name }));
  document.body.append(box);

  const head = el("div", "dhead");
  const back = button("btn round", null, closeDetails, tr("remote.details.back")); back.append(icon("back"));
  const titles = el("div", "dtitles");
  const parts = [];
  if (r.group) parts.push(tr("remote.details.group", { group: r.group }));
  parts.push(card.vpn && card.rdp ? tr("remote.details.vpnThenRdp") : r.methodTitle || r.programTitle);
  if (!r.method && r.id) parts.push(r.id);
  titles.append(el("h2", null, r.name), el("span", null, parts.join(" · ")));
  head.append(back, titles);
  box.append(head);

  const scroll = el("div", "dscroll"); box.append(scroll);
  if (r.labels.length || r.needsVPN || r.usesRDP) {
    const tags = el("div", "dtags");
    for (const l of r.labels) tags.append(labelChip(l.title, l.kind, { large: true }));
    if (r.needsVPN) tags.append(badge("vpn", true));
    if (r.usesRDP) tags.append(badge("rdp", true));
    scroll.append(tags);
  }
  if (card.vpn || card.rdp) scroll.append(stepsCard(r, card));
  if (card.accounts.length) scroll.append(accountsCard(r, card.accounts));
  if (!r.method && r.hasPassword) scroll.append(connectionPasswordCard(r));
  if (r.note) {
    const c = el("div", "dcard"); c.append(el("div", "dlbl", tr("remote.details.note")), el("div", "dnote", r.note)); scroll.append(c);
  }
  if (r.accessLines > 0) scroll.append(accessCard(r));
  if (contacts.length) scroll.append(contactsCard(contacts));
}

// ---- пароли и ключи в карточке: «••••••••», 👁 — на 10 с (сам скрывается), ⧉ — скопировать (буфер очистится через 30 с) ----
// Значение приходит из основного процесса по 👁 (файл читается заново) и живёт только в узле строки, пока показано.
const REVEAL_MS = 10_000, COPIED_MS = 30_000;
let secretRows = new Map(), secretTimer = null;

function forgetSecrets() {
  for (const row of secretRows.values()) row.hide();
  secretRows = new Map();
  clearInterval(secretTimer); secretTimer = null;
}
function tickSecrets() {
  const now = Date.now();
  for (const row of secretRows.values()) row.tick(now);
  if (![...secretRows.values()].some((row) => row.busy())) { clearInterval(secretTimer); secretTimer = null; }
}
function startTick() { if (!secretTimer) secretTimer = setInterval(tickSecrets, 500); }

// Секрет: id — "password" (пароль программы) или id карточки (vpn.key, vpn.password, rdp.password, account.<хэш>.<n>); what — для подписей
// кнопок. Возвращает { value, buttons, caption } — части, которые строка раскладывает сама.
function secretParts(r, id, what) {
  const value = el("span", "dots", "••••••••");
  const caption = el("small", "scap");
  let until = 0, copiedUntil = 0;
  const eye = button("ib", null, null, tr("remote.secret.show", { what })); eye.append(icon("eye"));
  const copy = button("ib", null, null, tr("remote.secret.copy", { what })); copy.append(icon("copy"));
  const row = {
    hide() { until = 0; value.className = "dots"; value.textContent = "••••••••"; eye.classList.remove("on"); eye.textContent = ""; eye.append(icon("eye")); eye.title = tr("remote.secret.show", { what }); eye.setAttribute("aria-label", eye.title); },
    tick(now) {
      if (until && now >= until) row.hide();
      if (copiedUntil && now >= copiedUntil) { copiedUntil = 0; copy.textContent = ""; copy.append(icon("copy")); copy.classList.remove("ok"); }
      caption.className = "scap" + (until ? " shown" : copiedUntil ? " copied" : "");
      caption.textContent = until ? tr("remote.secret.shown", { n: Math.max(1, Math.ceil((until - now) / 1000)) }) : copiedUntil ? tr("remote.secret.copied") : "";
    },
    busy() { return !!until || !!copiedUntil; },
  };
  eye.onclick = async () => {
    if (until) { row.hide(); row.tick(Date.now()); return; }
    const res = await window.rc.revealSecret(r.key, id);
    if (!res || !res.ok || currentDetails !== r || !value.isConnected) return;
    until = Date.now() + REVEAL_MS;
    value.className = "sval"; value.textContent = res.value;
    eye.classList.add("on"); eye.textContent = ""; eye.append(icon("eyeOff")); eye.title = tr("remote.secret.hide", { what }); eye.setAttribute("aria-label", eye.title);
    row.tick(Date.now()); startTick();
  };
  copy.onclick = async () => {
    const res = await window.rc.copySecret(r.key, id, true);
    if (!res || !res.ok || !copy.isConnected) return;
    copiedUntil = Date.now() + COPIED_MS;
    copy.textContent = ""; copy.append(icon("check")); copy.classList.add("ok");
    row.tick(Date.now()); startTick();
  };
  secretRows.set(id, row);
  const buttons = el("span", "ibs"); buttons.append(eye, copy);
  return { value, buttons, caption };
}

// Строка «название — значение» с ⧉ (не секрет: обычной копией).
function plainRow(title, value, { mono = false, secondary = false, copyLabel } = {}) {
  const line = el("div", "kv"); line.append(el("span", "k", title));
  const v = el("span", "v" + (mono ? " mono" : "") + (secondary ? " sec" : ""), value); line.append(v);
  const copy = button("ib", null, () => window.rc.copyText(value), copyLabel); copy.append(icon("copy"));
  line.append(copy);
  return line;
}
function secretRow(r, title, id, what) {
  const wrap = el("div", "kvs");
  const line = el("div", "kv"); line.append(el("span", "k", title));
  const p = secretParts(r, id, what);
  p.value.classList.add("v"); line.append(p.value, p.buttons);
  p.caption.classList.add("indent");
  wrap.append(line, p.caption);
  return wrap;
}

// ---- «Как подключиться»: шаги из блоков «Доступа» (макет Details) ----
function stepsCard(r, card) {
  const c = el("div", "dcard howto");
  const n = (card.vpn ? 1 : 0) + (card.rdp ? 1 : 0);
  c.append(el("div", "dlbl", tr("remote.steps.title", { n })));
  const step = (num, kind, title) => {
    const s = el("div", "step"); const badgeEl = el("span", `num ${kind}`, String(num)); badgeEl.setAttribute("aria-label", tr("remote.steps.step", { n: num }));
    const body = el("div", "sbody"); body.append(el("b", "stitle", title));
    s.append(badgeEl, body); c.append(s); return body;
  };
  if (card.vpn) {
    const v = card.vpn;
    const body = step(1, "vpn", v.kind ? tr("remote.steps.vpnKind", { kind: v.kind }) : tr("remote.steps.vpn"));
    const empty = !v.kind && !v.server && !v.backupServer && !v.hasKey && !v.login && !v.hasPassword && !v.note;
    if (empty) body.append(el("small", "muted", tr("remote.steps.vpnEmpty")));
    if (v.server) body.append(plainRow(tr("remote.steps.server"), v.server, { mono: true, copyLabel: tr("remote.steps.copyServer") }));
    if (v.backupServer) body.append(plainRow(tr("remote.steps.backup"), v.backupServer, { mono: true, secondary: true, copyLabel: tr("remote.steps.copyBackup") }));
    if (v.hasKey) body.append(secretRow(r, tr("remote.steps.key"), "vpn.key", tr("remote.what.key")));
    if (v.login) body.append(plainRow(tr("remote.common.login"), v.login, { copyLabel: tr("remote.steps.copyVpnLogin") }));
    if (v.hasPassword) body.append(secretRow(r, tr("remote.common.password"), "vpn.password", tr("remote.what.vpnPassword")));
    if (v.note) body.append(el("div", "from", tr("remote.steps.fromFile", { note: v.note })));
  }
  if (card.vpn && card.rdp) c.append(el("div", "ssep"));
  if (card.rdp) {
    const d = card.rdp;
    const body = step(card.vpn ? 2 : 1, "rdp", tr("remote.steps.rdp"));
    if (d.address) body.append(plainRow(tr("remote.steps.address"), d.address, { mono: true, copyLabel: tr("remote.steps.copyRdpAddress") }));
    else body.append(el("small", "muted", tr("remote.steps.noAddress")));
    if (d.login) body.append(plainRow(tr("remote.common.login"), d.login, { copyLabel: tr("remote.steps.copyRdpLogin") }));
    if (d.hasPassword) body.append(secretRow(r, tr("remote.common.password"), "rdp.password", tr("remote.what.rdpPassword")));
    if (d.useAccountsBelow) body.append(el("small", "muted", tr("remote.steps.useAccounts")));
    if (d.canOpen) {
      const acts = el("div", "dacts");
      const open = button("btn c pri", tr("remote.steps.openMstsc"), () => openRDPFromDetails(r, d.fromAccess)); open.title = tr("remote.steps.openMstscHint");
      acts.append(open);
      if (card.vpn) acts.append(el("small", "muted", tr("remote.steps.afterStep1")));
      body.append(acts);
    }
  }
  return c;
}

// ---- «Учётные записи · N» (макеты Details и Accounts) ----
const KIND_TITLES = { windows: "Windows", server: "Server", router: tr("remote.accounts.router"), vpn: "VPN" };
const kindHint = (kind) => tr(`remote.accounts.hint.${kind}`);
function accountsCard(r, accounts) {
  const c = el("div", "dcard");
  c.append(el("div", "dlbl", tr("remote.accounts.title", { n: accounts.length })));
  // Несколько пар одного вида (RDP-сервер с тремя входами) — нумерованным списком.
  const numbered = accounts.length > 1 && new Set(accounts.map((a) => a.kind)).size === 1 && accounts.every((a) => a.source === "access");
  if (numbered) c.append(el("small", "muted", tr("remote.accounts.numbered")));
  accounts.forEach((a, i) => {
    if (i) c.append(el("div", "hsep"));
    if (numbered) {
      const wrap = el("div", "kvs"), line = el("div", "acc");
      line.append(el("span", "n", String(i + 1)));
      if (a.login) { const l = button("login", a.login, () => window.rc.copyText(a.login), tr("remote.accounts.copyLogin", { login: a.login })); line.append(l); }
      else line.append(el("span", "login none", tr("remote.accounts.none")));
      if (a.hasPassword) { const p = secretParts(r, a.id, tr("remote.what.passwordN", { n: i + 1 })); line.append(p.value, p.buttons); p.caption.classList.add("indent-n"); wrap.append(line, p.caption); }
      else wrap.append(line);
      c.append(wrap);
      return;
    }
    const tagLine = el("div", "akind"); tagLine.append(el("span", "atag", KIND_TITLES[a.kind]), el("small", "muted", kindHint(a.kind)));
    c.append(tagLine);
    if (a.login) c.append(plainRow(tr("remote.common.login"), a.login, { copyLabel: tr("remote.accounts.copyLogin", { login: KIND_TITLES[a.kind] }) }));
    else { const line = el("div", "kv"); line.append(el("span", "k", tr("remote.common.login")), el("span", "v none", tr("remote.accounts.none"))); c.append(line); }
    if (a.hasPassword) c.append(secretRow(r, tr("remote.common.password"), a.id, tr("remote.what.passwordOf", { kind: KIND_TITLES[a.kind] })));
  });
  if (numbered) c.append(el("small", "muted", tr("remote.accounts.help")));
  return c;
}

// ---- «Пароль подключения · AnyDesk/TeamViewer»: ID и пароль программы ----
function connectionPasswordCard(r) {
  const c = el("div", "dcard");
  c.append(el("div", "dlbl", tr("remote.connPassword.title", { program: String(r.programTitle).toUpperCase() })));
  const line = el("div", "kv");
  line.append(el("span", "v mono id", r.id));
  const p = secretParts(r, "password", tr("remote.what.passwordOf", { kind: r.programTitle }));
  line.append(p.value, p.buttons);
  c.append(line, p.caption);
  return c;
}

// ---- «Доступ · как в файле»: свёрнуто; «Показать» — текст из файла под маской (её ставит основной процесс: пароли, пары и слова
// без меток), на 10 с — потом скрывается сам, как остальные секреты ----
function accessCard(r) {
  const c = el("div", "dcard access");
  const h = el("div", "arow");
  const caption = el("div", "atitles");
  const note = el("small", "muted", tr("remote.access.note", { n: r.accessLines }));
  caption.append(el("div", "dlbl", tr("remote.access.title")), note);
  const toggle = button("btn c", tr("remote.access.show"));
  const left = el("small", "scap shown");
  h.append(caption, toggle);
  c.append(h, left);
  let pane = null, until = 0;
  const hide = () => { pane?.remove(); pane = null; until = 0; toggle.textContent = tr("remote.access.show"); left.textContent = ""; };
  // Свой «ряд» среди секретов карточки: тот же таймер, то же забывание при уходе с подробностей.
  secretRows.set("access", {
    hide,
    tick(now) { if (until && now >= until) hide(); left.textContent = until ? tr("remote.secret.shown", { n: Math.max(1, Math.ceil((until - now) / 1000)) }) : ""; },
    busy() { return !!until; },
  });
  toggle.onclick = async () => {
    if (pane) { hide(); return; }
    const res = await window.rc.revealAccess(r.key);
    if (!res || !res.ok || currentDetails !== r || !c.isConnected) { if (c.isConnected) note.textContent = tr("remote.common.readFailed"); return; }
    // Переносы и пустые строки между блоками — как в файле (моноширинный, white-space: pre-wrap).
    pane = el("pre", "atext", res.text);
    c.append(pane);
    toggle.textContent = tr("remote.access.hide");
    until = Date.now() + REVEAL_MS;
    secretRows.get("access").tick(Date.now()); startTick();
  };
  return c;
}

// ---- «Контакты» — в самом низу: имя или должность, телефон-кнопка (звонок через UniTalk) и ⧉ ----
function contactsCard(contacts) {
  const c = el("div", "dcard");
  c.append(el("div", "dlbl", tr("remote.contacts.title")));
  contacts.forEach((contact, i) => {
    if (i) c.append(el("div", "hsep"));
    const line = el("div", "contact"), who = el("div", "who");
    if (contact.title) who.append(el("b", null, contact.title));
    if (contact.detail) who.append(el("small", "muted", contact.detail));
    if (!contact.phones.length) who.append(el("small", "muted", tr("remote.contacts.noPhone")));
    line.append(who);
    if (contact.phones.length) {
      const phones = el("div", "phones");
      for (const phone of contact.phones) {
        const row = el("div", "phone");
        const callBtn = button("callbtn", null, () => window.rc.call(phone), tr("remote.contacts.call", { phone })); callBtn.append(icon("phone"), phone);
        const copy = button("ib", null, () => window.rc.copyPhone(phone), tr("remote.contacts.copy", { phone })); copy.append(icon("copy"));
        row.append(callBtn, copy); phones.append(row);
      }
      line.append(phones);
    }
    c.append(line);
  });
  if (contacts.some((x) => x.phones.length)) c.append(el("small", "muted", tr("remote.contacts.help")));
  return c;
}

// ---- карточка записи: правка (.xml) или просмотр (.xlsx/.xlsm — правка в Excel, в книгу ничего не пишется) ----
const EDIT_ERRORS = new Set(["missingName", "missingID", "invalidID", "unknownProgram", "aliasNotSupported", "gone", "writeFailed", "corrupt", "xlsxReadOnly"]);
const editError = (code, fallback) => tr(EDIT_ERRORS.has(code) ? `remote.editError.${code}` : fallback);
async function openEditorByKey(key) {
  const record = await window.rc.details(key);
  if (record) openEditor(record);
}
function openEditor(record) {
  const readOnly = !!record && !view.canEdit;
  if (!record && !view.canEdit) return;
  mode = "edit";
  $("page").hidden = true;
  $("detailsBox")?.remove();
  let box = $("editBox"); if (box) box.remove();
  box = el("div", "settings"); box.id = "editBox"; document.body.append(box);
  const inputs = {};
  const fileName = String(view.file || "").split(/[\\/]/).pop();
  const field = (key, label, value, { area = false, type = "text", placeholder = "" } = {}) => {
    const l = el("label", null, label); const i = el(area ? "textarea" : "input"); if (!area) i.type = type; else i.rows = 3;
    i.value = value || ""; i.placeholder = placeholder; i.disabled = readOnly; i.autocomplete = "off"; inputs[key] = i; l.append(i); return l;
  };
  const program = el("select"); program.disabled = readOnly;
  for (const [title, value] of [[tr("remote.edit.programDefault"), ""], ["AnyDesk", "AnyDesk"], ["TeamViewer", "TeamViewer"], ["RDP", "RDP"], ["VPN", "VPN"], [tr("remote.filter.other"), "Другое"]]) program.append(new Option(title, value));
  program.value = record ? record.programChoice : "";
  const error = el("div", "banner danger"); error.hidden = true;
  const close = () => { inputs.accountPassword.value = ""; box.remove(); $("page").hidden = false; mode = "list"; refresh(); };
  const actions = el("div"); actions.style.cssText = "display:flex;gap:8px";
  let removeAccount = null;
  if (readOnly) {
    actions.append(button("btn pri", tr("remote.edit.openExcel"), () => { window.rc.openFile(); close(); }), button("btn", tr("remote.common.close"), close));
  } else {
    const save = el("button", "btn pri", tr(record ? "remote.edit.save" : "remote.edit.add"));
    save.onclick = async () => {
      const fields = { name: inputs.name.value, id: inputs.id.value, group: inputs.group.value, tags: inputs.tags.value, note: inputs.note.value, program: program.value, account: inputs.account.value };
      // Пароль учётки: пустое поле — в файле не меняется; «убрать» — пустая строка.
      if (inputs.accountPassword.value) fields.accountPassword = inputs.accountPassword.value;
      else if (removeAccount && removeAccount.checked) fields.accountPassword = "";
      const r = await window.rc.edit(record ? "update" : "add", { key: record && record.key, fields });
      inputs.accountPassword.value = "";
      if (r.ok) return close();
      error.textContent = editError(r.error, "remote.editError.saveFailed"); error.hidden = false;
    };
    actions.append(save, button("btn", tr("remote.common.cancel"), close));
    if (record) {
      const del = el("button", "btn dng", tr("remote.edit.remove")); let armed = false;
      del.onclick = async () => { if (!armed) { armed = true; del.textContent = tr("remote.edit.confirmRemove"); return; } const r = await window.rc.edit("remove", { key: record.key }); if (r.ok) close(); else { error.textContent = editError(r.error, "remote.editError.removeFailed"); error.hidden = false; } };
      actions.append(del);
    }
  }
  const accountPw = field("accountPassword", fieldTitle("accountPassword"), "", { type: "password",
    placeholder: readOnly ? tr(record.hasAccountPassword ? "remote.edit.inFile" : "remote.edit.notInFile") : record && record.hasAccountPassword ? tr("remote.edit.unchanged") : "—" });
  if (!readOnly && record && record.hasAccountPassword) {
    const l = el("label", "inline"); removeAccount = el("input"); removeAccount.type = "checkbox"; l.append(removeAccount, document.createTextNode(tr("remote.edit.removeAccountPassword"))); accountPw.append(l);
  }
  box.append(el("h2", null, tr(readOnly ? "remote.edit.titleView" : record ? "remote.edit.titleEdit" : "remote.edit.titleAdd")),
    el("div", "muted", tr(readOnly ? "remote.edit.subView" : "remote.edit.subEdit", { file: fileName })), error,
    field("name", fieldTitle("name"), record && record.name), field("id", tr("remote.edit.idLabel"), record && record.rawID),
    field("group", fieldTitle("group"), record && record.group), field("tags", tr("remote.edit.tagsLabel"), record && record.tags), field("note", fieldTitle("note"), record && record.note, { area: true }),
    (() => { const l = el("label", null, fieldTitle("program")); l.append(program); return l; })(),
    field("account", tr("remote.edit.accountLabel"), record && record.account), accountPw,
    el("div", "muted", tr(readOnly ? "remote.edit.footView" : "remote.edit.footEdit")),
    actions);
}

// ---- настройки (раздел внутри окна) ----
async function openSettings() {
  mode = "settings";
  const page = $("page"); page.hidden = true;
  let box = $("settingsBox"); if (box) box.remove();
  box = el("div", "settings"); box.id = "settingsBox";
  document.body.append(box);
  const s = await window.rc.getSettings();
  const field = (label, input) => { const l = el("label", null, label); l.append(input); return l; };
  const text = (value, onChange, type = "text") => { const i = el("input"); i.type = type; i.value = value; i.onchange = () => onChange(i.value); return i; };
  const warn = el("div", "banner warning"); warn.append(el("div", null, tr("remote.settings.warning")));
  const row = el("div"); row.style.cssText = "display:flex;gap:8px";
  const path = text(s.file, async (v) => { await window.rc.setSettings({ file: v }); });
  path.style.flex = "1";
  const pick = el("button", "btn c", tr("remote.settings.pick")); pick.onclick = async () => { const f = await window.rc.chooseFile(); if (f) path.value = f; };
  row.append(path, pick);
  const sheetSel = el("select"); sheetSel.onchange = () => window.rc.setSettings({ sheet: sheetSel.value });
  const loadSheets = async () => { const names = await window.rc.sheets(); sheetSel.textContent = ""; sheetSel.append(new Option(tr("remote.settings.firstSheet"), "")); for (const n of names) sheetSel.append(new Option(n, n, false, n === s.sheet)); sheetSel.disabled = !names.length; };
  const program = el("select"); program.append(new Option("AnyDesk", "anyDesk"), new Option("TeamViewer", "teamViewer")); program.value = s.defaultProgram; program.onchange = () => window.rc.setSettings({ defaultProgram: program.value });
  const hot = text(s.hotkey, async (v) => {
    const r = await window.rc.setSettings({ hotkey: v });
    note.textContent = r.hotkeyOk === false ? tr("remote.settings.hotkeyBad")
      : r.hotkeyProblem === "altgr" ? tr("remote.settings.hotkeyAltGr")
      : HOTKEY_NOTE;
  });
  const HOTKEY_NOTE = tr("remote.settings.hotkeyNote");
  const note = el("div", "muted"); note.textContent = HOTKEY_NOTE;
  const timeout = text(String(s.timeoutSeconds), (v) => window.rc.setSettings({ timeoutSeconds: Number(v) }), "number");
  const check = (label, key, value) => { const l = el("label", "inline"); const c = el("input"); c.type = "checkbox"; c.checked = value; c.onchange = () => window.rc.setSettings({ [key]: c.checked }); l.append(c, document.createTextNode(label)); return l; };
  const paths = ["anyDesk", "teamViewer"].map((p) => field(tr("remote.settings.path", { program: p === "anyDesk" ? "AnyDesk" : "TeamViewer" }), text(s.programPaths[p], (v) => window.rc.setSettings({ programPaths: { [p]: v } }))));
  const tpl = el("div"); tpl.style.cssText = "display:flex;gap:8px";
  for (const kind of ["xlsx", "xml"]) { const b = el("button", "btn c", tr("remote.settings.template", { ext: kind })); b.onclick = async () => { const f = await window.rc.createTemplate(kind); if (f) path.value = f; }; tpl.append(b); }
  const back = el("button", "btn pri", tr("remote.settings.done")); back.onclick = () => { box.remove(); page.hidden = false; mode = "list"; refresh(); $("query").focus(); };
  box.append(el("h2", null, tr("remote.settings.title")), warn, field(tr("remote.settings.file"), row), tpl, field(tr("remote.settings.sheet"), sheetSel), field(tr("remote.settings.defaultProgram"), program),
    field(tr("remote.settings.hotkey"), hot), note, field(tr("remote.settings.timeout"), timeout), check(tr("remote.settings.autoLogin"), "autoLogin", s.autoLogin),
    check(tr("remote.settings.notify"), "notify", s.notify), ...paths, back);
  loadSheets();
}

window.rc.onChanged(refresh);
// Палитра показана снова — с чистого листа (подробности закрыты, поиск и фильтры сброшены).
window.rc.onShow(() => {
  if (mode === "settings" || mode === "edit") return;
  if (mode === "details") { forgetSecrets(); $("detailsBox")?.remove(); detailsKey = null; currentDetails = null; currentCard = null; $("page").hidden = false; mode = "list"; }
  $("query").value = ""; filter = "all"; selectedTags.clear(); tagsExpanded = false; selected = 0; refresh(); $("query").focus();
});
// Окно скрыто или свёрнуто — показанный «Доступ» убирается (подробности перерисовываются без текста).
document.addEventListener("visibilitychange", () => { if (document.hidden && mode === "details") renderDetails(); });
// Меню строки (правая кнопка) — подробности или карточка записи.
window.rc.onMenu((m) => {
  if (!m || mode === "settings" || mode === "edit") return;
  if (m.action === "details") openDetails(m.key);
  else if (m.action === "edit") openEditorByKey(m.key);
});
// Подробности из трея (VPN, «Другое»): окно забирает ключ, когда готово.
const takePending = async () => { const key = await window.rc.pendingDetails(); if (key && mode !== "settings" && mode !== "edit") openDetails(key); };
window.rc.onDetails(takePending);
// Палитра: подсказки одной строкой, «Обновить» (↻) — справа в ней, без отдельной строки. Excel, папка, «Добавить», настройки и
// строка «Загружено …» — в окне списка.
if (palette) {
  $("hints").hidden = false;
  $("bar").hidden = true;
  const again = el("button", "btn c ic", "↻"); again.title = tr("remote.bar.reloadTitle"); again.setAttribute("aria-label", tr("remote.bar.reload"));
  again.onclick = () => window.rc.reload();
  $("hints").append(again);
}
refresh().then(() => { $("query").focus(); if (!palette) takePending(); });
