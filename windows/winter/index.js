"use strict";
// «Зима» в MU Station для Windows: снег, сугробы на окнах и панели задач, гирлянда по верху экрана.
// По образцу link/ и remote/: init(electron, options) → { trayItems, setBroadcasting, dispose }. Свой сбой не ломает
// трансляцию: main.js поднимает модуль в try/catch, а всё внутри ловит свои ошибки.
// По умолчанию выключена: пока выключена, нет ни окон, ни помощника, ни таймеров.
// Оверлей — прозрачное окно на каждый монитор, сквозь него кликается, исключено из захвата (setContentProtection) —
// зрители трансляции зимы не видят. Исключение проверяет mu-audio.exe (protect, как у окна меток): не подтвердилось —
// на время трансляции оверлей этого монитора прячется.
// Рамки окон даёт mu-winter.exe (native/mu-winter.cpp): только прямоугольники, номера процессов и имена exe.
const path = require("path");
const fs = require("fs");
const { spawn, execFile } = require("child_process");
const { defaultWinterSettings, normalizeWinterSettings, applyAtmosphere } = require("./core/settings");
const { winterState, effectivePerformance } = require("./core/policy");
const { SnowField } = require("./core/snow");
const { WinterConstants: C } = require("./core/constants");
const { WinterRandom } = require("./core/random");
const geometry = require("./geometry");
const { winterMenu } = require("./menu");
const { JsonFile, normalizeScene } = require("./store");
const { GUEST_KINDS } = require("./core/guests");
const { GLOW_KINDS } = require("./core/glow");
const { createWallpapers, neededSize } = require("./wallpaper");
const WALLPAPER_IDS = require("./wallpapers").list.map((w) => w.id);
const i18n = require("../i18n");
const { t } = i18n;
/** Вкладки окна настроек по id; старые русские имена (из прежних вызовов openSettings) — тоже понимаем. */
const SETTINGS_TABS = ["snow", "lights", "guests", "glow", "sound", "wallpaper", "displays", "general"];
const LEGACY_TABS = { "Снег": "snow", "Огни": "lights", "Гости": "guests", "Сияющие": "glow", "Звук": "sound", "Обои": "wallpaper", "Мониторы": "displays", "Общее": "general" };

const EXCLUDE_FROM_CAPTURE = 0x11;
const RESTART_MS = [1000, 5000, 30000]; // помощник упал — перезапуск с паузой; после трёх подряд — раз в 30 с
/** Причины паузы, при которых оверлей прячется совсем (игра, блокировка): снег поверх игры не нужен даже неподвижным. */
const HIDE_REASONS = new Set(["fullscreen", "screenLocked", "rdpDisconnected"]);
const VERIFY_MS = 15000; // перепроверка исключения из захвата (как у окна меток): setIgnoreMouseEvents может сбросить стиль окна
const CRASH_MS = [2000, 10000, 30000, 120000]; // рендерер оверлея упал — пересоздание с растущей паузой

/**
 * options: { log?, helper (mu-audio.exe), winterHelper (mu-winter.exe), userData?, onTrayChange?, icon?, trayExtras? }
 * Для тестов: spawn, execFile, exists — подмена запуска помощников и проверки файлов.
 */
function init(electron, options = {}) {
  const { app, BrowserWindow, screen, ipcMain, powerMonitor, systemPreferences, nativeTheme } = electron;
  const log = typeof options.log === "function" ? options.log : () => {};
  const userData = options.userData || app.getPath("userData");
  const audioHelper = options.helper;
  const winterHelper = options.winterHelper;
  const spawnFn = options.spawn || spawn, execFn = options.execFile || execFile;
  const has = options.exists || ((file) => { try { return !!file && fs.existsSync(file); } catch (_) { return false; } });

  const settings = new JsonFile(path.join(userData, "winter-settings.json"), normalizeWinterSettings);
  const scene = new JsonFile(path.join(userData, "winter-scene.json"), normalizeScene);
  const cond = { onBattery: false, lowPowerMode: false, reduceMotion: false, screenLocked: false, frontmostExe: null, broadcasting: false, broadcastAudio: false, micBusy: false, sunshine: false,
    fullscreenApp: false, fullscreenList: null };
  const overlays = new Map(); // ключ дисплея → { win, display, phys, ready, protected, hwnd, mouse, counts }
  let altWanted = null, altDown = false, micWanted = null, idleSent = null, curWanted = null;
  const crashes = new Map(); // монитор → { n, at }: сколько раз подряд падал рендерер оверлея
  let verifyTimer = null; // Alt и микрофон: что последним попросили у помощника
  // Гости (этап 4) и сияющие звери (этап 5) приходят сами: раз в интервал ±20 %, первый — через first[0]…first[1]
  // интервала (гости 40–70 %, звери 50–80 % — как на Mac).
  // Пауза, выключено или некого звать — таймера нет.
  function visits(seed, want, minutes, come, first = [0.4, 0.7]) {
    const rng = new WinterRandom(seed);
    let timer = null, next = null;
    const stop = () => { clearTimeout(timer); timer = null; next = null; };
    function schedule() {
      if (!want()) { stop(); return; }
      if (timer) return;
      const now = Date.now();
      if (next == null) next = now + minutes() * 60000 * (first[0] + (first[1] - first[0]) * rng.next());
      timer = setTimeout(safe(() => {
        timer = null;
        if (want()) come(rng);
        next = Date.now() + minutes() * 60000 * (0.8 + 0.4 * rng.next());
        schedule();
      }), Math.max(1000, next - now));
      timer.unref?.();
    }
    return { schedule, stop };
  }
  const running = () => state.state === "running";
  const guestVisits = visits(4711, () => running() && settings.data.guestsAuto && settings.data.guestKinds.length > 0,
    () => settings.data.guestInterval, (rng) => { const k = settings.data.guestKinds; callGuest(k[Math.floor(rng.next() * k.length) % k.length]); });
  const glowVisits = visits(7919, () => running() && cond.session !== "eco" && settings.data.glowAuto && settings.data.glowKinds.length > 0,
    () => settings.data.glowInterval, (rng) => { const k = settings.data.glowKinds; callGlow(k[Math.floor(rng.next() * k.length) % k.length]); }, [0.5, 0.8]);
  let state = { state: "off" };
  let helper = null, helperBuf = "", restarts = 0, restartTimer = null, lastPayload = null;
  let protecting = null; // последнее применённое wantProtect() — syncProtection трогает окна только при смене
  let settingsWindow = null;
  let disposed = false;
  const listeners = [];

  const on = (emitter, event, fn) => { try { emitter?.on?.(event, fn); listeners.push([emitter, event, fn]); } catch (_) {} };
  const safe = (fn) => (...args) => { try { return fn(...args); } catch (e) { log(`winter: ошибка ${e && e.message}`); return undefined; } };

  // ---------- условия ----------
  const readReduceMotion = () => { try { return !!systemPreferences?.getAnimationSettings?.().prefersReducedMotion; } catch (_) { return false; } };
  const readBattery = () => { try { return !!powerMonitor?.isOnBatteryPower?.(); } catch (_) { return false; } };
  cond.onBattery = readBattery();
  cond.reduceMotion = readReduceMotion();
  on(powerMonitor, "on-battery", safe(() => { cond.onBattery = true; refresh(); }));
  on(powerMonitor, "on-ac", safe(() => { cond.onBattery = false; refresh(); }));
  on(powerMonitor, "lock-screen", safe(() => { cond.screenLocked = true; refresh(); }));
  on(powerMonitor, "unlock-screen", safe(() => { cond.screenLocked = false; refresh(); }));
  on(powerMonitor, "suspend", safe(() => { cond.screenLocked = true; refresh(); }));
  on(powerMonitor, "resume", safe(() => { cond.screenLocked = false; refresh(); }));
  // «Анимация в Windows» и тема меняются в Параметрах — Electron сообщает через nativeTheme.updated.
  on(nativeTheme, "updated", safe(() => { cond.reduceMotion = readReduceMotion(); refresh(); }));
  for (const ev of ["display-added", "display-removed", "display-metrics-changed"]) on(screen, ev, safe(() => refresh()));

  // ---------- главная развилка ----------
  const refresh = safe(() => {
    if (disposed) return;
    const s = settings.data;
    const next = winterState(s, cond);
    const changed = JSON.stringify(next) !== JSON.stringify(state);
    state = next;
    if (state.state === "off") { stopHelper(); closeOverlays(); }
    else {
      startHelper();
      syncOverlays();
    }
    if (changed) { log(`winter: ${state.state}${state.reason ? ` (${state.reason})` : ""}`); options.onTrayChange?.(); }
    guestVisits.schedule(); glowVisits.schedule();
    sendIdle();
    scheduleVerify();
    syncSound();
    sendSettingsView();
  });

  // ---------- оверлеи ----------
  const physOf = (d) => screen.dipToScreenRect(null, d.bounds);
  const hwndOf = (win) => { const h = win.getNativeWindowHandle(); return String(h.length >= 8 ? h.readBigUInt64LE(0) : h.readUInt32LE(0)); };
  const dark = () => { try { return !!nativeTheme.shouldUseDarkColors; } catch (_) { return false; } };

  function wantedDisplays() {
    const s = settings.data;
    if (state.state === "paused" && HIDE_REASONS.has(state.reason)) return [];
    // Полный экран — только на своём мониторе: игра на одном экране не убирает зиму с других.
    return screen.getAllDisplays().filter((d) => !s.disabledDisplays.includes(geometry.displayKey(d))
      && (s.overFullscreen || !geometry.coveredBy(cond.fullscreenList, physOf(d))));
  }

  function syncOverlays() {
    const want = new Map(wantedDisplays().map((d) => [geometry.displayKey(d), d]));
    for (const [key, o] of overlays) if (!want.has(key)) closeOverlay(key, o);
    for (const [key, d] of want) {
      const o = overlays.get(key);
      if (!o) createOverlay(key, d);
      else {
        const moved = JSON.stringify(o.display.bounds) !== JSON.stringify(d.bounds) || o.display.scaleFactor !== d.scaleFactor;
        o.display = d; o.phys = physOf(d);
        if (moved && o.ready) placeOverlay(o);
        applyVisibility(o);
      }
    }
    const caps = flakeCaps();
    for (const o of overlays.values()) {
      sendConfig(o, caps);
      if (o.mouse && state.state !== "running") setMouse(o, false); // на паузе фигуры мышь не ловят
    }
    sendIgnore();
    sendAltWanted();
    sendMicWanted();
    sendIdle();
  }

  /** Зима на паузе — помощник опрашивает окна реже (500 мс вместо 16 мс). */
  function sendIdle() {
    const idle = state.state !== "running";
    if (!helper || idle === idleSent) return;
    idleSent = idle;
    try { helper.stdin.write(`idle ${idle ? 1 : 0}\n`); } catch (_) {}
  }

  function createOverlay(key, display) {
    const win = new BrowserWindow({
      ...display.bounds,
      show: false, transparent: true, frame: false, resizable: false, movable: false, focusable: false, minimizable: false, maximizable: false,
      skipTaskbar: true, hasShadow: false, alwaysOnTop: true, enableLargerThanScreen: true, backgroundColor: "#00000000",
      title: "MU Station · Зима",
      webPreferences: { contextIsolation: true, sandbox: true, nodeIntegration: false, backgroundThrottling: false, spellcheck: false,
        preload: path.join(__dirname, "overlay-preload.js") },
    });
    const o = { key, win, display, phys: physOf(display), ready: false, protected: null, hwnd: null, mouse: false, counts: { snowmen: 0, trees: 0, total: 0, guests: 0, glow: 0 } };
    overlays.set(key, o);
    win.setAlwaysOnTop(true, "screen-saver");
    setMouse(o, false);
    if (wantProtect()) win.setContentProtection(true);
    win.on("closed", () => { if (overlays.get(key) === o) overlays.delete(key); sendIgnore(); syncSound(); });
    // Рендерер упал — оверлей пересоздаётся с растущей паузой (2 с, 10 с, 30 с, потом раз в 2 мин); спокойная минута — счёт заново.
    win.webContents.on("render-process-gone", safe(() => {
      if (overlays.get(key) !== o) return;
      overlays.delete(key);
      try { win.destroy(); } catch (_) {}
      const now = Date.now(), c = crashes.get(key) || { n: 0, at: 0 };
      const n = now - c.at > 60000 + CRASH_MS[Math.min(c.n, CRASH_MS.length - 1)] ? 0 : c.n;
      crashes.set(key, { n: n + 1, at: now });
      const wait = CRASH_MS[Math.min(n, CRASH_MS.length - 1)];
      log(`winter: оверлей ${key} упал — пересоздание через ${wait / 1000} с`);
      setTimeout(refresh, wait).unref?.();
    }));
    // Зависший рендерер не держит мышь: окно снова пропускает клики насквозь, пока не отвиснет.
    win.on("unresponsive", safe(() => { if (o.mouse) log(`winter: оверлей ${key} не отвечает — мышь отпущена`); setMouse(o, false); }));
    // Переходов у оверлея нет (файл, брошенный на снеговика, не открывается вместо зимы), новых окон тоже.
    win.webContents.on("will-navigate", (e) => e.preventDefault());
    win.webContents.setWindowOpenHandler(() => ({ action: "deny" }));
    win.webContents.once("did-finish-load", safe(() => {
      if (win.isDestroyed()) return;
      o.ready = true;
      try { o.hwnd = hwndOf(win); } catch (_) { o.hwnd = null; }
      sendConfig(o);
      if (lastPayload) sendSurfaces(o, lastPayload);
      placeOverlay(o);
      applyVisibility(o);
      protect(o);
      sendIgnore();
      syncSound();
    }));
    win.loadFile(path.join(__dirname, "overlay.html")).catch(() => {});
  }

  function closeOverlay(key, o) {
    overlays.delete(key);
    try { if (!o.win.isDestroyed()) o.win.destroy(); } catch (_) {}
  }
  function closeOverlays() { for (const [key, o] of [...overlays]) closeOverlay(key, o); }

  // Оверлей — ровно на физическую рамку монитора (mu-audio.exe place): DIP-границы Electron на мониторах с разным
  // масштабом уводят окно в сторону (тот же урок, что у окна меток).
  function placeOverlay(o) {
    if (!o.hwnd || !has(audioHelper)) return;
    const p = o.phys;
    execFn(audioHelper, ["place", o.hwnd, p.x, p.y, p.width, p.height].map(String), { windowsHide: true, timeout: 3000 }, () => {});
  }

  /**
   * Нужна ли защита от захвата (WDA_EXCLUDEFROMCAPTURE) прямо сейчас.
   * - Трансляция Share — да (если не включено «Показывать на снимках…»): она важнее Moonlight, даже если идут обе.
   * - Стрим Sunshine без трансляции — нет: человек смотрит свой ПК через Moonlight, для него это и есть экран ПК.
   * - Иначе — по настройке «Показывать на снимках, записи и в трансляции».
   */
  function wantProtect() {
    if (settings.data.showInCapture) return false;
    return cond.broadcasting || !cond.sunshine;
  }

  /** Привести защиту всех оверлеев к wantProtect(). Включается — окно сначала прячется (если идёт трансляция),
   *  потом ставится защита, помощник проверяет, и только после 0x11 окно показывается. recheck — перепроверить и
   *  без смены (начало трансляции: старому «защищено» не верим). */
  function syncProtection(recheck = false) {
    const want = wantProtect(), changed = want !== protecting;
    protecting = want;
    for (const o of overlays.values()) {
      if (o.win.isDestroyed()) continue;
      if (!want) {
        if (changed) { o.protected = null; o.win.setContentProtection(false); applyVisibility(o); }
        continue;
      }
      if (!changed && !recheck) continue;
      o.protected = null;
      applyVisibility(o);
      o.win.setContentProtection(true);
      if (o.ready) protect(o);
    }
    if (changed) log(`winter: защита от захвата ${want ? "включена" : `снята${cond.sunshine ? " — стрим Sunshine, зима видна в Moonlight" : ""}`}`);
    scheduleVerify();
  }

  // Исключение из захвата: ставит само окно, проверяет помощник. Не 0x11 — ещё раз через скрытие (как третий порядок
  // у окна меток); снова нет — оверлей этого монитора прячется на время трансляции.
  function protect(o) {
    if (!wantProtect()) { o.protected = null; return; }
    if (!o.hwnd || !has(audioHelper)) { o.protected = false; applyVisibility(o); return; }
    const check = (attempt) => execFn(audioHelper, ["protect", o.hwnd], { windowsHide: true, timeout: 3000 }, safe((_e, stdout) => {
      if (o.win.isDestroyed() || !wantProtect()) return; // пока ждали ответа, защиту сняли (начался стрим Sunshine)
      const m = /affinity=0x([0-9a-f]+)/i.exec(String(stdout || ""));
      const affinity = m ? parseInt(m[1], 16) : null;
      if (affinity === EXCLUDE_FROM_CAPTURE) { o.protected = true; applyVisibility(o); return; }
      if (attempt === 1) {
        o.win.hide(); o.win.setContentProtection(false); o.win.setContentProtection(true);
        applyVisibility(o, true); setMouse(o, o.mouse);
        return check(2);
      }
      o.protected = false;
      // Старая Windows 10 (0x1): в захвате окно было бы чёрным — снимаем защиту, а в трансляции оверлей прячется.
      if (affinity === 0x1) o.win.setContentProtection(false);
      log(`winter: исключение из захвата не встало (affinity=${affinity == null ? "-" : "0x" + affinity.toString(16)}) — на время трансляции зима прячется`);
      applyVisibility(o);
    }));
    check(1);
  }

  /** Раз в 15 с помощник перечитывает исключение из захвата у всех оверлеев; слетело — снова protect (в эфире окно
   *  прячется до подтверждения). Пока зимы нет или «показывать в захвате» — таймера нет. */
  function scheduleVerify() {
    const want = overlays.size > 0 && wantProtect() && has(audioHelper) && !disposed;
    if (!want) { clearTimeout(verifyTimer); verifyTimer = null; return; }
    if (verifyTimer) return;
    verifyTimer = setTimeout(safe(() => {
      verifyTimer = null;
      for (const o of overlays.values()) {
        if (!o.ready || !o.hwnd || o.win.isDestroyed() || o.protected !== true) continue;
        execFn(audioHelper, ["protect", o.hwnd], { windowsHide: true, timeout: 3000 }, safe((_e, stdout) => {
          if (o.win.isDestroyed() || o.protected !== true || !wantProtect()) return;
          const m = /affinity=0x([0-9a-f]+)/i.exec(String(stdout || ""));
          if (m && parseInt(m[1], 16) === EXCLUDE_FROM_CAPTURE) return;
          log(`winter: исключение из захвата слетело (${o.key}) — ставим заново`);
          o.protected = null; applyVisibility(o); protect(o);
        }));
      }
      scheduleVerify();
    }), VERIFY_MS);
    verifyTimer.unref?.();
  }

  /** Мышь: насквозь (движения всё равно приходят странице — forward), над снеговиком или ёлкой — ловит окно. */
  function setMouse(o, catchMouse) {
    o.mouse = !!catchMouse;
    // Без forward: с ним Electron ставит глобальный хук мыши (WH_MOUSE_LL) в главном потоке Share, и каждое движение
    // мыши в системе — в том числе ввод Sunshine/Moonlight — ждёт этот поток. Курсор оверлею шлёт помощник (onCursor).
    try { if (!o.win.isDestroyed()) o.win.setIgnoreMouseEvents(!o.mouse); } catch (_) {}
  }

  /** Показан ли оверлей: трансляция идёт, а исключение из захвата не подтверждено — прячем. */
  function applyVisibility(o, force) {
    if (!o.ready || o.win.isDestroyed()) return;
    // Трансляция Share, а исключение из захвата не подтверждено — прячем, пока не подтвердится.
    const hide = cond.broadcasting && wantProtect() && o.protected !== true;
    if (hide) { if (o.win.isVisible()) o.win.hide(); return; }
    if (force || !o.win.isVisible()) { o.win.showInactive(); o.win.setAlwaysOnTop(true, "screen-saver"); }
  }

  /** Снежинок не больше maxFlakes на все мониторы вместе (ТЗ 5): предел делится пропорционально площади. */
  function flakeCaps() {
    const list = [...overlays.entries()];
    const s = { ...settings.data, performance: effectivePerformance(settings.data, cond) };
    const caps = SnowField.budget(list.map(([, o]) => SnowField.target(o.display.bounds.width, o.display.bounds.height, s)));
    return new Map(list.map(([key], i) => [key, caps[i]]));
  }

  function sendConfig(o, caps = flakeCaps()) {
    if (!o.ready || o.win.isDestroyed()) return;
    const key = geometry.displayKey(o.display);
    o.win.webContents.send("winter:config", {
      key, w: o.display.bounds.width, h: o.display.bounds.height,
      settings: settings.data, state, dark: dark(), flakeCap: caps.get(key) ?? 0,
      saved: scene.data.displays[key] || null,
    });
  }

  // ---------- помощник mu-winter.exe ----------
  function startHelper() {
    if (helper || restartTimer || !has(winterHelper)) return;
    let child;
    try { child = spawnFn(winterHelper, ["watch"], { windowsHide: true, stdio: ["pipe", "pipe", "ignore"] }); } catch (e) { log(`winter: помощник не запустился: ${e && e.message}`); return; }
    helper = child; helperBuf = "";
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", safe((chunk) => {
      helperBuf += chunk;
      if (helperBuf.length > 4 * 1024 * 1024) helperBuf = ""; // строка без конца — что-то не так, не копим
      let i;
      while ((i = helperBuf.indexOf("\n")) >= 0) {
        const line = helperBuf.slice(0, i); helperBuf = helperBuf.slice(i + 1);
        const cur = geometry.parseCurLine(line);
        if (cur) { onCursor(cur); continue; }
        const alt = geometry.parseAltLine(line);
        if (alt !== null) { onAlt(alt); continue; }
        const sun = geometry.parseSunLine(line);
        if (sun !== null) { if (cond.sunshine !== sun) onSunshine(sun); continue; }
        const mic = geometry.parseMicLine(line);
        if (mic !== null) { if (cond.micBusy !== mic) { cond.micBusy = mic; log(`winter: микрофон ${mic ? "занят — звук молчит" : "свободен"}`); syncSound(); } continue; }
        const payload = geometry.parseHelperLine(line);
        if (payload) { restarts = 0; onPayload(payload); }
      }
    }));
    child.stdin.on("error", () => {});
    altWanted = null; altDown = false; micWanted = null; idleSent = null; curWanted = null; cond.micBusy = false; // cond.sunshine не сбрасываем: новый помощник сразу пришлёт своё {"sun"}
    child.on("error", () => {});
    child.on("exit", safe((code) => {
      if (helper !== child) return;
      helper = null;
      if (disposed || state.state === "off") return;
      const wait = RESTART_MS[Math.min(restarts, RESTART_MS.length - 1)];
      restarts += 1;
      log(`winter: помощник вышел (${code}) — перезапуск через ${wait / 1000} с`);
      options.onTrayChange?.();
      restartTimer = setTimeout(() => { restartTimer = null; if (state.state !== "off") startHelper(); }, wait);
    }));
    sendIgnore();
    sendAltWanted();
  }

  function stopHelper() {
    clearTimeout(restartTimer); restartTimer = null;
    const child = helper; helper = null; lastPayload = null;
    if (!child) return;
    try { child.stdin.end("\n"); } catch (_) {}
    setTimeout(() => { try { child.kill(); } catch (_) {} }, 1500).unref?.();
  }

  /** Свои окна (оверлеи) помощник не считает ни кромками, ни заслонками. */
  function sendIgnore() {
    if (!helper) return;
    const list = [...overlays.values()].map((o) => o.hwnd).filter(Boolean);
    try { helper.stdin.write(`ignore ${list.join(" ")}\n`); } catch (_) {}
  }

  /** Alt-клик лепит ком: помощник сообщает, зажат ли Alt, — только пока зима идёт и есть оверлеи. Так же и курсор. */
  function sendAltWanted() {
    const want = state.state === "running" && overlays.size > 0;
    if (helper && want !== curWanted) {
      curWanted = want;
      try { helper.stdin.write(`cur ${want ? 1 : 0}\n`); } catch (_) {}
      if (!want) onCursor(null);
    }
    if (!helper || want === altWanted) return;
    altWanted = want;
    try { helper.stdin.write(`alt ${want ? 1 : 0}\n`); } catch (_) {}
    if (!want && altDown) onAlt(false);
  }

  /** Курсор от помощника (физические пиксели): оверлею его монитора — в его координатах (DIP окна), прочим — null. */
  function onCursor(p) {
    for (const o of overlays.values()) {
      if (!o.ready || o.win.isDestroyed()) continue;
      const r = o.phys, inside = !!p && p.x >= r.x && p.x < r.x + r.width && p.y >= r.y && p.y < r.y + r.height;
      if (inside) {
        const b = o.display.bounds;
        o.win.webContents.send("winter:pointer", { x: (p.x - r.x) * b.width / r.width, y: (p.y - r.y) * b.height / r.height });
        o.pointerIn = true;
      } else if (o.pointerIn) {
        o.win.webContents.send("winter:pointer", null);
        o.pointerIn = false;
      }
    }
  }

  // ---------- звук (этап 6) ----------
  /** Помощник следит за микрофоном, только пока звук включён и зима идёт. */
  function sendMicWanted() {
    const want = settings.data.soundOn && state.state === "running";
    if (!helper || want === micWanted) return;
    micWanted = want;
    try { helper.stdin.write(`mic ${want ? 1 : 0}\n`); } catch (_) {}
    if (!want) cond.micBusy = false;
  }

  /** Играет один оверлей — основного монитора (или первый готовый). Звук молчит на паузе, при блокировке
   *  (это тоже пауза), пока занят микрофон и пока идёт наша трансляция со звуком. */
  function soundView() {
    const s = settings.data;
    const on = s.soundOn && state.state === "running" && cond.session !== "eco" && !cond.micBusy && !(cond.broadcasting && cond.broadcastAudio);
    return { on, wind: s.soundWind, crunch: s.soundCrunch, fire: s.soundFire, windStrength: s.windStrength };
  }
  function soundOverlay() {
    let primary = null;
    try { primary = geometry.displayKey(screen.getPrimaryDisplay()); } catch (_) {}
    const ready = [...overlays.values()].filter((o) => o.ready && !o.win.isDestroyed());
    return ready.find((o) => o.key === primary) || ready[0] || null;
  }
  const syncSound = safe(() => {
    sendMicWanted();
    const view = soundView(), host = soundOverlay();
    for (const o of overlays.values()) {
      if (!o.ready || o.win.isDestroyed()) continue;
      const next = o === host ? view : { ...view, on: false };
      const key = JSON.stringify(next);
      if (o.soundSent === key || (!o.soundSent && !next.on)) continue; // молчащему оверлею «выкл» не шлём впервые
      o.soundSent = key;
      o.win.webContents.send("winter:sound", next);
    }
  });

  function onAlt(down) {
    altDown = !!down;
    for (const o of overlays.values()) if (o.ready && !o.win.isDestroyed()) o.win.webContents.send("winter:alt", altDown);
  }

  function onPayload(payload) {
    lastPayload = payload;
    const list = geometry.fullscreenMonitors(payload), front = geometry.frontmostExe(payload);
    // Пауза «полный экран» — только если игра закрывает все мониторы зимы; иначе прячется лишь оверлей её монитора.
    const s = settings.data;
    const mine = screen.getAllDisplays().filter((d) => !s.disabledDisplays.includes(geometry.displayKey(d)));
    const full = list !== null && mine.every((d) => geometry.coveredBy(list, physOf(d)));
    const listChanged = JSON.stringify(list) !== JSON.stringify(cond.fullscreenList);
    if (full !== cond.fullscreenApp || front !== cond.frontmostExe || listChanged) {
      cond.fullscreenApp = full; cond.frontmostExe = front; cond.fullscreenList = list;
      const before = JSON.stringify(state);
      if (listChanged || JSON.stringify(winterState(settings.data, cond)) !== before) refresh();
    }
    for (const o of overlays.values()) sendSurfaces(o, payload);
  }

  function sendSurfaces(o, payload) {
    if (!o.ready || o.win.isDestroyed()) return;
    o.win.webContents.send("winter:surfaces", geometry.forDisplay(payload, o.display, o.phys));
  }

  // ---------- IPC оверлея и окна настроек ----------
  const overlayOf = (event) => [...overlays.values()].find((o) => !o.win.isDestroyed() && o.win.webContents === event.sender) || null;
  const fromOverlay = (event) => !!overlayOf(event);
  const fromSettings = (event) => !!settingsWindow && !settingsWindow.isDestroyed() && settingsWindow.webContents === event.sender;
  const handlers = [];
  const handle = (channel, fn) => { ipcMain.on(channel, fn); handlers.push(["on", channel, fn]); };
  const invoke = (channel, fn) => { ipcMain.handle(channel, fn); handlers.push(["handle", channel, fn]); };

  // Сцена от оверлея: только числа (сколько снега на земле), по ключу дисплея.
  handle("winter:saved", safe((event, data) => {
    if (!fromOverlay(event) || !data || typeof data.key !== "string") return;
    const prev = scene.data.displays[data.key] || {};
    const entry = { ground: data.ground, decor: Array.isArray(data.decor) ? data.decor : prev.decor };
    const next = normalizeScene({ displays: { ...scene.data.displays, [data.key]: entry } });
    scene.setLater(next);
  }));
  // Над фигурой — окно ловит мышь, иначе клики идут насквозь.
  handle("winter:mouse", safe((event, on) => {
    const o = overlayOf(event), want = !!on && state.state === "running";
    if (o && o.mouse !== want) setMouse(o, want);
  }));
  // Сколько снеговиков и ёлок на мониторе — для пунктов трея.
  handle("winter:decor", safe((event, c) => {
    const o = overlayOf(event);
    if (!o || !c) return;
    const n = (v) => Math.max(0, Math.min(1000, Number(v) || 0));
    const next = { snowmen: n(c.snowmen), trees: n(c.trees), total: n(c.total), guests: n(c.guests), glow: n(c.glow) };
    if (JSON.stringify(next) === JSON.stringify(o.counts)) return;
    o.counts = next;
    options.onTrayChange?.();
    sendSettingsView();
  }));

  // ---------- обои (этап 7): только по кнопке в окне настроек ----------
  const runHelper = (args) => new Promise((resolve, reject) => {
    if (!has(winterHelper)) { reject(new Error("нет mu-winter.exe")); return; }
    execFn(winterHelper, args, { windowsHide: true, timeout: 15000 }, (err, stdout) => (err && !stdout ? reject(err) : resolve(String(stdout || ""))));
  });
  const wallpapers = createWallpapers({ dir: path.join(userData, "winter-wallpapers"), stateFile: path.join(userData, "winter-wallpaper.json"),
    run: runHelper, ids: WALLPAPER_IDS, log });
  invoke("winter:wallpaperSize", (event) => (fromSettings(event) ? neededSize(screen.getAllDisplays()) : null));
  invoke("winter:wallpaper", async (event, id, bytes, size) => {
    if (!fromSettings(event)) return null;
    const r = await wallpapers.apply(String(id), bytes, size);
    sendSettingsView();
    return r;
  });
  invoke("winter:wallpaperRestore", async (event) => {
    if (!fromSettings(event)) return null;
    const r = await wallpapers.restore();
    sendSettingsView();
    return r;
  });

  invoke("winter:get", (event) => (fromSettings(event) ? viewModel() : null));
  invoke("winter:set", (event, patch) => {
    if (!fromSettings(event) || !patch || typeof patch !== "object") return null;
    update(patch);
    return viewModel();
  });
  invoke("winter:atmosphere", (event, name) => {
    if (!fromSettings(event)) return null;
    update(applyAtmosphere(String(name), settings.data));
    return viewModel();
  });
  invoke("winter:command", (event, cmd) => {
    if (!fromSettings(event)) return false;
    if (cmd === "clearSnow") clearSnow();
    else if (cmd === "resetScene") resetScene();
    else if (cmd === "defaults") update({ ...defaultWinterSettings(), enabled: settings.data.enabled });
    else if (typeof cmd === "string" && cmd.startsWith("callGuest:")) { const ok = callGuest(cmd.slice(10)); sendSettingsView(); return ok; }
    else if (typeof cmd === "string" && cmd.startsWith("callGlow:")) { const ok = callGlow(cmd.slice(9)); sendSettingsView(); return ok; }
    return true;
  });

  function viewModel() {
    const all = screen.getAllDisplays(), primary = screen.getPrimaryDisplay();
    return {
      settings: settings.data, state,
      displays: all.map((d, i) => ({ key: geometry.displayKey(d), title: geometry.displayTitle(d, i, primary.id) })),
      canCallGuest: Object.fromEntries(GUEST_KINDS.map((k) => [k, canCallGuest(k)])),
      canCallGlow: Object.fromEntries(GLOW_KINDS.map((k) => [k, canCallGlow(k)])),
      wallpaper: { ...wallpapers.view, available: has(winterHelper) },
      notes: statusLines(),
    };
  }
  function sendSettingsView() {
    if (settingsWindow && !settingsWindow.isDestroyed()) settingsWindow.webContents.send("winter:changed", viewModel());
  }

  // ---------- действия ----------
  function update(patch) {
    const before = settings.data;
    const next = settings.set({ ...before, ...patch });
    if (next.showInCapture !== before.showInCapture) syncProtection();
    if (next.enabled !== before.enabled) log(`winter: ${next.enabled ? "включена" : "выключена"}`);
    refresh();
    options.onTrayChange?.();
  }

  function clearSnow() {
    for (const o of overlays.values()) if (o.ready && !o.win.isDestroyed()) o.win.webContents.send("winter:command", { type: "clearSnow" });
  }

  function resetScene() {
    scene.set({ displays: {} });
    for (const o of overlays.values()) if (o.ready && !o.win.isDestroyed()) o.win.webContents.send("winter:command", { type: "resetScene" });
  }

  // ---------- снеговики и ёлки ----------
  /** Монитор для «Слепить снеговика» / «Добавить ёлку»: где курсор (трей — на нём же), иначе первый. */
  function targetOverlay() {
    let key = null;
    try { key = geometry.displayKey(screen.getDisplayNearestPoint(screen.getCursorScreenPoint())); } catch (_) {}
    return (key && overlays.get(key)) || [...overlays.entries()].sort(([a], [b]) => a.localeCompare(b)).map(([, o]) => o)[0] || null;
  }
  function decorMenu() {
    const running = state.state === "running", t = targetOverlay();
    return {
      canTree: running && !!t && t.ready && t.counts.trees < C.maxTrees,
      canSnowman: running && !!t && t.ready && t.counts.snowmen < C.maxSnowmen,
      has: [...overlays.values()].some((o) => o.counts.total > 0),
      addTree: () => decorCommand(targetOverlay(), "addTree"),
      addSnowman: () => decorCommand(targetOverlay(), "addSnowman"),
      remove: () => { for (const o of overlays.values()) decorCommand(o, "removeDecor"); },
      canCallGuest, callGuest, canCallGlow, callGlow,
    };
  }

  // ---------- гости (этап 4) ----------
  const guestCount = () => [...overlays.values()].reduce((n, o) => n + (o.counts.guests || 0), 0);
  /** Позвать можно, пока зима идёт и есть место (снегири — двое). */
  function canCallGuest(kind) {
    return state.state === "running" && C.maxGuests - guestCount() >= (kind === "bullfinches" ? 2 : 1) && !!targetOverlay();
  }
  /** Гость приходит на монитор, где курсор (там и работают). */
  function callGuest(kind) {
    if (!GUEST_KINDS.includes(kind) || !canCallGuest(kind)) return false;
    const o = targetOverlay();
    if (!o || !o.ready || o.win.isDestroyed()) return false;
    o.win.webContents.send("winter:command", { type: "callGuest", kind });
    o.counts = { ...o.counts, guests: o.counts.guests + (kind === "bullfinches" ? 2 : 1) }; // до ответа оверлея — чтобы не позвать лишнего
    return true;
  }
  // ---------- сияющие звери (этап 5) ----------
  /** Один зверь на монитор: зовём туда, где курсор, если там свободно. */
  function canCallGlow(kind) {
    const o = targetOverlay();
    return running() && GLOW_KINDS.includes(kind) && !!o && o.ready && !o.counts.glow;
  }
  function callGlow(kind) {
    if (!canCallGlow(kind)) return false;
    const o = targetOverlay();
    o.win.webContents.send("winter:command", { type: "callGlow", kind });
    o.counts = { ...o.counts, glow: 1 };
    return true;
  }
  function decorCommand(o, type) {
    if (o && o.ready && !o.win.isDestroyed()) o.win.webContents.send("winter:command", { type });
  }

  /** tab — открыть сразу на вкладке («Обои…» в меню). */
  function openSettings(tab) {
    const want = typeof tab === "string" ? (SETTINGS_TABS.includes(tab) ? tab : LEGACY_TABS[tab] || null) : null;
    if (settingsWindow && !settingsWindow.isDestroyed()) {
      if (settingsWindow.isMinimized()) settingsWindow.restore();
      settingsWindow.show(); settingsWindow.focus();
      if (want) settingsWindow.webContents.send("winter:tab", want);
      return;
    }
    settingsWindow = new BrowserWindow({
      width: 620, height: 700, minWidth: 480, minHeight: 420, title: t("winter.window.title"), autoHideMenuBar: true,
      icon: options.icon, backgroundColor: dark() ? "#0E1013" : "#F4F5F2", show: false,
      webPreferences: { contextIsolation: true, sandbox: true, nodeIntegration: false, preload: path.join(__dirname, "settings-preload.js") },
    });
    settingsWindow.setMenuBarVisibility(false);
    settingsWindow.once("ready-to-show", () => settingsWindow?.show());
    settingsWindow.on("closed", () => { settingsWindow = null; });
    i18n.reloadOnChange(settingsWindow); // сменили язык в «Параметрах» — окно перезагружается со словарём нового языка
    // Ссылки и переходы из окна настроек не открываются: это локальная страница без внешних адресов.
    settingsWindow.webContents.setWindowOpenHandler(() => ({ action: "deny" }));
    settingsWindow.webContents.on("will-navigate", (e) => e.preventDefault());
    settingsWindow.loadFile(path.join(__dirname, "settings.html"), want ? { query: { tab: want } } : undefined).catch(() => {});
  }

  function trayItems() {
    try {
      return winterMenu(state, settings.data, {
        toggle: (on) => update({ enabled: on, paused: false }),
        pause: (on) => update({ paused: on }),
        atmosphere: (name) => update(applyAtmosphere(name, settings.data)),
        set: (patch) => update(patch),
        clearSnow, openSettings,
        decor: decorMenu(),
        status: statusLines(),
        extras: options.trayExtras,
      });
    } catch (e) { log(`winter: меню: ${e && e.message}`); return []; }
  }

  /** main.js: эфир начался или кончился. */
  /** Помощник: начался или кончился стрим Sunshine. Без трансляции Share защита снимается — зима видна в Moonlight. */
  function onSunshine(on) {
    cond.sunshine = on;
    log(`winter: Sunshine ${on ? "стримит" : "сеанс кончился"}`);
    syncProtection();
    refresh();
    for (const o of overlays.values()) applyVisibility(o);
    options.onTrayChange?.();
  }

  /** Строки состояния для меню «Зима ›» и окна настроек: почему зимы не видно или видно не везде. */
  function statusLines() {
    if (state.state === "off") return [];
    const s = settings.data, out = [];
    if (!has(winterHelper)) out.push(t("winter.status.helperMissing"));
    else if (!helper && restarts > 0) out.push(t("winter.status.helperRestart"));
    const all = screen.getAllDisplays(), on = all.filter((d) => !s.disabledDisplays.includes(geometry.displayKey(d)));
    if (!on.length) out.push(t("winter.status.allDisplaysOff"));
    if (state.state === "running" && cond.fullscreenList && on.some((d) => geometry.coveredBy(cond.fullscreenList, physOf(d))) && !s.overFullscreen) {
      out.push(t("winter.status.fullscreen"));
    }
    if (state.state === "running" && cond.session === "eco") out.push(t("winter.status.rdpEco"));
    if (!overlays.size) return out; // зимы на экране нет (выключена, игра, блокировка) — про захват говорить нечего
    const hidden = [...overlays.values()].some((o) => o.ready && !o.win.isDestroyed() && !o.win.isVisible());
    if (cond.broadcasting && !s.showInCapture) {
      out.push(t(hidden ? "winter.status.captureFailed" : cond.sunshine ? "winter.status.hiddenSunshine" : "winter.status.hidden"));
    } else if (cond.sunshine) out.push(t("winter.status.moonlight"));
    return out;
  }

  /** Режим сеанса Windows (server/rules.js): "normal" | "eco" | "pause" | "hide". Эко — 30 к/с, без звука и сияющих зверей. */
  function setSession(mode) {
    const m = ["eco", "pause", "hide"].includes(mode) ? mode : "normal";
    if ((cond.session || "normal") === m) return;
    cond.session = m === "normal" ? undefined : m;
    log(`winter: сеанс — ${m}`);
    refresh(); // конфиг оверлеев (эко — 30 к/с), звук и сияющие звери пересчитываются там же
    options.onTrayChange?.();
  }

  function setBroadcasting(on, audio = false) {
    const a = !!on && !!audio, starting = !!on && !cond.broadcasting;
    if (cond.broadcasting === !!on && cond.broadcastAudio === a) return;
    cond.broadcasting = !!on; cond.broadcastAudio = a;
    // Эфир начался: старому «защищено» не верим — оверлей прячется, пока помощник заново не подтвердит 0x11.
    // Шёл стрим Sunshine без защиты — она ставится здесь же (трансляция важнее Moonlight); эфир кончился — снова снимается.
    syncProtection(starting);
    refresh();
    for (const o of overlays.values()) applyVisibility(o);
  }

  function dispose() {
    if (disposed) return;
    disposed = true;
    guestVisits.stop(); glowVisits.stop();
    clearTimeout(verifyTimer); verifyTimer = null;
    stopHelper();
    scene.flush();
    closeOverlays();
    try { if (settingsWindow && !settingsWindow.isDestroyed()) settingsWindow.destroy(); } catch (_) {}
    for (const [emitter, event, fn] of listeners) { try { emitter.removeListener(event, fn); } catch (_) {} }
    for (const [kind, channel] of handlers) { try { if (kind === "handle") ipcMain.removeHandler(channel); else ipcMain.removeAllListeners(channel); } catch (_) {} }
  }

  /** Выключатель «Зима» в каталоге «Функции» MU Station: выключена — ни окон, ни помощника mu-winter.exe, ни таймеров. */
  function setEnabled(on) {
    update({ enabled: !!on, paused: false });
    if (!on) { try { if (settingsWindow && !settingsWindow.isDestroyed()) settingsWindow.close(); } catch (_) {} }
  }

  refresh();
  return { trayItems, setBroadcasting, setSession, setEnabled, openSettings, statusLines, dispose, get state() { return state; }, get settings() { return settings.data; } };
}

module.exports = { init, HIDE_REASONS };
