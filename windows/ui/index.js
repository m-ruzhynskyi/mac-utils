"use strict";
// Окно, трей и тосты MU Station (этап «Имя и дизайн»). Модули (link/, server/, winter/, remote/, трансляция в main.js)
// живут как раньше; здесь — то, что их показывает: снимок состояния → модель (view.js) → окно (window.js) и трей
// (tray-menu.js), каталог «Функции» (catalog.js), «Пока вас не было» (journal.js), тосты (toast.js), чек-лист (checklist.js).
// Действия из окна — только по именам из ACTIONS, аргументы проверяются здесь. Свой сбой модули не ломает.

const fs = require("fs");
const path = require("path");
const os = require("os");
const { createCatalog, FEATURES, THEMES } = require("./catalog");
const { Journal } = require("./journal");
const view = require("./view");
const checklist = require("./checklist");
const trayMenu = require("./tray-menu");
const { createStationWindow } = require("./window");
const { createToaster } = require("./toast");
const i18n = require("../i18n");
const { t } = i18n;

const LOAD_HISTORY = 120; // точек нагрузки (раз в 30 с) — час для графика «Нагрузка»
const CHECK_MS = 30 * 60_000; // чек-лист сервера перечитывается раз в 30 мин и по кнопке
const PUSH_MS = 30_000; // открытое окно обновляется раз в 30 с (нагрузка, время работы) и при любой смене

/** Внутри папки? (путь файла с Mac из журнала → «Показать файл» только для «Рабочий стол\С Mac»). */
function inside(base, file) {
  const rel = path.relative(path.resolve(String(base || "")), path.resolve(String(file || "")));
  return !!base && !!file && !!rel && !rel.startsWith("..") && !path.isAbsolute(rel);
}

/** «2 КБ», «1,5 МБ» — на языке интерфейса (десятичный знак — запятая у uk/ru, точка у en). */
function fmtSize(n, tr = i18n.translator("ru")) {
  const [v, unit] = n >= 1e9 ? [(n / 1e9).toFixed(1), "gb"] : n >= 1e6 ? [(n / 1e6).toFixed(1), "mb"] : n >= 1e3 ? [String(Math.round(n / 1e3)), "kb"] : [String(n), "b"];
  return tr(`station.size.${unit}`, { n: tr.lang === "en" ? v : v.replace(".", ",") });
}

/**
 * deps: { log, icon, trayIcons: { light, dark }, appName, version, prefs (StationPrefs), upgraded,
 *   link(), server(), winter(), remote(), screen: { enabled(), set(on), open(), close(), isOpen(), live() }, filesFolder(),
 *   quit(reason), logsFolder(), execFile (child_process.execFile — чек-лист и цвет панели задач, только чтение) }
 */
function init(electron, deps) {
  const { app, shell, nativeTheme } = electron;
  const log = deps.log || (() => {});
  const userData = deps.userData || app.getPath("userData");
  const prefs = deps.prefs;
  const journal = new Journal(path.join(userData, "station-events.json"));
  const mod = (name) => { try { return deps[name]?.() || null; } catch (_) { return null; } };
  const need = (name) => { const m = mod(name); if (!m) throw new Error(`${name}: нет модуля`); return m; };
  let tray = null, lastAuto = "night", facts = {}, list = [], disposed = false, awayFrom = prefs.data.seenAt || 0, hinted = false;
  const execFile = deps.execFile || require("child_process").execFile;
  const loadHistory = [];
  const timers = [];
  const every = (fn, ms) => { const t = setInterval(() => { try { fn(); } catch (e) { log(`ui: ${e && e.message}`); } }, ms); t.unref?.(); timers.push(t); };

  // ---------- каталог ----------
  const adapters = {
    links: { get: () => need("link").linkPrefs.enabled, set: (on) => need("link").linkPrefs.set(on) },
    autostart: { get: () => need("server").prefs.data.autostart, set: (on) => need("server").setAutostart(on) },
    rdpRules: { get: () => need("server").prefs.data.rdpRules !== false, set: (on) => need("server").setRdpRules(on) },
    updates: {
      get: () => need("server").prefs.data.updates !== "manual",
      // Выключили — «только вручную»; включили снова — тот режим, что был до выключения (ночью или в простое).
      set: (on) => {
        const s = need("server");
        if (!on && s.prefs.data.updates !== "manual") lastAuto = s.prefs.data.updates;
        s.setUpdateMode(on ? lastAuto : "manual");
      },
    },
    broadcast: { get: () => { if (!deps.screen) throw new Error("нет экрана"); return deps.screen.enabled(); }, set: (on) => deps.screen.set(on) },
    winter: { get: () => !!need("winter").settings.enabled, set: (on) => need("winter").setEnabled(on) },
  };
  const catalog = createCatalog(prefs, adapters, { log, onChange: (id, on) => {
    // Свои выключатели: модулю — применить (буфер, файлы, ДБЖ — MU Link; «Удалённые подключения» — клавиша и окна).
    if (["clip", "files", "ups"].includes(id)) mod("link")?.applyFeatures?.();
    if (id === "remote") mod("remote")?.setActive?.(on);
    refresh();
  } });
  const featureOn = (id) => catalog.isOn(id);

  // ---------- снимок ----------
  function linkState() {
    const l = mod("link");
    if (!l) return { macs: [], paired: false };
    let v = {};
    try { v = l.view?.() || {}; } catch (e) { log(`ui: связь: ${e && e.message}`); }
    return { macs: (v.macs || []).map((m) => ({ name: m.name, online: !!m.online, rtt: m.rtt ?? null })), paired: !!l.store?.hasPairs, problem: v.problem || null };
  }
  function remoteState() {
    const r = mod("remote");
    if (!r) return null;
    const d = r.settings?.data || {};
    let counts = null;
    try { const v = r.service.view(); counts = { favorites: v.sections.find((s) => s.kind === "favorites")?.records.length || 0, recents: v.sections.find((s) => s.kind === "recents")?.records.length || 0 }; } catch (_) {}
    return { hotkey: d.hotkey || "", hotkeyOk: r.hotkeyOk !== false, hasFile: !!d.file, fileName: d.file ? path.win32.basename(String(d.file)) : "", counts };
  }
  function snapshot() {
    const srv = mod("server"), w = mod("winter"), l = mod("link");
    const features = catalog.states(), available = Object.fromEntries(FEATURES.map((f) => [f.id, catalog.available(f.id)]));
    let uptimeSec = null; try { uptimeSec = Math.round(os.uptime()); } catch (_) {}
    let osName = facts.os || "";
    if (!osName) { try { osName = checklist.editionName(os.version(), os.release()); } catch (_) {} }
    return {
      now: Date.now(), lang: i18n.getLang(), appName: deps.appName, version: deps.version, theme: prefs.data.theme, since: prefs.data.since,
      host: { name: l?.store?.name || os.hostname(), os: osName, uptimeSec },
      features, available,
      link: linkState(),
      session: srv?.session || null, rules: srv?.rules || null,
      power: l && featureOn("ups") ? (() => { try { return l.power.power(); } catch (_) { return null; } })() : null,
      load: srv?.load || null, loadHistory: [...loadHistory],
      update: srv ? { pending: srv.planner?.pending?.version || null, mode: srv.prefs.data.updates } : { pending: null, mode: "night" },
      server: srv ? { autostartActive: srv.autostartActive?.() ?? null, winterRdp: srv.prefs.data.winterRdp, rdpRules: srv.prefs.data.rdpRules !== false } : {},
      checklist: list,
      broadcast: deps.screen ? { open: deps.screen.isOpen(), live: deps.screen.live() } : {},
      winter: w ? { state: w.state?.state || "off", lines: (() => { try { return w.statusLines?.() || []; } catch (_) { return []; } })() } : null,
      remote: remoteState(),
      journal: journal.view(awayFrom),
    };
  }
  const model = () => view.build(snapshot());

  // ---------- действия окна ----------
  const ACTIONS = {
    feature: (a) => (a && typeof a.id === "string" ? catalog.set(a.id, !!a.on) : false),
    installUpdate: () => { const s = mod("server"); if (s?.planner?.pending) s.installNow("«Обновить сейчас» в окне MU Station"); return true; },
    setUpdateMode: (m) => { if (!view.UPDATE_OPTIONS.some((o) => o.id === m)) return false; if (m !== "manual") lastAuto = m; need("server").setUpdateMode(m); return true; },
    setWinterRdp: (m) => { if (!view.WINTER_RDP.some((o) => o.id === m)) return false; need("server").setWinterRdp(m); return true; },
    setTheme: (th) => { if (!THEMES.includes(th)) return false; prefs.set({ theme: th }); win.setBackground(); return true; },
    // Язык — сразу, без перезапуска: окно, трей, тосты; старые окна перезагружаются (i18n.reloadOnChange).
    setLang: (l) => { if (!i18n.LANGS.includes(l)) return false; prefs.set({ lang: l }); if (i18n.setLang(l)) log(`ui: язык ${l}`); return true; },
    openPair: () => { need("link").openWindow(); return true; },
    openRemote: () => { if (!featureOn("remote")) return false; need("remote").openWindow(); return true; },
    openPalette: () => { if (!featureOn("remote")) return false; need("remote").openPalette(); return true; },
    openBroadcast: () => { if (!featureOn("broadcast")) return false; deps.screen.open(); return true; },
    openWinterSettings: () => { if (!featureOn("winter")) return false; need("winter").openSettings(); return true; },
    openFilesFolder: () => { const f = deps.filesFolder?.(); if (f && fs.existsSync(f)) shell.openPath(f); return true; },
    showFile: (p) => {
      const f = deps.filesFolder?.();
      if (typeof p !== "string" || !inside(f, p) || !fs.existsSync(p)) return false;
      shell.showItemInFolder(p); return true;
    },
    openLogs: () => { const d = deps.logsFolder?.(); if (d && fs.existsSync(d)) shell.openPath(d); return true; },
    refreshChecklist: () => { readChecklist(); return true; },
    quit: () => { deps.quit?.("«Выйти» в окне MU Station"); return true; },
  };
  async function act(name, arg) {
    if (!Object.hasOwn(ACTIONS, name)) return { ok: false, error: "action" };
    let ok = false;
    try { ok = !!(await ACTIONS[name](arg)); } catch (e) { log(`ui: действие ${name}: ${e && e.message}`); }
    refresh();
    return { ok, view: model() };
  }

  const win = createStationWindow(electron, { icon: deps.icon, theme: () => prefs.data.theme, view: model, act, onSessionEnd: deps.onSessionEnd,
    onClosed: () => {
      prefs.set({ seenAt: Date.now() }); awayFrom = prefs.data.seenAt;
      // Первое закрытие за запуск — подсказка: приложение не вышло, оно в трее (без записи в журнал).
      if (!hinted && tray) {
        hinted = true;
        toaster.show({ title: t("station.toast.inTray.title"), body: t(mod("link")?.store?.hasPairs ? "station.toast.inTray.bodyLinked" : "station.toast.inTray.body"), group: "MU Station", closeLabel: t("station.toast.close") });
      }
    } });

  // ---------- тосты и журнал ----------
  const sessionAway = () => mod("server")?.session?.state === "disconnected";
  const toaster = createToaster(electron, { log, theme: () => prefs.data.theme, canShow: () => !sessionAway(),
    onAction: (a) => { if (Object.hasOwn(ACTIONS, a.act)) act(a.act, a.arg); } });

  /**
   * Событие: в журнал всегда; тост — если сеанс подключён (тогда событие помечено «видели»).
   * notify({ key: "station.ev.…", params }, opts) — текст по ключу (журнал перерисуется на новом языке);
   * notify(title, body, opts) — готовый текст (tray.js, модули). opts.group и подписи кнопок — ключи словаря.
   */
  function notify(a, b, c) {
    const [ev, o] = a && typeof a === "object" ? [a, b || {}] : [{ title: String(a ?? ""), body: String(b ?? "") }, c || {}];
    const { kind = "info", group = "", actions = [], path: file, toast = true } = o;
    const text = ev.key ? view.eventText(ev, i18n.translator(i18n.getLang())) : { title: ev.title, body: ev.body || "" };
    const shown = toast && !sessionAway();
    journal.add({ kind, key: ev.key, params: ev.params, title: ev.key ? "" : text.title, body: ev.key ? "" : text.body, path: file, seen: shown });
    const tr = (k) => (t.has(k) ? t(k) : k);
    if (shown) toaster.show({ title: text.title, body: text.body, group: group ? `MU Station · ${tr(group)}` : "MU Station", closeLabel: t("station.toast.close"),
      actions: actions.map((x) => ({ ...x, label: tr(x.label) })) });
    refresh();
  }

  function fileReceived(f) {
    const name = String(f?.name || "") || t("station.ev.file.noName");
    notify({ key: "station.ev.file", params: { name, size: Number.isFinite(f?.size) ? ` · ${fmtSize(f.size, i18n.translator(i18n.getLang()))}` : "" } }, {
      kind: "file", group: "station.nav.link", path: f?.path,
      actions: [{ label: "station.common.openFolder", act: "openFilesFolder" }, ...(f?.path ? [{ label: "station.common.showFile", act: "showFile", arg: f.path }] : [])],
    });
  }

  /** Сеанс сменился (server/): RDP закрыли — в журнал, что стало с функциями. */
  function sessionChanged(s, before) {
    if (s?.state === "disconnected" && before && before.state !== "disconnected" && before.kind === "rdp") {
      const srv = mod("server");
      const w = srv?.prefs?.data?.rdpRules !== false && featureOn("winter"), c = featureOn("clip") && !!srv?.rules;
      journal.add({ kind: "rdp", key: `station.ev.rdpOff${w && c ? "WinterClip" : w ? "Winter" : c ? "Clip" : ""}` });
    }
    refresh();
  }

  // Первый запуск новой версии: «Обновлено до …» (или «Mac Utils Share теперь MU Station»).
  if (prefs.data.lastVersion && prefs.data.lastVersion !== deps.version) {
    journal.add({ kind: "update", key: "station.ev.updated", params: { v: String(deps.version || ""), old: prefs.data.lastVersion } });
  } else if (!prefs.data.lastVersion && deps.upgraded) {
    journal.add({ kind: "update", key: "station.ev.renamed", params: { v: String(deps.version || "") } });
  }
  if (prefs.data.lastVersion !== deps.version) prefs.set({ lastVersion: String(deps.version || "") });
  if (!prefs.data.since) prefs.set({ since: Date.now() }); // с этого дня — «новое» в «Функциях» (ui/view.js)

  // ---------- трей ----------
  const remoteOn = () => featureOn("remote") && mod("remote");
  const winterOn = () => featureOn("winter") && mod("winter");
  const groups = [
    { title: () => t("station.nav.link"), items: () => {
      const l = mod("link");
      if (!l) return [];
      const st = linkState(), rdp = featureOn("clip") && mod("server")?.rules?.clipboardViaRdp;
      const lines = st.macs.map((m) => ({ enabled: false, label: !m.online ? t("station.tray.macOffline", { name: m.name })
        : [m.name, m.rtt != null ? t("station.tray.ms", { n: m.rtt }) : null, rdp ? t("station.tray.clipRdp") : null].filter(Boolean).join(" · ") }));
      const ups = st.paired && featureOn("ups") ? [{ label: l.power.line(), enabled: false }] : [];
      return [...lines, { label: t("station.tray.pair"), click: () => l.openWindow() }, ...ups];
    } },
    { title: () => t("station.nav.remote"), items: () => (remoteOn() ? mod("remote").groupTrayItems() : []) },
    { title: () => [featureOn("broadcast") && deps.screen ? t("station.nav.broadcast") : null, winterOn() ? t("station.nav.winter") : null].filter(Boolean).join(" · "), items: () => {
      const out = [];
      if (featureOn("broadcast") && deps.screen) {
        out.push({ label: t("station.tray.screen"), type: "checkbox", checked: deps.screen.isOpen(), click: () => { if (deps.screen.isOpen()) deps.screen.close(); else deps.screen.open(); refresh(); } });
        if (mod("server")?.rules?.broadcastBlocked) out.push({ label: t("station.tray.broadcastBlocked"), enabled: false });
      }
      if (winterOn()) {
        const rw = mod("server")?.rules?.winter;
        // winter.trayItems() — [{ label: «Зима», submenu }]: берём подменю, иначе «Зима ›» вкладывалась дважды.
        const items = mod("winter").trayItems();
        const sub = items.length === 1 && items[0].submenu ? items[0].submenu : items;
        out.push({ label: ["eco", "pause", "hide"].includes(rw) ? t(`station.tray.winter.${rw}`) : t("station.nav.winter"), submenu: sub });
      }
      return out;
    } },
  ];
  const menu = trayMenu.build({
    headline: () => { const h = view.headline(snapshot(), list); return `${h.text}${h.tail ? ` · ${h.tail}` : ""}`; },
    open: () => win.open("overview"),
    groups,
    update: () => {
      const s = mod("server");
      if (!s?.planner?.pending) return null;
      const mode = view.UPDATE_MODES.includes(s.planner.mode) ? s.planner.mode : "night";
      return { pending: s.planner.pending.version, line: t(`station.tray.update.${mode}`, { v: s.planner.pending.version }), install: () => s.installNow("«Обновить сейчас» в трее") };
    },
    t,
    features: () => win.open("features"), params: () => win.open("params"), quit: () => deps.quit?.("«Выйти» в трее"),
  });
  function attachTray(t) { tray = t; refresh(); }

  // Значок трея под цвет панели задач: светлая панель — тёмный значок, тёмная — светлый (SystemUsesLightTheme, только чтение).
  let lightTaskbar = null;
  function readTaskbar() {
    if (process.platform !== "win32" || !deps.trayIcons) return;
    try {
      execFile("reg.exe", ["query", "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", "/v", "SystemUsesLightTheme"],
        { windowsHide: true, timeout: 3000 }, (err, out) => {
          const v = err ? null : checklist.parseReg(out, "SystemUsesLightTheme");
          const light = v === 1;
          if (light !== lightTaskbar) { lightTaskbar = light; tray?.setIcon?.(light ? deps.trayIcons.light : deps.trayIcons.dark); }
        });
    } catch (_) {}
  }
  const trayIcon = () => (deps.trayIcons ? deps.trayIcons.dark : deps.icon);

  // ---------- обновление ----------
  // Меню трея — сразу (галочки и строки состояния не должны отставать от клика); окно и подсказка — не чаще 5 раз в секунду.
  let pending = null;
  function refresh() {
    if (disposed) return;
    try { tray?.refresh?.(); } catch (_) {}
    if (pending) return;
    pending = setTimeout(() => {
      pending = null;
      if (disposed) return;
      try {
        const m = model();
        win.push(m);
        tray?.setToolTip?.(m.tray.tooltip);
      } catch (e) { log(`ui: модель: ${e && e.message}`); }
    }, 200);
    pending.unref?.();
  }

  function readChecklist() {
    checklist.readFacts({ execFile, autostart: () => mod("server")?.autostartActive?.() ?? null })
      .then((f) => { facts = f; list = checklist.items(f); refresh(); })
      .catch((e) => log(`ui: чек-лист: ${e && e.message}`));
  }

  every(() => {
    const cpu = mod("server")?.load?.cpu;
    loadHistory.push(Number.isFinite(cpu) ? cpu : null);
    if (loadHistory.length > LOAD_HISTORY) loadHistory.shift();
    if (win.isOpen()) refresh();
  }, PUSH_MS);
  every(readChecklist, CHECK_MS);
  setTimeout(readChecklist, 3000).unref?.();
  readTaskbar();
  try { nativeTheme?.on?.("updated", () => { readTaskbar(); win.setBackground(); refresh(); }); } catch (_) {}
  // Язык сменился (setLang здесь или в main): трей и окно — сразу; окнам с preload — «i18n:changed».
  const offLang = i18n.onChange(() => { try { tray?.refresh?.(); } catch (_) {} i18n.broadcast(electron.BrowserWindow); refresh(); });

  return {
    catalog, featureOn, journal, prefs, menu, trayIcon, attachTray, refresh, notify, fileReceived, sessionChanged,
    open: (section) => win.open(section), isOpen: () => win.isOpen(), model,
    dispose() { disposed = true; offLang(); timers.forEach(clearInterval); clearTimeout(pending); toaster.dispose(); win.dispose(); },
  };
}

module.exports = { init, inside, fmtSize };
