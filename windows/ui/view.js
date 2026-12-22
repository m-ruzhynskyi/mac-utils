"use strict";
// Модель окна MU Station (чистая функция — в тестах): снимок состояния модулей → что показать в разделах «Обзор»,
// «Функции», «Сервер и RDP», разделах включённых функций и «Параметрах». Страница (ui/page/station.js) только рисует.
// Кнопки — имена действий (act), их проверяет и выполняет ui/index.js. Ничего не обещаем сверх того, что приложение
// делает на самом деле: строки правил RDP — то, что делают server/rules.js и модули.
// Тексты — по ключам station.* (i18n/station/<язык>.js) на языке снимка (s.lang).

const { CATEGORIES, FEATURES, MAC_FEATURES } = require("./catalog");
const checklist = require("./checklist");
const i18n = require("../i18n");

const NEW_DAYS = 30; // плашка «новое» у функций с isNew в каталоге — 30 дней с первого запуска MU Station
const UPDATE_MODES = ["night", "idle", "manual"];
const WINTER_MODES = ["eco", "normal", "pause"];

// Без режима сервера — те же сроки, но без слова RDP.
const updateOptions = (t, srv) => UPDATE_MODES.map((id) => ({ id, title: t(`station.update.${id}.title`), sub: t(`station.update.${id}.${srv || id === "manual" ? "sub" : "subPc"}`) }));
const winterOptions = (t) => WINTER_MODES.map((id) => ({ id, title: t(`station.winterRdp.${id}`) }));
// Для проверки имён в ui/index.js (setUpdateMode, setWinterRdp) — без текста.
const UPDATE_OPTIONS = UPDATE_MODES.map((id) => ({ id }));
const WINTER_RDP = WINTER_MODES.map((id) => ({ id }));

// ---------- форматирование ----------
/** «12 дн», «3 ч», «14 мин» — сколько работает. */
function duration(sec, t = i18n.translator("ru")) {
  if (!Number.isFinite(sec) || sec < 0) return "—";
  if (sec >= 86400) return t("station.dur.days", { n: Math.floor(sec / 86400) });
  if (sec >= 3600) return t("station.dur.hours", { n: Math.floor(sec / 3600) });
  return t("station.dur.minutes", { n: Math.max(1, Math.floor(sec / 60)) });
}
const two = (n) => String(n).padStart(2, "0");
/** «сегодня 09:12», «вчера 22:10», «08.12 10:00». */
function when(at, now, t = i18n.translator("ru")) {
  const d = new Date(at), n = new Date(now);
  const day = (x) => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
  const diff = Math.round((day(n) - day(d)) / 86400000);
  const time = `${two(d.getHours())}:${two(d.getMinutes())}`;
  if (diff === 0) return t("station.when.today", { time });
  if (diff === 1) return t("station.when.yesterday", { time });
  return t("station.when.date", { date: `${two(d.getDate())}.${two(d.getMonth() + 1)}`, time });
}
const pct = (v) => (Number.isFinite(v) ? `${Math.round(v)} %` : "—");
/** «Режим сервера» включён: раздел «Сервер и RDP», его плитки, советы и пометки «под RDP». */
const serverOn = (s) => s.features.serverMode !== false;
/** «Связь с Mac» видна: выбран не «Просто ПК», либо включена любая функция для Mac, либо Mac уже связан. ДБЖ включился сам — не в счёт. */
const linkShown = (s) => !["pc", "ask"].includes(s.setup) || !!s.link?.paired || MAC_FEATURES.some((id) => s.features[id] && !(id === "ups" && s.upsAuto === "on"));
const cap = (s) => String(s).replace(/^./, (c) => c.toUpperCase());

// ---------- части ----------
function linkTile(s, t) {
  const tile = linkTileBase(s, t), l = s.link;
  // Аудит F6: отвязка не записана — важнее «на связи» и «не связан»: что случилось и что делать, и на «Обзоре».
  if (!l?.unsaved) return tile;
  return { ...tile, on: false, chip: { kind: "warn", text: t("station.link.chipUnsaved") }, sub: l.problem || tile.sub };
}
function linkTileBase(s, t) {
  const l = s.link || { macs: [] };
  const online = l.macs.filter((m) => m.online);
  const title = t("station.link.title");
  if (!l.paired) {
    return { id: "link", icon: "link", title, chip: { kind: "mute", text: t("station.link.chipNotPaired") }, big: t("station.link.notPaired"),
      sub: t("station.link.notPairedSub"), actions: [{ act: "openPair", label: t("station.link.pair"), kind: "p" }] };
  }
  if (!online.length) {
    const name = l.macs[0]?.name || "Mac";
    return { id: "link", icon: "link", title, chip: { kind: "warn", text: t("station.link.chipOffline") }, big: t("station.link.offline", { name }),
      sub: l.problem || t("station.link.offlineSub"), actions: [{ act: "section", arg: "link", label: t("station.common.more"), kind: "g" }] };
  }
  const m = online[0];
  const files = !!s.features.files, links = !!s.features.links;
  let sub = files && links ? t("station.link.subFilesLinks") : files ? t("station.link.subFiles") : links ? t("station.link.subLinks") : t("station.link.subNone");
  if (!s.features.clip) sub += ` ${t("station.link.subClipOff")}`;
  else if (s.rules?.clipboardViaRdp) sub += ` ${t("station.link.subClipRdp")}`;
  let big = m.rtt != null ? t("station.link.onlineRtt", { name: m.name, ms: m.rtt }) : m.name;
  if (online.length > 1) big += ` ${t("station.link.andMore", { n: online.length - 1 })}`;
  return { id: "link", icon: "link", on: true, title, chip: { kind: "ok", text: t("station.link.chipOnline") }, big, sub,
    pill: s.features.clip && s.rules?.clipboardViaRdp ? { kind: "rdp", text: t("station.link.pillClipRdp") } : null,
    actions: [{ act: "openPair", label: t("station.link.pairMore"), kind: "g" }] };
}

function sessionInfo(s, t) {
  const se = s.session, r = s.rules || {};
  if (!se) return { chip: { kind: "mute", text: "—" }, big: t("station.session.unknown"), sub: t("station.session.unknownSub"), icon: "mac" };
  const size = se.width && se.height ? `${se.width}×${se.height}` : "";
  if (se.state === "disconnected") {
    return { chip: { kind: "warn", text: t("station.session.chipDisconnected") }, big: t(se.kind === "rdp" ? "station.session.rdpDisconnected" : "station.session.disconnected"), icon: "rdp",
      sub: t("station.session.disconnectedSub") + (s.server?.rdpRules !== false ? ` ${t("station.session.winterHidden")}` : "") };
  }
  if (se.kind === "rdp") {
    const who = t(r.fromLinkedMac ? "station.session.rdpThisMac" : "station.session.rdp");
    const under = [];
    if (s.server?.rdpRules === false) under.push(t("station.session.rulesOff"));
    else {
      if (s.features.winter) under.push(t("station.session.underWinter", { mode: t(`station.winterMode.${WINTER_MODES.includes(s.server?.winterRdp) ? s.server.winterRdp : "eco"}`) }));
      if (r.clipboardViaRdp && s.features.clip) under.push(t("station.session.underClip"));
    }
    const locked = se.state === "locked";
    return { chip: { kind: "info", text: locked ? t("station.session.chipRdpLocked") : "RDP" }, big: locked ? t("station.session.locked", { who }) : who, icon: "rdp",
      sub: [se.client, size].filter(Boolean).join(" · ") + (under.length ? `${se.client || size ? ". " : ""}${t("station.session.under", { list: under.join(", ") })}` : "") };
  }
  return { chip: { kind: "mute", text: t("station.session.chipConsole") }, big: t(se.state === "locked" ? "station.session.consoleLocked" : "station.session.console"), icon: "mac",
    sub: t("station.session.consoleSub") };
}

function powerTile(s, t) {
  const base = { id: "power", icon: "bolt", title: t("station.power.title") };
  if (!s.features.ups) return { ...base, chip: { kind: "mute", text: t("station.power.chipOff") }, big: t("station.power.off"), sub: t("station.power.offSub"), actions: [{ act: "section", arg: "features", label: t("station.nav.features"), kind: "g" }] };
  if (!s.link?.paired) return { ...base, chip: { kind: "mute", text: t("station.power.chipWait") }, big: t("station.power.wait"), sub: t("station.power.waitSub") };
  const p = s.power || { source: "unknown" };
  const via = { viewpower: "ViewPower", nut: "NUT", windows: "Windows" }[p.via] || "";
  const pctTxt = p.percent != null ? ` · ${p.percent} %` : "";
  if (p.source === "battery") {
    return { ...base, on: true, chip: { kind: "warn", text: t("station.power.chipBattery") }, big: t("station.power.battery") + pctTxt,
      sub: [p.minutesLeft != null ? t("station.power.left", { n: p.minutesLeft }) : null, t("station.power.batterySub"), via ? t("station.power.via", { via }) : null].filter(Boolean).join(" ") };
  }
  if (p.source === "ac") return { ...base, on: true, chip: { kind: "ok", text: t("station.power.chipUps") }, big: t("station.power.ac") + pctTxt, sub: t(via ? "station.power.acSubVia" : "station.power.acSub", { via }) };
  return { ...base, chip: { kind: "mute", text: t("station.power.chipNone") }, big: t("station.power.none"), sub: t("station.power.noneSub") };
}

function loadTile(s, t) {
  const l = s.load || {};
  const hist = (s.loadHistory || []).filter(Number.isFinite);
  return { id: "load", icon: "cpu", title: t("station.load.title"), note: hist.length > 1 ? t("station.load.hour") : "",
    spark: hist.length > 1 ? hist.slice(-120) : null,
    meters: [
      { label: t("station.load.cpu"), value: pct(l.cpu), bar: Number.isFinite(l.cpu) ? l.cpu : null },
      { label: t("station.load.mem"), value: pct(l.mem), bar: Number.isFinite(l.mem) ? l.mem : null },
      { label: t("station.load.disk"), value: Number.isFinite(l.diskFreeGB) ? t("station.load.gb", { n: l.diskFreeGB }) : "—", bar: null },
      { label: t("station.load.uptime"), value: duration(Number.isFinite(l.uptime) ? l.uptime : s.host?.uptimeSec, t), bar: null },
    ] };
}

function updateTile(s, t) {
  const u = s.update || {}, mode = UPDATE_MODES.includes(u.mode) ? u.mode : "night";
  const title = t("station.updateTile.title");
  if (u.pending) {
    return { id: "update", icon: "update", title, chip: { kind: "info", text: t("station.updateTile.chipReady") }, big: t("station.updateTile.ready", { v: u.pending }),
      sub: `${t(mode === "night" && !serverOn(s) ? "station.updateTile.plan.nightPc" : `station.updateTile.plan.${mode}`)} ${linkShown(s) ? t("station.updateTile.gap") : ""}`.trim(), actions: [{ act: "installUpdate", label: t("station.common.updateNow"), kind: "p" }] };
  }
  return { id: "update", icon: "update", title, chip: { kind: "mute", text: t(mode === "manual" ? "station.updateTile.chipManual" : "station.updateTile.chipAuto") }, big: t("station.updateTile.version", { v: s.version || "—" }),
    sub: mode === "manual" ? t("station.updateTile.manualSub") : t(`station.updateTile.auto.${mode}`),
    actions: [{ act: "section", arg: serverOn(s) ? "server" : "params", label: t("station.updateTile.when"), kind: "g" }] };
}

/** «Просто ПК»: на «Обзоре» вместо связи с Mac — то, что у этого ПК есть. */
function pcTiles(s, t) {
  const b = s.broadcast || {}, blocked = !!s.rules?.broadcastBlocked, on = !!s.features.winter;
  const state = ["running", "paused", "hidden"].includes(s.winter?.state) ? s.winter.state : "running";
  return [
    s.features.broadcast && { id: "broadcast", icon: "cast", on: !!b.live, title: t("station.nav.broadcast"), chip: b.live ? { kind: "ok", text: t("station.nav.live") } : null,
      big: t(blocked ? "station.session.rdpDisconnected" : b.live ? "station.pcTile.live" : "station.pcTile.idle"), sub: t(blocked ? "station.broadcastPage.blocked" : "station.feature.broadcast.desc"),
      actions: [{ act: "openBroadcast", label: t("station.pcTile.openBroadcast"), kind: "" }] },
    s.available?.winter !== false && { id: "winter", icon: "snow", on, title: t("station.nav.winter"), chip: null,
      big: t(`station.winterPage.${on ? state : "off"}`), sub: t("station.feature.winter.desc"),
      actions: [on ? { act: "openWinterSettings", label: t("station.pcTile.winterSettings"), kind: "g" } : { act: "feature", arg: { id: "winter", on: true }, label: t("station.pcTile.turnOn"), kind: "" }] },
  ].filter(Boolean);
}

/** Пункт чек-листа (ui/checklist.js: id, state, p) → тексты. */
function checkItem(i, t) {
  const base = `station.check.${i.id}.${i.state}`;
  const opt = (k) => (t.has(k) ? t(k, i.p) : null);
  return { id: i.id, state: i.state, title: t(`${base}.title`, i.p), detail: opt(`${base}.detail`), how: opt(`${base}.how`) || (i.state !== "ok" ? opt(`station.check.${i.id}.how`) : null) };
}

function serverTile(list, items, t) {
  const sum = checklist.summary(list), warns = items.filter((i) => i.state === "warn");
  const title = t("station.server.title");
  if (!list.length) return { id: "server", icon: "server", title, chip: { kind: "mute", text: "…" }, big: t("station.server.checking"), sub: t("station.server.checkingSub"), actions: [] };
  return { id: "server", icon: "server", title, chip: { kind: warns.length ? "warn" : "ok", text: t("station.common.ofTotal", { ok: sum.ok, total: sum.total }) },
    big: warns.length ? t("station.server.tips", { n: warns.length }) : t("station.server.ready"),
    sub: warns.length ? `${warns[0].title}${warns[0].detail ? `: ${warns[0].detail}` : ""}.` : t("station.server.readySub"),
    actions: [{ act: "section", arg: "server", label: t("station.server.checklist"), kind: "" }] };
}

const EVENT_ICON = { file: "file", update: "update", rdp: "rdp", link: "link", remote: "list", broadcast: "cast", info: "bell" };
/** Событие журнала → тексты: по ключу на текущем языке; старые записи (до языков) — как записаны. */
function eventText(e, t) {
  if (e.key && t.has(`${e.key}.title`)) return { title: t(`${e.key}.title`, e.params), body: t.has(`${e.key}.body`) ? t(`${e.key}.body`, e.params) : "" };
  return { title: e.title || "", body: e.body || "" };
}
function events(s, t) {
  const j = s.journal || { away: false, items: [] };
  return { title: t(j.away ? "station.events.away" : "station.events.recent"), empty: t("station.events.empty"),
    items: j.items.map((e) => ({ when: when(e.at, s.now, t), icon: EVENT_ICON[e.kind] || "bell", ...eventText(e, t),
      action: e.kind === "file" && e.path ? { act: "showFile", arg: e.path, label: t("station.common.showFile") } : null })) };
}

/** Функции, которые сейчас показываются: «Правила под RDP» — только в режиме сервера. */
const shownFeatures = (s) => FEATURES.filter((f) => !f.serverOnly || serverOn(s));

function featureCards(s, t) {
  const srv = serverOn(s);
  const isNew = Number.isFinite(s.since) && s.since > 0 && s.now - s.since < NEW_DAYS * 86400e3;
  const winterMode = WINTER_MODES.includes(s.server?.winterRdp) ? s.server.winterRdp : "eco";
  const extra = {
    clip: () => ({ pill: srv && { kind: "rdp", text: t(s.rules?.clipboardViaRdp ? "station.card.clipRdpNow" : "station.card.clipRdp") } }),
    files: () => ({ pill: srv && { kind: "ok", text: t("station.card.filesRdp") }, configure: s.features.files ? "files" : null }),
    sendToMac: () => ({ configure: s.features.sendToMac ? "files" : null }),
    autostart: () => (s.features.autostart && s.server?.autostartActive === false ? { pill: { kind: "warn", text: t("station.card.autostartBlocked") } } : {}),
    rdpRules: () => ({ configure: "server" }),
    updates: () => ({ configure: srv ? "server" : "params", note: t(`station.card.updates.${UPDATE_MODES.includes(s.update?.mode) ? s.update.mode : "night"}`) }),
    broadcast: () => ({ pill: srv && { kind: "warn", text: t("station.card.broadcastRdp") }, configure: s.features.broadcast ? "broadcast" : null }),
    remote: () => ({ kbd: s.remote?.hotkey || null, configure: s.features.remote ? "remote" : null }),
    ups: () => (s.features.ups && s.link?.paired && (s.power?.source || "unknown") === "unknown" && !s.power?.via ? { note: t("station.power.none") }
      : s.features.ups && s.upsAuto === "on" && !s.link?.paired ? { note: t("station.card.upsFound"), action: { act: "openPair", label: t("station.link.pair"), kind: "" } } : {}),
    winter: () => ({ pill: srv && { kind: "rdp", text: t(`station.card.winterRdp.${winterMode}`) }, configure: s.features.winter ? "winter" : null }),
  };
  const onlineName = s.link?.macs?.find((m) => m.online)?.name;
  return CATEGORIES.map((c) => ({
    id: c.id, title: t(c.id === "server" && !srv ? "station.cat.pc" : `station.cat.${c.id}`),
    note: c.id === "link" ? (onlineName ? t("station.common.online", { name: onlineName }) : t(s.link?.paired ? "station.common.macOffline" : "station.common.macNotPaired"))
      : isNew && FEATURES.some((f) => f.cat === c.id && f.isNew) ? t("station.common.new") : "",
    cards: shownFeatures(s).filter((f) => f.cat === c.id).map((f) => ({
      id: f.id, icon: f.icon, name: t(`station.feature.${f.id}.name`), desc: t(`station.feature.${f.id}.desc`), on: !!s.features[f.id], available: s.available?.[f.id] !== false,
      isNew: isNew && !!f.isNew, configure: f.configure || null, ...((extra[f.id] || (() => ({})))()),
    })),
  }));
}

function rulesRows(s, t) {
  const off = s.server?.rdpRules === false;
  const winterSel = { act: "setWinterRdp", value: s.server?.winterRdp || "eco", options: winterOptions(t) };
  const r = (k) => t(`station.rules.${k}`);
  return {
    off,
    rows: [
      { icon: "snow", name: t("station.feature.winter.name"), rdp: off ? r("asSet") : winterSel, away: off ? r("asSet") : r("hidden"), console: r("asSetLower"), dim: !s.features.winter },
      { icon: "clip", name: t("station.feature.clip.name"), rdp: r("clipRdp"), away: r("works"), console: r("worksLower"), dim: !s.features.clip },
      { icon: "cast", name: t("station.nav.broadcast"), rdp: r("asUsual"), away: r("broadcastAway"), console: r("asUsualLower"), dim: !s.features.broadcast },
      { icon: "globe", name: t("station.feature.links.name"), rdp: r("linksRdp"), away: r("linksAway"), console: r("linksConsole"), dim: !s.features.links },
      { icon: "bell", name: r("notifications"), rdp: r("notifyRdp"), away: r("notifyAway"), console: r("notifyConsole") },
    ],
  };
}

/** Раздел «Файлы» (§7.2, §7.3): приём с Mac, «Отправить на Mac», зона перетаскивания, что идёт сейчас, последние передачи. */
function filesView(s, t) {
  const f = s.files || {}, snd = f.sender || {}, p = f.progress || null;
  const on = !!s.features.sendToMac, paired = !!s.link?.paired;
  // Почему сейчас нельзя отправить (зона серая, строка под ней).
  const why = !on ? "off" : !paired ? "notPaired" : snd.online && !snd.accepts ? "oldMac" : null;
  let sending = null;
  if (snd.busy && p) {
    const pctN = p.total > 0 ? Math.min(100, Math.floor((p.bytes / p.total) * 100)) : 0;
    sending = { pct: pctN, waiting: !!p.waiting,
      line: p.waiting ? t("station.files.waiting") : t("station.files.sending", { name: p.name || "", n: p.index + 1, total: p.count, pct: pctN }),
      cancel: { act: "cancelSend", label: t("station.files.cancel"), kind: "g" } };
  }
  const recent = (s.journal?.items || []).filter((e) => e.kind === "file").slice(0, 6)
    .map((e) => ({ when: when(e.at, s.now, t), ...eventText(e, t), out: e.key === "station.ev.sent" || e.key === "station.ev.sentTo" }));
  return {
    toggles: [
      { id: "files", name: t("station.files.receive"), sub: t("station.files.receiveSub"), on: !!s.features.files },
      { id: "sendToMac", name: t("station.files.explorer"), sub: t("station.files.explorerSub"), on },
    ],
    drop: { enabled: !why && !snd.busy, line: why ? t(`station.files.why.${why}`) : snd.busy ? t("station.files.busy") : t(snd.online ? "station.files.dropSub" : "station.files.dropSubOffline") },
    sending, recent, empty: t("station.files.noRecent"),
  };
}

function navSections(s, t) {
  const l = s.link || { macs: [] };
  const out = !linkShown(s) ? [] : [{ id: "link", title: t("station.nav.link"), icon: "link", dot: l.paired ? (l.macs.some((m) => m.online) ? "ok" : "warn") : null }];
  if (s.features.files || s.features.sendToMac) {
    const p = s.files?.sender?.busy ? s.files?.progress : null;
    out.push({ id: "files", title: t("station.nav.files"), icon: "file", dot: p ? "ok" : null,
      tail: p && p.total > 0 && !p.waiting ? `${Math.min(100, Math.floor((p.bytes / p.total) * 100))} %` : "" });
  }
  if (s.features.remote) out.push({ id: "remote", title: t("station.nav.remote"), icon: "list" });
  if (s.features.broadcast) out.push({ id: "broadcast", title: t("station.nav.broadcast"), icon: "cast", dot: s.broadcast?.live ? "ok" : null, tail: s.broadcast?.live ? t("station.nav.live") : "" });
  if (s.features.winter) out.push({ id: "winter", title: t("station.nav.winter"), icon: "snow", tail: ["eco", "pause", "hide"].includes(s.rules?.winter) ? t(`station.nav.winter.${s.rules.winter}`) : "" });
  return out;
}

function sectionsView(s, t) {
  const l = s.link || { macs: [] };
  return {
    link: {
      macs: l.macs.map((m) => ({ name: m.name, online: !!m.online, line: m.online ? (m.rtt != null ? t("station.linkPage.onlineRtt", { ms: m.rtt }) : t("station.linkPage.online")) : t("station.linkPage.offline") })),
      paired: !!l.paired, problem: l.problem || null,
      toggles: ["clip", "files", "links"].map((id) => ({ id, name: t(`station.feature.${id}.name`), on: !!s.features[id] })),
      notes: [
        s.features.clip && s.rules?.clipboardViaRdp ? t("station.linkPage.noteClipRdp") : null,
        t("station.linkPage.noteLock"),
        s.features.files ? t("station.linkPage.noteFiles") : null,
      ].filter(Boolean),
    },
    files: filesView(s, t),
    remote: {
      hotkey: s.remote?.hotkey || "", hotkeyOk: s.remote?.hotkeyOk !== false, hasFile: !!s.remote?.hasFile, fileName: s.remote?.fileName || "",
      counts: s.remote?.counts || null,
    },
    broadcast: {
      live: !!s.broadcast?.live, open: !!s.broadcast?.open, blocked: !!s.rules?.broadcastBlocked,
      line: t(s.rules?.broadcastBlocked ? "station.broadcastPage.blocked" : s.broadcast?.live ? "station.broadcastPage.live" : s.broadcast?.open ? "station.broadcastPage.open" : "station.broadcastPage.closed"),
    },
    winter: {
      state: s.winter?.state || "off", lines: s.winter?.lines || [],
      line: ["running", "paused", "hidden", "off"].includes(s.winter?.state) ? t(`station.winterPage.${s.winter.state}`) : "",
      rdp: !serverOn(s) ? null : { act: "setWinterRdp", value: s.server?.winterRdp || "eco", options: winterOptions(t) },
    },
  };
}

/** Строка состояния: шапка трея, подсказка значка и чип «Обзора». */
function headline(s, list, t = i18n.translator(s?.lang)) {
  const l = s.link || { macs: [] };
  const online = l.macs.filter((m) => m.online);
  const warns = (list || []).filter((i) => i.state === "warn").length;
  const problems = [];
  if (l.unsaved) problems.push(t(l.unsaved === "unpair" ? "station.head.unpairNotSaved" : "station.head.linkNotSaved"));
  if (l.paired && !online.length) problems.push(t("station.common.macOffline"));
  if (s.update?.pending) problems.push(t("station.head.updateWaits", { v: s.update.pending }));
  const ok = !problems.length;
  const tail = online.length ? t("station.common.online", { name: online[0].name }) : l.paired || !linkShown(s) ? "" : t("station.common.macNotPaired");
  return { ok, warns, text: ok ? t("station.head.ok") : cap(problems[0]), tail };
}

/** Строки страницы (ui/page/station.js): ключи station.page.* как есть — страница подставляет {имя} сама. */
function pageStrings(t) {
  const out = {};
  for (const [k, v] of Object.entries(i18n.pageDict("station", t.lang).strings)) if (k.startsWith("station.page.")) out[k.slice(13)] = typeof v === "string" ? v : t(k);
  return out;
}

/** snapshot (ui/index.js) → модель страницы. */
function build(s) {
  const t = i18n.translator(s.lang);
  const srv = serverOn(s);
  const list = srv ? s.checklist || [] : [];
  const items = list.map((i) => checkItem(i, t));
  const head = headline(s, list, t);
  const shown = shownFeatures(s), onCount = shown.filter((f) => s.features[f.id]).length, total = shown.length;
  const sess = sessionInfo(s, t);
  const sum = checklist.summary(list);
  const subtitle = t("station.subtitle");
  return {
    lang: t.lang, langs: i18n.LANGS.map((id) => ({ id, title: i18n.NAMES[id] })),
    strings: pageStrings(t),
    theme: s.theme || "system",
    // Новая установка: вопрос вместо окна. Открыли по RDP — отмечен «Сервер».
    first: s.setup === "ask" ? { suggest: s.session?.kind === "rdp" ? "server" : "pc" } : null,
    app: { name: s.appName || "MU Station", version: s.version || "", subtitle },
    me: { name: s.host?.name || t("station.me.pc"), sub: [s.host?.os, Number.isFinite(s.host?.uptimeSec) ? t("station.me.up", { d: duration(s.host.uptimeSec, t) }) : null].filter(Boolean).join(" · ") },
    nav: { featuresTail: t("station.common.ofTotal", { ok: onCount, total }), server: srv, serverDot: head.warns ? "warn" : null, sections: navSections(s, t) },
    overview: {
      chip: { kind: head.ok ? "ok" : "warn", text: head.text },
      subtitle: [head.text, head.warns ? t("station.head.tips", { n: head.warns }) : null].filter(Boolean).join(" · "),
      tiles: [...(linkShown(s) ? [linkTile(s, t)] : pcTiles(s, t)), { id: "session", title: t("station.session.title"), ...sess, on: !!s.session && s.session.state !== "disconnected", actions: [{ act: "section", arg: "server", label: t("station.feature.rdpRules.name"), kind: "" }] },
        powerTile(s, t), loadTile(s, t), updateTile(s, t), serverTile(list, items, t)].filter((x) => srv || !["session", "load", "server"].includes(x.id)).filter((x) => x.id !== "power" || linkShown(s)),
      events: events(s, t),
    },
    features: { summary: `${t("station.features.on", { n: onCount })} · ${t("station.features.off", { n: total - onCount })}`, categories: featureCards(s, t) },
    server: {
      session: { ...sess, chips: [sess.chip, s.rules?.fromLinkedMac ? { kind: "ok", text: t("station.session.sameMac") } : null].filter(Boolean) },
      rules: rulesRows(s, t),
      updates: { value: s.update?.mode || "night", options: updateOptions(t, srv), pending: s.update?.pending || null },
      checklist: { title: list.length ? t("station.server.checklistCount", { ok: sum.ok, total: list.length }) : t("station.server.checklist"), items },
    },
    sections: sectionsView(s, t),
    params: {
      serverMode: srv, link: linkShown(s),
      autostart: { on: !!s.features.autostart, blocked: s.features.autostart && s.server?.autostartActive === false },
      updates: s.update?.mode || "night", theme: s.theme || "system", lang: t.lang,
      about: t(s.fresh ? "station.params.aboutNew" : "station.params.about", { app: s.appName || "MU Station", v: s.version || "", subtitle }),
    },
    tray: { tooltip: `${s.appName || "MU Station"} · ${head.text}${head.tail ? ` · ${head.tail}` : ""}` },
  };
}

module.exports = { build, headline, linkShown, duration, when, checkItem, eventText, UPDATE_OPTIONS, WINTER_RDP, UPDATE_MODES, WINTER_MODES };
