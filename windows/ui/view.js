"use strict";
// Модель окна MU Station (чистая функция — в тестах): снимок состояния модулей → что показать в разделах «Обзор»,
// «Функции», «Сервер и RDP», разделах включённых функций и «Параметрах». Страница (ui/page/station.js) только рисует.
// Кнопки — имена действий (act), их проверяет и выполняет ui/index.js. Ничего не обещаем сверх того, что приложение
// делает на самом деле: строки правил RDP — то, что делают server/rules.js и модули.

const { CATEGORIES, FEATURES } = require("./catalog");
const checklist = require("./checklist");

const SUBTITLE = "компаньон Mac Utils для Windows";
const NEW_DAYS = 30; // плашка «новое» у функций с isNew в каталоге — 30 дней с первого запуска MU Station

const UPDATE_OPTIONS = [
  { id: "night", title: "Ночью, 03:00–06:00", sub: "если нет RDP и трансляции; иначе — следующей ночью" },
  { id: "idle", title: "Сразу, когда никто не подключён", sub: "RDP отключился или ПК простаивает — через 5 мин" },
  { id: "manual", title: "Только вручную", sub: "кнопка «Обновить сейчас» в «Обзоре»" },
];
const WINTER_RDP = [
  { id: "eco", title: "Эко: 30 к/с, без звука и сияния" },
  { id: "normal", title: "Как обычно" },
  { id: "pause", title: "Пауза" },
];

// ---------- форматирование ----------
function plural(n, one, few, many) {
  const a = Math.abs(n) % 100, b = a % 10;
  if (a > 10 && a < 20) return many;
  if (b === 1) return one;
  if (b >= 2 && b <= 4) return few;
  return many;
}
/** «12 дн», «3 ч», «14 мин» — сколько работает. */
function duration(sec) {
  if (!Number.isFinite(sec) || sec < 0) return "—";
  if (sec >= 86400) return `${Math.floor(sec / 86400)} дн`;
  if (sec >= 3600) return `${Math.floor(sec / 3600)} ч`;
  return `${Math.max(1, Math.floor(sec / 60))} мин`;
}
const two = (n) => String(n).padStart(2, "0");
/** «сегодня 09:12», «вчера 22:10», «08.12 10:00». */
function when(at, now) {
  const d = new Date(at), n = new Date(now);
  const day = (x) => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
  const diff = Math.round((day(n) - day(d)) / 86400000);
  const hm = `${two(d.getHours())}:${two(d.getMinutes())}`;
  if (diff === 0) return `сегодня ${hm}`;
  if (diff === 1) return `вчера ${hm}`;
  return `${two(d.getDate())}.${two(d.getMonth() + 1)} ${hm}`;
}
const pct = (v) => (Number.isFinite(v) ? `${Math.round(v)} %` : "—");

// ---------- части ----------
function linkTile(s) {
  const l = s.link || { macs: [] };
  const online = l.macs.filter((m) => m.online);
  if (!l.paired) {
    return { id: "link", icon: "link", title: "Связь с Mac", chip: { kind: "mute", text: "не связан" }, big: "Mac не связан",
      sub: "Свяжите Mac — заработают общий буфер, файлы, ссылки и блокировка Windows с Mac.", actions: [{ act: "openPair", label: "Связать с Mac", kind: "p" }] };
  }
  if (!online.length) {
    const name = l.macs[0]?.name || "Mac";
    return { id: "link", icon: "link", title: "Связь с Mac", chip: { kind: "warn", text: "нет связи" }, big: `${name} — нет связи`,
      sub: l.problem || "Mac выключен, спит или не в Tailscale. Связь вернётся сама.", actions: [{ act: "section", arg: "link", label: "Подробнее", kind: "g" }] };
  }
  const m = online[0];
  const works = [s.features.files && "файлы", s.features.links && "ссылки"].filter(Boolean);
  let sub = works.length ? `${works.join(" и ").replace(/^./, (c) => c.toUpperCase())} с Mac — работают.` : "Файлы и ссылки с Mac выключены в «Функциях».";
  if (!s.features.clip) sub += " Общий буфер выключен.";
  else if (s.rules?.clipboardViaRdp) sub += " Буфер сейчас идёт через RDP (свой на паузе).";
  return { id: "link", icon: "link", on: true, title: "Связь с Mac", chip: { kind: "ok", text: "на связи" },
    big: `${m.name}${m.rtt != null ? ` · ${m.rtt} мс` : ""}${online.length > 1 ? ` и ещё ${online.length - 1}` : ""}`, sub,
    pill: s.features.clip && s.rules?.clipboardViaRdp ? { kind: "rdp", text: "буфер — через RDP" } : null,
    actions: [{ act: "openPair", label: "Связать ещё Mac", kind: "g" }] };
}

function sessionInfo(s) {
  const se = s.session, r = s.rules || {};
  if (!se) return { chip: { kind: "mute", text: "—" }, big: "Сеанс: неизвестно", sub: "Помощник mu-audio.exe ещё не ответил.", icon: "mac" };
  const size = se.width && se.height ? `${se.width}×${se.height}` : "";
  if (se.state === "disconnected") {
    return { chip: { kind: "warn", text: "отключён" }, big: se.kind === "rdp" ? "RDP отключён" : "Сеанс отключён", icon: "rdp",
      sub: "Окно RDP закрыто — сеанс живёт без экрана. Связь с Mac, файлы и ссылки работают; трансляция не начинается." + (s.server?.rdpRules !== false ? " «Зима» спрятана." : "") };
  }
  if (se.kind === "rdp") {
    const who = r.fromLinkedMac ? "RDP с этого Mac" : "RDP";
    const under = [];
    if (s.server?.rdpRules === false) under.push("правила под RDP выключены");
    else {
      if (s.features.winter) under.push(`«Зима» — ${{ eco: "эко", normal: "как обычно", pause: "пауза" }[s.server?.winterRdp] || "эко"}`);
      if (r.clipboardViaRdp && s.features.clip) under.push("буфер — через RDP");
    }
    return { chip: { kind: "info", text: se.state === "locked" ? "RDP · заблокирован" : "RDP" }, big: se.state === "locked" ? `${who} · заблокирован` : who, icon: "rdp",
      sub: [se.client, size].filter(Boolean).join(" · ") + (under.length ? `${se.client || size ? ". " : ""}Под RDP: ${under.join(", ")}.` : "") };
  }
  return { chip: { kind: "mute", text: "консоль" }, big: se.state === "locked" ? "Консоль заблокирована" : "Консоль", icon: "mac",
    sub: "Вход с клавиатуры ПК (или Moonlight). Всё работает как настроено." };
}

function powerTile(s) {
  const base = { id: "power", icon: "bolt", title: "Питание" };
  if (!s.features.ups) return { ...base, chip: { kind: "mute", text: "выключено" }, big: "ДБЖ для Mac выключен", sub: "ДБЖ не опрашивается. Включить — в «Функциях».", actions: [{ act: "section", arg: "features", label: "Функции", kind: "g" }] };
  if (!s.link?.paired) return { ...base, chip: { kind: "mute", text: "ждёт Mac" }, big: "ДБЖ не опрашивается", sub: "Состояние ДБЖ нужно только связанному Mac — опрос начнётся после связывания." };
  const p = s.power || { source: "unknown" };
  const via = { viewpower: "ViewPower", nut: "NUT", windows: "Windows" }[p.via] || "";
  if (p.source === "battery") {
    return { ...base, on: true, chip: { kind: "warn", text: "от батареи" }, big: `От батареи${p.percent != null ? ` · ${p.percent} %` : ""}`,
      sub: `${p.minutesLeft != null ? `Осталось ~${p.minutesLeft} мин. ` : ""}Mac показывает «Пропал свет».${via ? ` Данные — ${via}.` : ""}` };
  }
  if (p.source === "ac") return { ...base, on: true, chip: { kind: "ok", text: "ДБЖ" }, big: `От сети${p.percent != null ? ` · ${p.percent} %` : ""}`, sub: `ДБЖ на связи${via ? ` (${via})` : ""}. Пропадёт свет — Mac покажет окно «Пропал свет».` };
  return { ...base, chip: { kind: "mute", text: "без ДБЖ" }, big: "ДБЖ не найден", sub: "Ни ViewPower, ни NUT не отвечают — Mac видит «ДБЖ не найден». Без ДБЖ это нормально." };
}

function loadTile(s) {
  const l = s.load || {};
  const hist = (s.loadHistory || []).filter(Number.isFinite);
  return { id: "load", icon: "cpu", title: "Нагрузка", note: hist.length > 1 ? "за 1 ч" : "",
    spark: hist.length > 1 ? hist.slice(-120) : null,
    meters: [
      { label: "Процессор", value: pct(l.cpu), bar: Number.isFinite(l.cpu) ? l.cpu : null },
      { label: "Память", value: pct(l.mem), bar: Number.isFinite(l.mem) ? l.mem : null },
      { label: "Свободно на C:", value: Number.isFinite(l.diskFreeGB) ? `${l.diskFreeGB} ГБ` : "—", bar: null },
      { label: "Работает", value: duration(Number.isFinite(l.uptime) ? l.uptime : s.host?.uptimeSec), bar: null },
    ] };
}

function updateTile(s) {
  const u = s.update || {}, mode = UPDATE_OPTIONS.find((o) => o.id === u.mode) || UPDATE_OPTIONS[0];
  if (u.pending) {
    const plan = { night: "Поставлю ночью (03:00–06:00), когда нет RDP и трансляции.", idle: "Поставлю, когда никто не работает 5 мин.", manual: "Ждёт вашей кнопки." }[mode.id];
    return { id: "update", icon: "update", title: "Обновление", chip: { kind: "info", text: "скачано" }, big: `Версия ${u.pending} готова`,
      sub: `${plan} Связь с Mac прервётся на ~10 с.`, actions: [{ act: "installUpdate", label: "Обновить сейчас", kind: "p" }] };
  }
  return { id: "update", icon: "update", title: "Обновление", chip: { kind: "mute", text: mode.id === "manual" ? "вручную" : "сами" }, big: `Версия ${s.version || "—"}`,
    sub: mode.id === "manual" ? "Новые версии скачиваются сами, ставятся по кнопке." : `Новые версии ставятся сами: ${mode.title.toLowerCase()}.`,
    actions: [{ act: "section", arg: "server", label: "Когда ставить", kind: "g" }] };
}

function serverTile(list) {
  const sum = checklist.summary(list), warns = list.filter((i) => i.state === "warn");
  if (!list.length) return { id: "server", icon: "server", title: "Сервер", chip: { kind: "mute", text: "…" }, big: "Проверяю", sub: "Читаю настройки Windows.", actions: [] };
  return { id: "server", icon: "server", title: "Сервер", chip: { kind: warns.length ? "warn" : "ok", text: `${sum.ok} из ${sum.total}` },
    big: warns.length ? `${warns.length} ${plural(warns.length, "совет", "совета", "советов")}` : "Готов к работе 24/7",
    sub: warns.length ? `${warns[0].title}${warns[0].detail ? `: ${warns[0].detail}` : ""}.` : "Без монитора, с входом по RDP — всё, что можно проверить отсюда, в порядке.",
    actions: [{ act: "section", arg: "server", label: "Чек-лист сервера", kind: "" }] };
}

const EVENT_ICON = { file: "file", update: "update", rdp: "rdp", link: "link", remote: "list", broadcast: "cast", info: "bell" };
function events(s) {
  const j = s.journal || { away: false, items: [] };
  return { title: j.away ? "Пока вас не было" : "Последние события", empty: "Пока ничего не случилось.",
    items: j.items.map((e) => ({ when: when(e.at, s.now), icon: EVENT_ICON[e.kind] || "bell", title: e.title, body: e.body,
      action: e.kind === "file" && e.path ? { act: "showFile", arg: e.path, label: "Показать файл" } : null })) };
}

function featureCards(s) {
  const isNew = Number.isFinite(s.since) && s.since > 0 && s.now - s.since < NEW_DAYS * 86400e3;
  const extra = {
    clip: () => (s.rules?.clipboardViaRdp ? { pill: { kind: "rdp", text: "RDP: через RDP" } } : { pill: { kind: "rdp", text: "RDP с Mac: через RDP" } }),
    files: () => ({ pill: { kind: "ok", text: "без RDP тоже" } }),
    autostart: () => (s.features.autostart && s.server?.autostartActive === false ? { pill: { kind: "warn", text: "выключен в Диспетчере задач" } } : {}),
    rdpRules: () => ({ configure: "server" }),
    updates: () => ({ note: (UPDATE_OPTIONS.find((o) => o.id === s.update?.mode) || UPDATE_OPTIONS[0]).title.split(",")[0].toLowerCase() }),
    broadcast: () => ({ pill: { kind: "warn", text: "RDP откл.: нет экрана" }, configure: s.features.broadcast ? "broadcast" : null }),
    remote: () => ({ kbd: s.remote?.hotkey || null, configure: s.features.remote ? "remote" : null }),
    ups: () => (s.features.ups && s.link?.paired && (s.power?.source || "unknown") === "unknown" && !s.power?.via ? { note: "ДБЖ не найден" } : {}),
    winter: () => ({ pill: { kind: "rdp", text: `RDP: ${{ eco: "эко 30 к/с", normal: "как обычно", pause: "пауза" }[s.server?.winterRdp] || "эко 30 к/с"}` }, configure: s.features.winter ? "winter" : null }),
  };
  return CATEGORIES.map((c) => ({
    id: c.id, title: c.title,
    note: c.id === "link" ? (s.link?.macs?.find((m) => m.online)?.name ? `${s.link.macs.find((m) => m.online).name} на связи` : s.link?.paired ? "Mac не на связи" : "Mac не связан") : isNew && FEATURES.some((f) => f.cat === c.id && f.isNew) ? "новое" : "",
    cards: FEATURES.filter((f) => f.cat === c.id).map((f) => ({
      id: f.id, icon: f.icon, name: f.name, desc: f.desc, on: !!s.features[f.id], available: s.available?.[f.id] !== false,
      isNew: isNew && !!f.isNew, configure: f.configure || null, ...((extra[f.id] || (() => ({})))()),
    })),
  }));
}

function rulesRows(s) {
  const off = s.server?.rdpRules === false;
  const winterSel = { act: "setWinterRdp", value: s.server?.winterRdp || "eco", options: WINTER_RDP };
  return {
    off,
    rows: [
      { icon: "snow", name: "Зима", rdp: off ? "Как настроено" : winterSel, away: off ? "Как настроено" : "Спрятана", console: "как настроено", dim: !s.features.winter },
      { icon: "clip", name: "Общий буфер", rdp: "RDP с этого Mac — через RDP (свой на паузе)", away: "Работает", console: "работает", dim: !s.features.clip },
      { icon: "cast", name: "Трансляция", rdp: "Как обычно", away: "Не начинается: «подключите RDP»", console: "как обычно", dim: !s.features.broadcast },
      { icon: "globe", name: "Ссылки с Mac", rdp: "Открываются сразу", away: "Открываются (окно браузера ждёт входа)", console: "сразу", dim: !s.features.links },
      { icon: "bell", name: "Уведомления", rdp: "Тосты на ПК", away: "Копятся в «Пока вас не было»", console: "тосты" },
    ],
  };
}

function navSections(s) {
  const l = s.link || { macs: [] };
  const out = [{ id: "link", title: "Связь с Mac", icon: "link", dot: l.paired ? (l.macs.some((m) => m.online) ? "ok" : "warn") : null }];
  if (s.features.remote) out.push({ id: "remote", title: "Удалённые подключения", icon: "list" });
  if (s.features.broadcast) out.push({ id: "broadcast", title: "Трансляция", icon: "cast", dot: s.broadcast?.live ? "ok" : null, tail: s.broadcast?.live ? "в эфире" : "" });
  if (s.features.winter) out.push({ id: "winter", title: "Зима", icon: "snow", tail: s.rules?.winter === "eco" ? "эко" : s.rules?.winter === "pause" ? "пауза" : s.rules?.winter === "hide" ? "спрятана" : "" });
  return out;
}

function sectionsView(s) {
  const l = s.link || { macs: [] };
  return {
    link: {
      macs: l.macs.map((m) => ({ name: m.name, online: !!m.online, line: m.online ? `на связи${m.rtt != null ? ` · ${m.rtt} мс` : ""}` : "нет связи" })),
      paired: !!l.paired, problem: l.problem || null,
      toggles: ["clip", "files", "links"].map((id) => ({ id, name: FEATURES.find((f) => f.id === id).name, on: !!s.features[id] })),
      notes: [
        s.features.clip && s.rules?.clipboardViaRdp ? "Буфер сейчас переносит RDP с этого Mac — общий буфер MU Link на паузе в обе стороны, без дублей." : null,
        "Блокировка Windows с Mac работает всегда, пока Mac связан.",
        s.features.files ? "Файлы с Mac — в «Рабочий стол\\С Mac»." : null,
      ].filter(Boolean),
    },
    remote: {
      hotkey: s.remote?.hotkey || "", hotkeyOk: s.remote?.hotkeyOk !== false, hasFile: !!s.remote?.hasFile, fileName: s.remote?.fileName || "",
      counts: s.remote?.counts || null,
    },
    broadcast: {
      live: !!s.broadcast?.live, open: !!s.broadcast?.open, blocked: !!s.rules?.broadcastBlocked,
      line: s.rules?.broadcastBlocked ? "Сеанс RDP отключён — транслировать нечего. Подключите RDP, чтобы показать экран." : s.broadcast?.live ? "Идёт эфир." : s.broadcast?.open ? "Окно трансляции открыто." : "Окно трансляции закрыто — MU Station работает в трее.",
    },
    winter: {
      state: s.winter?.state || "off", lines: s.winter?.lines || [],
      line: { running: "Идёт", paused: "На паузе", hidden: "Спрятана", off: "Выключена" }[s.winter?.state] || "",
      rdp: { act: "setWinterRdp", value: s.server?.winterRdp || "eco", options: WINTER_RDP },
    },
  };
}

/** Строка состояния: шапка трея, подсказка значка и чип «Обзора». */
function headline(s, list) {
  const l = s.link || { macs: [] };
  const online = l.macs.filter((m) => m.online);
  const warns = (list || []).filter((i) => i.state === "warn").length;
  const problems = [];
  if (l.paired && !online.length) problems.push("Mac не на связи");
  if (s.update?.pending) problems.push(`обновление ${s.update.pending} ждёт`);
  const ok = !problems.length;
  const tail = online.length ? `${online[0].name} на связи` : l.paired ? "" : "Mac не связан";
  return { ok, warns, text: ok ? "Всё работает" : problems[0].replace(/^./, (c) => c.toUpperCase()), tail };
}

/** snapshot (ui/index.js) → модель страницы. */
function build(s) {
  const list = s.checklist || [];
  const head = headline(s, list);
  const onCount = FEATURES.filter((f) => s.features[f.id]).length;
  const sess = sessionInfo(s);
  return {
    theme: s.theme || "system",
    app: { name: s.appName || "MU Station", version: s.version || "", subtitle: SUBTITLE },
    me: { name: s.host?.name || "ПК", sub: [s.host?.os, Number.isFinite(s.host?.uptimeSec) ? `работает ${duration(s.host.uptimeSec)}` : null].filter(Boolean).join(" · ") },
    nav: { featuresTail: `${onCount} из ${FEATURES.length}`, serverDot: head.warns ? "warn" : null, sections: navSections(s) },
    overview: {
      chip: { kind: head.ok ? "ok" : "warn", text: head.text },
      subtitle: [head.text, head.warns ? `${head.warns} ${plural(head.warns, "совет", "совета", "советов")} в «Сервер и RDP»` : null].filter(Boolean).join(" · "),
      tiles: [linkTile(s), { id: "session", title: "Сеанс", ...sess, on: !!s.session && s.session.state !== "disconnected", actions: [{ act: "section", arg: "server", label: "Правила под RDP", kind: "" }] },
        powerTile(s), loadTile(s), updateTile(s), serverTile(list)],
      events: events(s),
    },
    features: { summary: `${onCount} ${plural(onCount, "включена", "включено", "включено")} · ${FEATURES.length - onCount} ${plural(FEATURES.length - onCount, "выключена", "выключены", "выключено")}`, categories: featureCards(s) },
    server: {
      session: { ...sess, chips: [sess.chip, s.rules?.fromLinkedMac ? { kind: "ok", text: "тот же Mac, что в «Связи с Mac»" } : null].filter(Boolean) },
      rules: rulesRows(s),
      updates: { value: s.update?.mode || "night", options: UPDATE_OPTIONS, pending: s.update?.pending || null },
      checklist: { title: list.length ? `Чек-лист сервера · ${checklist.summary(list).ok} из ${list.length}` : "Чек-лист сервера", items: list },
    },
    sections: sectionsView(s),
    params: {
      autostart: { on: !!s.features.autostart, blocked: s.features.autostart && s.server?.autostartActive === false },
      updates: s.update?.mode || "night", theme: s.theme || "system",
      about: `${s.appName || "MU Station"} ${s.version || ""} — ${SUBTITLE}. Раньше называлась «Mac Utils Share»: связь с Mac, ключ ПК и настройки сохранены.`,
    },
    tray: { tooltip: `${s.appName || "MU Station"} · ${head.text}${head.tail ? ` · ${head.tail}` : ""}` },
  };
}

module.exports = { build, headline, duration, when, plural, UPDATE_OPTIONS, WINTER_RDP, SUBTITLE };
