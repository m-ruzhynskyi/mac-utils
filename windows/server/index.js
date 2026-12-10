"use strict";
// Этап «Сервер»: ПК работает 24/7, человек заходит на него по RDP с Mac. Здесь всё, что для этого нужно Share:
//   • автозапуск при входе в Windows (по умолчанию вкл, галочка в трее);
//   • сеанс Windows (session.js) и правила под RDP (rules.js) — «Зима», общий буфер, трансляция;
//   • тихие обновления без окон (updates.js);
//   • нагрузка ПК для Mac (load.js) и поля `status` MU Link §6.6;
//   • подтверждение «Выйти» своим окном (quit.js), без системных диалогов.
// По образцу link/ и winter/: init(electron, options) → { trayItems, extraStatus, … }. Свой сбой Share не ломает.
// Выбор — %APPDATA%\Mac Utils Share\server.json.

const fs = require("fs");
const path = require("path");
const sessionMod = require("./session");
const rules = require("./rules");
const { UpdatePlanner, MODES } = require("./updates");
const { LoadSampler } = require("./load");
const quit = require("./quit-window");

const DEFAULTS = { autostart: true, updates: "night", winterRdp: "eco" };
const AUTOSTART_ARG = "--autostart";
const TICK_MS = 60_000; // проверка «пора ставить обновление»
const LOAD_MS = 30_000; // нагрузка — раз в 30 с (как `status`)
const RETRY_INSTALL_MS = 30 * 60_000; // тихая установка не завершила Share (файл не прошёл проверку) — снова не раньше
const QUIET_START_MS = 30 * 60_000; // перезапуск после тихой установки — без главного окна, если пришёл за это время
const LOGIN_NAME = "Mac Utils Share"; // имя записи Run (её же убирает удаление — installer/autostart.nsh)

class ServerPrefs {
  constructor(file) {
    this.file = file || null;
    this.data = { ...DEFAULTS };
    this.existed = !!this.file && fs.existsSync(this.file);
    if (this.file) {
      try {
        const d = JSON.parse(fs.readFileSync(this.file, "utf8"));
        if (typeof d.autostart === "boolean") this.data.autostart = d.autostart;
        if (MODES.includes(d.updates)) this.data.updates = d.updates;
        if (rules.WINTER_RDP.includes(d.winterRdp)) this.data.winterRdp = d.winterRdp;
        if (Number.isFinite(d.quietStartUntil)) this.data.quietStartUntil = d.quietStartUntil;
      } catch (_) {}
    }
  }

  set(patch) {
    this.data = { ...this.data, ...patch };
    if (this.file) { try { fs.writeFileSync(this.file, JSON.stringify(this.data)); } catch (_) {} }
  }
}

/** Share запущен автозапуском Windows (не человеком): главное окно не открываем. */
const launchedAtLogin = (argv = process.argv) => argv.includes(AUTOSTART_ARG);

/**
 * Перезапуск после тихой установки (её ставит сам Share, ночью или в простое): главное окно тоже не открываем — утром
 * человек по RDP не должен найти окно, которое не открывал. Флаг одноразовый и живёт QUIET_START_MS.
 */
function consumeQuietStart(userData, now = Date.now()) {
  const prefs = new ServerPrefs(path.join(userData, "server.json"));
  const until = prefs.data.quietStartUntil;
  if (!Number.isFinite(until)) return false;
  delete prefs.data.quietStartUntil;
  prefs.set({});
  return now <= until;
}

/**
 * Автозапуск при входе в Windows: только у установленного Share (не у electron.exe в разработке). Ставится при первом
 * запуске и при смене галочки — не при каждом запуске: иначе выключенный в «Диспетчере задач» Share включался бы снова.
 */
function applyAutostart(app, on, { log = () => {}, platform = process.platform } = {}) {
  if (platform !== "win32" || !app.isPackaged || typeof app.setLoginItemSettings !== "function") return false;
  try {
    app.setLoginItemSettings({ openAtLogin: !!on, enabled: !!on, name: LOGIN_NAME, path: process.execPath, args: [AUTOSTART_ARG] });
    return true;
  } catch (e) { log(`server: автозапуск не применён: ${e && e.message}`); return false; }
}

const UPDATE_LABELS = { night: "Ночью (03:00–06:00)", idle: "Когда никто не работает", manual: "Только вручную" };
const WINTER_LABELS = { eco: "Эко: 30 к/с, без звука", normal: "Как обычно", pause: "Пауза" };

/**
 * options: { userData, log, helper, spawn, exists, peers(), broadcasting(), onRules(rules, session), onStatusChange(),
 *   onTrayChange(), install(version), quitNow(reason), linked(), icon, timers }
 */
function init(electron, options = {}) {
  const { app, powerMonitor } = electron;
  const log = options.log || (() => {});
  const userData = options.userData || app.getPath("userData");
  const prefs = new ServerPrefs(path.join(userData, "server.json"));
  const now = options.now || Date.now;
  const planner = new UpdatePlanner({ mode: prefs.data.updates, now });
  const sampler = new LoadSampler(options.loadDeps);
  const timers = [];
  const every = (fn, ms) => { const t = setInterval(() => { try { fn(); } catch (e) { log(`server: ${e && e.message}`); } }, ms); t.unref?.(); timers.push(t); };
  const idleSec = () => { try { const v = powerMonitor?.getSystemIdleTime?.(); return Number.isFinite(v) ? v : null; } catch (_) { return null; } };
  const peers = () => { try { return options.peers?.() || []; } catch (_) { return []; } };

  let session = null;
  let current = rules.decide(null);
  let load = sampler.sample();
  let lastStatusKey = null;
  let disposed = false;
  let attempted = null; // { version, at } — последняя тихая установка

  if (!prefs.existed) {
    applyAutostart(app, prefs.data.autostart, { log });
    prefs.set({});
    log(`server: первый запуск — автозапуск ${prefs.data.autostart ? "вкл" : "выкл"}`);
  }

  // Ключ «важной» смены для Mac (§6.6): сеанс, буфер через RDP, скачанное обновление — status сразу.
  const statusKey = () => JSON.stringify([session?.kind, session?.state, current.clipboardViaRdp, current.fromLinkedMac, planner.pending?.version]);
  const pushIfChanged = () => {
    const key = statusKey();
    if (key === lastStatusKey) return;
    lastStatusKey = key;
    try { options.onStatusChange?.(); } catch (_) {}
  };

  function evaluate(why) {
    if (disposed) return;
    const next = rules.decide(session, { peers: peers(), prefs: prefs.data });
    const changed = JSON.stringify(next) !== JSON.stringify(current);
    current = next;
    if (changed) {
      const by = rules.linkMatch(session, peers());
      log(`server: правила (${why}): зима ${next.winter}, буфер через RDP ${next.clipboardViaRdp ? "да" : "нет"}, трансляция ${next.broadcastBlocked ? "не начинается" : "можно"}${by ? `, RDP с этого Mac (совпал ${by === "address" ? "адрес" : "имя"})` : next.remote ? ", RDP не с Mac на связи" : ""}`);
      try { options.onRules?.(next, session); } catch (e) { log(`server: правила не применены: ${e && e.message}`); }
      try { options.onTrayChange?.(); } catch (_) {}
    }
    pushIfChanged();
  }

  const watcher = sessionMod.watchSession(options.spawn || require("child_process").spawn, (s) => {
    session = s;
    log(`server: ${sessionMod.describe(s)}`);
    evaluate("сеанс");
    try { options.onTrayChange?.(); } catch (_) {}
  }, { helper: options.helper, exists: options.exists, log });

  every(() => { load = sampler.sample(); }, LOAD_MS);
  function tick() {
    if (!planner.tick({ session, broadcasting: !!options.broadcasting?.(), idleSec: idleSec() })) return;
    const version = planner.pending?.version, t = now();
    // Установка не завершила Share (файл не прошёл проверку и т. п.) — не долбить каждую минуту (ревью #273).
    if (attempted && attempted.version === version && t - attempted.at < RETRY_INSTALL_MS) return;
    attempted = { version, at: t };
    prefs.set({ quietStartUntil: t + QUIET_START_MS });
    installNow("тихо, никто не работает");
  }
  every(tick, options.tickMs || TICK_MS);

  function installNow(how) {
    const version = planner.pending?.version;
    if (!version) return;
    log(`server: ставлю обновление ${version} (${how})`);
    try { options.install?.(version); } catch (e) { log(`server: обновление не поставлено: ${e && e.message}`); }
  }

  function setUpdate(info) {
    planner.setPending(info);
    if (planner.pending) log(`server: скачано обновление ${planner.pending.version} — ${planner.line()}`);
    try { options.onTrayChange?.(); } catch (_) {}
    pushIfChanged();
  }

  function extraStatus() {
    return {
      session: rules.statusSession(session, current, idleSec()) || undefined,
      load,
      update: planner.status(),
    };
  }

  // ---------- трей ----------
  const radio = (labels, value, onPick) => Object.entries(labels).map(([key, label]) => ({ label, type: "radio", checked: value === key, click: () => onPick(key) }));
  function trayItems() {
    const items = [{ label: sessionMod.describe(session), enabled: false }];
    if (current.clipboardViaRdp) items.push({ label: "Буфер переносит RDP — общий буфер MU Link на паузе", enabled: false });
    if (current.broadcastBlocked) items.push({ label: "Трансляция: подключите RDP", enabled: false });
    const line = planner.line();
    if (line) items.push({ label: line, enabled: false }, { label: "Обновить сейчас", click: () => installNow("«Обновить сейчас» в трее") });
    items.push(
      { label: "Запускать при входе в Windows", type: "checkbox", checked: prefs.data.autostart, click: () => {
        prefs.set({ autostart: !prefs.data.autostart });
        applyAutostart(app, prefs.data.autostart, { log });
        log(`server: автозапуск ${prefs.data.autostart ? "вкл" : "выкл"}`);
        options.onTrayChange?.();
      } },
      { label: "Обновления", submenu: radio(UPDATE_LABELS, prefs.data.updates, (mode) => {
        prefs.set({ updates: mode }); planner.setMode(mode);
        log(`server: обновления — ${mode}`);
        options.onTrayChange?.(); options.onStatusChange?.(); // status.update.when — Mac видит новый режим сразу
      }) },
      { label: "Зима в RDP", submenu: radio(WINTER_LABELS, prefs.data.winterRdp, (mode) => {
        prefs.set({ winterRdp: mode });
        log(`server: зима в RDP — ${mode}`);
        evaluate("настройка");
        options.onTrayChange?.();
      }) },
    );
    return items;
  }

  // ---------- выход ----------
  // Связан Mac — сначала своё окно: «Mac потеряет связь». Не связан — выход сразу.
  function requestQuit(reason) {
    let linked = false;
    try { linked = !!options.linked?.(); } catch (_) {}
    if (!linked) return options.quitNow?.(reason);
    quit.confirm(electron, { icon: options.icon, log, onQuit: () => options.quitNow?.(reason) });
  }

  return {
    prefs, planner,
    get session() { return session; },
    get rules() { return current; },
    refresh: () => evaluate("MU Link"),
    setUpdate, installNow, extraStatus, trayItems, requestQuit, tick,
    dispose() { disposed = true; timers.forEach(clearInterval); watcher.stop(); quit.close(); },
  };
}

module.exports = { init, ServerPrefs, applyAutostart, launchedAtLogin, consumeQuietStart, AUTOSTART_ARG, LOGIN_NAME, RETRY_INSTALL_MS, QUIET_START_MS, DEFAULTS, UPDATE_LABELS, WINTER_LABELS };
