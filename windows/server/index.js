"use strict";
// Этап «Сервер»: ПК работает 24/7, человек заходит на него по RDP с Mac. Здесь всё, что для этого нужно MU Station:
//   • автозапуск при входе в Windows (по умолчанию вкл, выключатель в «Параметрах»; autostart.js);
//   • сеанс Windows (session.js) и правила под RDP (rules.js) — «Зима», общий буфер, трансляция;
//   • тихие обновления без окон (updates.js);
//   • нагрузка ПК для Mac (load.js) и поля `status` MU Link §6.6;
//   • подтверждение «Выйти» своим окном (quit.js), без системных диалогов.
// По образцу link/ и winter/: init(electron, options) → { extraStatus, set…, … }. Свой сбой приложение не ломает.
// Настройки показывает окно MU Station (ui/: «Сервер и RDP», «Параметры», «Функции»).
// Выбор — %APPDATA%\Mac Utils Share\server.json (папка настроек осталась прежней после переименования, main.js).

const fs = require("fs");
const path = require("path");
const sessionMod = require("./session");
const rules = require("./rules");
const { UpdatePlanner, MODES } = require("./updates");
const { LoadSampler } = require("./load");
const quit = require("./quit-window");
const autostart = require("./autostart");
const { wolInfo } = require("./wol");
const { applyAutostart, launchedAtLogin, AUTOSTART_ARG, LOGIN_NAME } = autostart;

// rdpRules — «Правила под RDP» в каталоге «Функции»: выключены — под RDP всё как в консоли (зима как обычно, общий буфер
// MU Link не встаёт на паузу). Трансляция в отключённом сеансе не начинается и тогда: экрана просто нет.
const DEFAULTS = { autostart: true, updates: "night", winterRdp: "eco", rdpRules: true };
const TICK_MS = 60_000; // проверка «пора ставить обновление»
const LOAD_MS = 30_000; // нагрузка — раз в 30 с (как `status`)
const RETRY_INSTALL_MS = 30 * 60_000; // тихая установка не завершила Share (файл не прошёл проверку) — снова не раньше
const QUIET_START_MS = 30 * 60_000; // перезапуск после тихой установки — без главного окна, если пришёл за это время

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
        if (typeof d.rdpRules === "boolean") this.data.rdpRules = d.rdpRules;
        if (Number.isFinite(d.quietStartUntil)) this.data.quietStartUntil = d.quietStartUntil;
      } catch (_) {}
    }
  }

  set(patch) {
    this.data = { ...this.data, ...patch };
    if (this.file) { try { fs.writeFileSync(this.file, JSON.stringify(this.data)); } catch (_) {} }
  }
}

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

const UPDATE_LABELS = { night: "Ночью, 03:00–06:00", idle: "Сразу, когда никто не подключён", manual: "Только вручную" };
const WINTER_LABELS = { eco: "Эко: 30 к/с, без звука и сияния", normal: "Как обычно", pause: "Пауза" };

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

  // Первый запуск — поставить автозапуск. Обновление с 1.3.x: server.json уже есть, запись Run та же — не трогаем.
  if (!prefs.existed) {
    applyAutostart(app, prefs.data.autostart, { log });
    log(`server: первый запуск — автозапуск ${prefs.data.autostart ? "вкл" : "выкл"}`);
  }
  if (!prefs.existed) prefs.set({});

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
    const before = session;
    session = s;
    log(`server: ${sessionMod.describe(s)}`);
    try { options.onSession?.(s, before); } catch (_) {}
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

  function safeWol() { try { return (options.wolInfo || wolInfo)(); } catch (_) { return null; } }

  function extraStatus() {
    return {
      session: rules.statusSession(session, current, idleSec()) || undefined,
      load,
      update: planner.status(),
      // §6.7: адаптер для «Разбудить ПК»; сбой чтения адаптеров — без поля.
      wol: safeWol() || undefined,
    };
  }

  // ---------- настройки (окно MU Station: «Параметры», «Сервер и RDP», «Функции») ----------
  const changed = () => { try { options.onTrayChange?.(); } catch (_) {} };
  function setAutostart(on) {
    prefs.set({ autostart: !!on });
    applyAutostart(app, prefs.data.autostart, { log });
    log(`server: автозапуск ${prefs.data.autostart ? "вкл" : "выкл"}`);
    changed();
  }
  function setUpdateMode(mode) {
    if (!MODES.includes(mode)) return;
    prefs.set({ updates: mode }); planner.setMode(mode);
    log(`server: обновления — ${mode}`);
    changed(); options.onStatusChange?.(); // status.update.when — Mac видит новый режим сразу
  }
  function setWinterRdp(mode) {
    if (!rules.WINTER_RDP.includes(mode)) return;
    prefs.set({ winterRdp: mode });
    log(`server: зима в RDP — ${mode}`);
    evaluate("настройка");
    changed();
  }
  function setRdpRules(on) {
    prefs.set({ rdpRules: !!on });
    log(`server: правила под RDP ${on ? "вкл" : "выкл"}`);
    evaluate("настройка");
    changed();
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
    get load() { return load; },
    setUpdate, installNow, extraStatus, requestQuit, tick, setAutostart, setUpdateMode, setWinterRdp, setRdpRules,
    autostartActive: () => autostart.autostartActive(app),
    dispose() { disposed = true; timers.forEach(clearInterval); watcher.stop(); quit.close(); },
  };
}

module.exports = { init, ServerPrefs, applyAutostart, launchedAtLogin, consumeQuietStart, AUTOSTART_ARG, LOGIN_NAME,
  RETRY_INSTALL_MS, QUIET_START_MS, DEFAULTS, UPDATE_LABELS, WINTER_LABELS };
