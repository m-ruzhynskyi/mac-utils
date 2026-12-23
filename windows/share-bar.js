"use strict";
// Плашка транслирующего поверх экрана (как на Mac, ShareBar.swift): кто смотрит, рисование, экран, звук, «Скрыть», «Завершить».
// Окна плашки и инструментов исключены из захвата, и это проверяется (capture-shield.js): пока защита не подтверждена, они
// пустые, не встала — скрыты, ведущему сказано почему. Холст рисования зрители видят, он и
// есть рисунок. Скрытая плашка исчезает до конца этой трансляции; что эфир идёт, всегда видно по значку «Эфир» в трее.
// Решения и тексты — здесь; страницы (share-bar.html, share-draw.html) только рисуют и присылают имя кнопки.
// Состояние эфира присылает страница ретранслятора (window.mu.barState). Старая страница его не шлёт — остаются кнопки,
// которым оно не нужно: рисовать, скрыть, завершить.

const { PICKED_WINDOW } = require("./displays");
const fs = require("fs");
const path = require("path");

// Ctrl+Alt — это AltGr (набор символов), Win+Shift+A занято «Удалёнными подключениями».
const HOTKEY = "Super+Shift+E", HOTKEY_TITLE = "Win+Shift+E";
const COLORS = ["red", "yellow", "green", "blue", "white"];
const TOOLS = ["mouse", "pen", "marker", "arrow", "rect"];
const ON_TOP = "screen-saver";
const TOP = 8, BOTTOM = 14, SETTLE_MS = 700;

/** Обрыв связи виден и при скрытой плашке. */
const isShown = ({ live, hidden, attempt }) => !!live && (!hidden || attempt > 0);

const int = (v, max) => (Number.isInteger(v) && v > 0 ? Math.min(v, max) : 0);
const line = (v) => (typeof v === "string" ? v.replace(/[\u0000-\u001f]/g, " ").trim().slice(0, 60) : "");
const programs = (list) => (Array.isArray(list) ? list.filter((m) => typeof m === "string" && /^[^"\\/]{1,120}$/.test(m)).slice(0, 50) : []);

const spaced = (id) => id.replace(/^(\d{3})(\d{3})(\d{4})$/, "$1 $2 $3");

/** Состояние от страницы (она из сети): только известные поля нужного вида. */
function cleanState(raw) {
  if (!raw || typeof raw !== "object") return null;
  return { id: typeof raw.id === "string" && /^\d{10}$/.test(raw.id) ? raw.id : "", viewers: (Array.isArray(raw.viewers) ? raw.viewers : []).slice(0, 50).map(line), requests: int(raw.requests, 99),
           attempt: int(raw.attempt, 99), attempts: int(raw.attempts, 99), sound: raw.sound === true, monitors: raw.monitors === true,
           muted: programs(raw.muted), switched: Number.isInteger(raw.switched) && raw.switched >= 0 && raw.switched <= 64 ? raw.switched : null };
}

/**
 * Место окна — spot { x, y }: середина и верхний край долями рабочей области монитора, поэтому переживает смену разрешения и
 * масштаба. Окно растёт от этого места (плашка не прыгает), за край рабочей области не выходит.
 */
function placed(spot, size, area) {
  const width = Math.min(Math.max(Math.ceil(size.w) || 0, 40), area.width), height = Math.min(Math.max(Math.ceil(size.h) || 0, 30), area.height);
  const x = Math.round(area.x + spot.x * area.width - width / 2), y = Math.round(area.y + spot.y * area.height);
  return { x: Math.min(Math.max(x, area.x), area.x + area.width - width), y: Math.min(Math.max(y, area.y), area.y + area.height - height), width, height };
}
const spotOf = (bounds, area) => ({ x: (bounds.x + bounds.width / 2 - area.x) / area.width, y: (bounds.y - area.y) / area.height });
/** Место из файла: чужое и испорченное — как будто его нет. */
function cleanSpot(raw) {
  const share = (v) => Number.isFinite(v) && v >= 0 && v <= 1;
  return raw && share(raw.x) && share(raw.y) && Number.isFinite(raw.display) ? { display: raw.display, x: raw.x, y: raw.y } : null;
}

/**
 * deps: { t, log, theme(), file (JSON: подсказка показана, места плашки и инструментов), icon (значок «Эфир»), command(c) → странице, display() → монитор эфира
 *   или null (показывают окно), windowMonitor() → номер монитора этого окна, monitors() → { list, current },
 *   shield (capture-shield.js), notify("barUnsafe" | "toolsUnsafe"), copyText(text), allowMonitor(n, windowId) — ведущий сам выбрал монитор или
 *   окно (n = PICKED_WINDOW), windows() → Promise<[{ id, name, on }]> — чужие окна, audioApps() → Promise<string[]|null>, openWindow() }
 */
function createShareBar(electron, deps) {
  const { BrowserWindow, Tray, Menu, globalShortcut, ipcMain, nativeImage, screen } = electron;
  const { t } = deps;
  const log = deps.log || (() => {});
  let blocked = false; // защита плашки от захвата не встала: до «Показать плашку» не показываем
  let live = false, hidden = false, section = null, page = null, hotkey = false, tray = null, apps = null, windows = null, pendingDraw = false;
  let bar = null, tools = null, canvas = null;
  let pen = { tool: "pen", color: "red", fade: false };
  let explained = false, home = null, drag = null, settle = null;
  const spots = { bar: null, tools: null }; // куда ведущий перетащил: { display, x, y }; null — обычное место
  try {
    const saved = JSON.parse(fs.readFileSync(deps.file, "utf8"));
    explained = saved.explained === true;
    for (const kind of Object.keys(spots)) spots[kind] = cleanSpot(saved[kind]);
  } catch (_) {}
  function save() {
    const data = { ...(explained && { explained }), ...(spots.bar && { bar: spots.bar }), ...(spots.tools && { tools: spots.tools }) };
    try { fs.writeFileSync(deps.file, JSON.stringify(data)); } catch (e) { log(`bar: настройки: ${e && e.message}`); }
  }

  const alive = (win) => !!win && !win.isDestroyed();
  const areaOf = (display) => display.workArea || display.bounds;
  const shared = () => deps.display() || screen.getPrimaryDisplay();
  const byId = (id) => screen.getAllDisplays().find((d) => d.id === id);
  // Монитора, где стояла, сейчас нет — то же место на мониторе эфира; вернётся монитор — вернётся и плашка.
  function boundsOf(kind, size) {
    const spot = spots[kind], a = areaOf((spot ? byId(spot.display) : kind === "bar" && byId(home)) || shared());
    return placed(spot || { x: 0.5, y: kind === "bar" ? TOP / a.height : (a.height - size.h - BOTTOM) / a.height }, size, a);
  }
  const kindOf = (win) => (win === tools ? "tools" : "bar");
  function place(win) { if (alive(win) && win.size) win.setBounds(boundsOf(kindOf(win), win.size)); }

  // ---------- что показать ----------
  const button = (act, label, kind = "", arg) => ({ act, label: t(`station.bar.${label}`), kind, arg });
  function details() {
    if (section === "viewers") {
      const names = page?.viewers.length ? page.viewers.map((name) => ({ text: name || t("station.bar.viewer") })) : [{ text: t("station.bar.noViewers") }];
      return { rows: [...(page?.id ? [{ text: t("station.bar.yourId", { id: spaced(page.id) }) }] : []), ...names], buttons: page?.id ? [button("copyId", "copyId")] : [] };
    }
    if (section === "drawingGone") return { title: t("station.bar.drawingGone"), text: t("station.bar.drawingGoneText"), buttons: [button("closeSection", "close")] };
    if (section === "screens") {
      const { list, current } = deps.monitors();
      const rows = windows === null ? [{ text: t("station.bar.windowsLoading") }] : !windows.length ? [{ text: t("station.bar.noWindows") }]
        : [{ text: t("station.bar.windows") }, ...windows.map((w) => ({ act: "window", arg: w.id, label: w.name || t("station.bar.untitled"), pick: true, on: w.on }))];
      return { title: t("station.bar.pickScreen"), rows, top: list.map((d) => ({ act: "monitor", arg: d.n, label: t("station.bar.screen", { n: d.n }), kind: d.n === current ? "on" : "" })) };
    }
    if (section === "sound") {
      const names = [...new Set([...(page?.muted || []), ...(apps || [])])].sort((a, b) => a.localeCompare(b));
      return { title: t(names.length ? "station.bar.soundTitle" : "station.bar.noSound"),
               rows: names.map((name) => ({ act: "mute", arg: name, label: name.replace(/\.exe$/i, ""), checked: !page.muted.includes(name) })) };
    }
    if (section === "hideHint") {
      return { title: t("station.bar.hideTitle"), text: hotkey ? t("station.bar.hideText", { key: HOTKEY_TITLE }) : t("station.bar.hideTextNoKey"),
               buttons: [button("confirmHide", "hide", "pri"), button("closeSection", "keep")] };
    }
    if (section === "oneWindow") {
      return { title: t("station.bar.oneWindowTitle"), text: t(page?.monitors ? "station.bar.oneWindowText" : "station.bar.oneWindowManual"),
               buttons: [...(page?.monitors ? [button("wholeScreen", "wholeScreen", "pri")] : []), button("closeSection", "dontDraw")] };
    }
    if (section === "switchFailed") return { title: t("station.bar.switchFailed"), text: t("station.bar.switchFailedText"), buttons: [button("closeSection", "close")] };
    return null;
  }
  function view() {
    const theme = deps.theme?.() || "system";
    if (page?.attempt) return { theme, warn: true, title: t("station.bar.retrying", { i: page.attempt, total: page.attempts || page.attempt }), buttons: [button("stop", "stop", "stop")], details: null };
    return { theme, warn: false, title: page ? t("station.bar.watching", { n: page.viewers.length }) : t("station.bar.live"),
             buttons: [page?.requests ? { ...button("requests", "requests", "pri"), label: t("station.bar.requests", { n: page.requests }) } : null,
                       button("draw", "draw", page?.requests ? "" : "pri"), page && button("viewers", "viewers"), page?.monitors && button("screens", "changeScreen"),
                       page?.sound && button("sound", "sound"), button("hide", "hide"), button("stop", "stop", "stop")].filter(Boolean),
             details: details() };
  }
  function toolsView() {
    const tool = (name) => ({ act: "tool", arg: name, icon: name, label: t(`station.bar.tool.${name}`), on: pen.tool === name });
    return { theme: deps.theme?.() || "system", tools: TOOLS.map(tool), colors: COLORS.map((c) => ({ act: "color", arg: c, label: t(`station.bar.color.${c}`), on: pen.color === c })),
             rest: [{ act: "fade", icon: "fade", label: t("station.bar.tool.fade"), on: pen.fade }, { act: "undo", icon: "undo", label: t("station.bar.tool.undo") },
                    { act: "clear", icon: "clear", label: t("station.bar.tool.clear") }, { act: "done", icon: "done", label: t("station.bar.tool.done") }] };
  }

  // ---------- окна ----------
  function makeWindow(kind, bounds) {
    const win = new BrowserWindow({ ...bounds, show: false, frame: false, transparent: true, resizable: false, minimizable: false, maximizable: false, fullscreenable: false,
      skipTaskbar: true, focusable: kind === "draw", hasShadow: false, alwaysOnTop: true, enableLargerThanScreen: kind === "draw", movable: kind === "bar",
      backgroundColor: "#00000000", title: `MU Station · ${t("station.bar.live")}`,
      webPreferences: { preload: path.join(__dirname, "share-bar-preload.js"), contextIsolation: true, sandbox: true, nodeIntegration: false } });
    win.setAlwaysOnTop(true, ON_TOP);
    if (kind !== "draw") win.setContentProtection(true);
    win.webContents.on("will-navigate", (e) => e.preventDefault());
    Promise.resolve(win.loadFile(path.join(__dirname, kind === "draw" ? "share-draw.html" : "share-bar.html"))).catch(() => {});
    return win;
  }
  // Показываем пустым; содержимое — когда помощник подтвердил защиту. Она может слететь при показе: ставится и после него.
  function reveal(win) {
    const safe = (on) => win.webContents.send("bar:safe", on);
    safe(false);
    win.setContentProtection(true);
    win.showInactive();
    win.setContentProtection(true);
    deps.shield.start(win, (ok) => {
      if (ok !== false) return safe(ok === true);
      safe(false);
      win.hide();
      const what = win === tools ? "toolsUnsafe" : "barUnsafe";
      log(`bar: защита от захвата не встала (${what})`);
      if (win === tools) stopDrawing(); else blocked = true; // без панели из рисования не выйти мышью
      deps.notify(what);
      refresh();
    });
  }
  function conceal(win) { deps.shield.stop(win); win.webContents.send("bar:safe", false); win.hide(); }

  function refresh() {
    if (alive(bar)) {
      bar.webContents.send("bar:view", view());
      const show = bar.ready && !blocked && isShown({ live, hidden, attempt: page?.attempt || 0 });
      if (show && !bar.isVisible()) reveal(bar);
      else if (!show && bar.isVisible()) conceal(bar);
    }
    if (alive(tools)) tools.webContents.send("bar:tools", toolsView());
    if (alive(canvas)) canvas.webContents.send("draw:pen", pen);
    if (tray) try { tray.setContextMenu(Menu.buildFromTemplate(menu())); } catch (e) { log(`bar: меню: ${e && e.message}`); }
  }

  function menu() {
    const key = hotkey ? `\t${HOTKEY_TITLE}` : "";
    return [{ label: t(hidden || blocked ? "station.bar.menuShow" : "station.bar.menuHide") + key, click: hidden || blocked ? show : hide },
            ...(page?.requests ? [{ label: t("station.bar.requests", { n: page.requests }), click: openRequests }] : []),
            { type: "separator" }, { label: t("station.bar.menuStop"), click: () => deps.command({ type: "stop" }) }];
  }

  // ---------- трансляция ----------
  function makeBar() {
    const mine = bar = makeWindow("bar", boundsOf("bar", { w: 400, h: 48 }));
    mine.on("closed", () => { if (bar === mine) bar = null; });
    mine.webContents.once("did-finish-load", refresh);
  }

  /** Захват начался или перешёл на другой источник. */
  function begin() {
    // Источник другой, окно плашки то же: защиту перепроверяем сразу, не дожидаясь срока.
    if (live) { section = null; windows = null; if (alive(bar)) deps.shield.verify(bar); return dropDrawing(); }
    live = true; hidden = false; blocked = false; section = null; page = null; apps = null; windows = null; pendingDraw = false;
    home = shared().id; // «Сменить экран» плашку за собой не тянет
    try { hotkey = globalShortcut.register(HOTKEY, toggle) === true; } catch (_) { hotkey = false; }
    makeBar();
    try {
      tray = new Tray(nativeImage.createFromPath(deps.icon));
      tray.setToolTip(t("station.bar.trayTip"));
      tray.on("click", show);
    } catch (e) { tray = null; log(`bar: значок: ${e && e.message}`); }
    refresh();
  }

  function end() {
    if (!live) return;
    live = false; page = null; windows = null; section = null; hidden = false; pendingDraw = false; drag = null;
    clearTimeout(settle);
    stopDrawing();
    if (hotkey) try { globalShortcut.unregister(HOTKEY); } catch (_) {}
    hotkey = false;
    if (alive(bar)) { deps.shield.stop(bar); bar.close(); }
    bar = null;
    try { tray?.destroy(); } catch (_) {}
    tray = null;
  }

  /** Состояние от страницы ретранслятора. */
  function update(raw) {
    const next = live ? cleanState(raw) : null;
    if (!next) return;
    page = next;
    if (next.switched !== null) {
      const draw = pendingDraw && next.switched > 0;
      pendingDraw = false; // «Рисунок убран» поставил begin() этого же переключения — не прячем.
      section = !next.switched ? "switchFailed" : !draw && (section === "drawingGone" || (section === "oneWindow" && !deps.display())) ? section : null;
      if (draw) startDrawing();
    }
    refresh();
  }

  // ---------- скрыть и вернуть ----------
  function hide() {
    if (!explained) { hidden = false; section = "hideHint"; return refresh(); }
    section = null; hidden = true; refresh();
  }
  function confirmHide() {
    explained = true;
    save();
    hide();
  }
  function show() {
    if (!live) return;
    hidden = false; blocked = false; section = null;
    if (!alive(bar)) makeBar(); // окно закрылось не по нашей команде
    refresh();
  }
  function toggle() { if (live) hidden || blocked || !alive(bar) ? show() : hide(); }

  // ---------- рисование ----------
  function draw() {
    // Окно захватывается отдельно от экрана: рисунок поверх него зрители не увидят — говорим сразу.
    if (!deps.display()) { section = "oneWindow"; return refresh(); }
    section = null; startDrawing(); refresh();
  }
  function startDrawing() {
    const display = deps.display();
    if (!display || alive(canvas)) return;
    pen = { ...pen, tool: "pen" };
    canvas = makeWindow("draw", display.bounds);
    const mine = canvas;
    // Alt+F4 на холсте: вместе с окном-владельцем Windows уничтожает дочерние — сначала отцепляем плашку и инструменты.
    mine.on("close", detach);
    mine.on("closed", () => { if (canvas === mine) { canvas = null; stopDrawing(); } });
    mine.webContents.on("before-input-event", (e, input) => {
      if (input.type !== "keyDown") return;
      if (input.key === "Escape") { e.preventDefault(); stopDrawing(); }
      else if (input.control && String(input.code) === "KeyZ") { e.preventDefault(); mine.webContents.send("draw:undo"); }
    });
    mine.webContents.once("did-finish-load", () => {
      if (canvas !== mine) return;
      mine.show();
      mine.setBounds(display.bounds); // после показа: на мониторе с другим масштабом Windows меняет размер
      refresh();
    });
    // Клик по холсту поднимает его над остальными окнами; плашка и инструменты — его дочерние, поэтому всегда выше.
    tools = makeWindow("tools", boundsOf("tools", { w: 600, h: 72 }));
    try { tools.setParentWindow(mine); if (alive(bar)) { bar.setParentWindow(mine); deps.shield.verify(bar); } } catch (_) {}
    tools.webContents.once("did-finish-load", refresh);
  }
  function detach() {
    for (const win of [bar, tools]) if (alive(win)) { try { win.setParentWindow(null); deps.shield.verify(win); } catch (_) {} }
  }
  function stopDrawing() {
    detach();
    const old = [tools, canvas];
    tools = null; canvas = null;
    for (const win of old) if (alive(win)) { deps.shield.stop(win); win.close(); }
  }
  /** Показ перешёл на другой экран или экран изменился: рисунок стоял на прежнем — убираем и говорим об этом. */
  function dropDrawing() {
    if (alive(canvas)) { stopDrawing(); section = deps.display() ? "drawingGone" : "oneWindow"; }
    refresh();
  }
  /** Мониторы подключили, отключили или поменяли масштаб: рисунок убрать, плашку — на её место на том, что есть. */
  function displaysChanged() {
    drag = null;
    dropDrawing();
    place(bar);
    // Windows переставляет окна пропавшего монитора сама и позже нас.
    clearTimeout(settle);
    settle = setTimeout(() => place(bar), SETTLE_MS);
    settle.unref?.();
  }

  // ---------- перетаскивание ----------
  // Ведём окно сами, а не через app-region: так тянется и окно без фокуса, край держится сразу, место известно точно.
  function dragged(win, phase) {
    if (phase === "start") { drag = { win, from: screen.getCursorScreenPoint(), bounds: win.getBounds(), moved: false }; return; }
    if (drag?.win !== win) return;
    if (phase === "end") { if (drag.moved) save(); drag = null; return; }
    const at = screen.getCursorScreenPoint(), dx = at.x - drag.from.x, dy = at.y - drag.from.y;
    if (!drag.moved && !dx && !dy) return;
    drag.moved = true;
    const display = screen.getDisplayNearestPoint(at), a = areaOf(display);
    const next = placed(spotOf({ ...drag.bounds, x: drag.bounds.x + dx, y: drag.bounds.y + dy }, a), win.size, a);
    spots[kindOf(win)] = { display: display.id, ...spotOf(next, a) };
    place(win);
  }

  /** Запросы — в окне MU Station под холстом: клики должны проходить сквозь него. */
  function openRequests() { if (alive(canvas)) setPen({ tool: "mouse" }); deps.openWindow(); }
  function setPen(change) {
    pen = { ...pen, ...change };
    // «Мышь»: рисунок остаётся, клики проходят в программы под ним.
    if (alive(canvas)) canvas.setIgnoreMouseEvents(pen.tool === "mouse");
    refresh();
  }

  // ---------- кнопки ----------
  const flip = (name) => { section = section === name ? null : name; refresh(); };
  function monitor(n, thenDraw = false) {
    if (!page?.monitors || !deps.monitors().list.some((d) => d.n === n)) return;
    pendingDraw = thenDraw;
    deps.allowMonitor(n);
    deps.command({ type: "monitor", n });
  }
  const ACTIONS = {
    draw, hide, confirmHide,
    closeSection: () => { section = null; refresh(); },
    viewers: () => flip("viewers"), 
    screens: () => {
      windows = null; flip("screens");
      if (section !== "screens") return;
      const got = (list) => { windows = (Array.isArray(list) ? list : []).filter((w) => typeof w?.id === "string").slice(0, 60).map((w) => ({ id: w.id, name: line(w.name), on: !!w.on })); refresh(); };
      Promise.resolve(deps.windows()).then(got, () => got([]));
    },
    sound: () => {
      flip("sound");
      if (section === "sound") Promise.resolve(deps.audioApps()).then((list) => { apps = programs(list); refresh(); }, () => {});
    },
    monitor: (n) => monitor(n),
    // Только окно из показанного списка; уже показываемое — нечего менять.
    window: (id) => {
      const picked = page?.monitors && (windows || []).find((w) => w.id === id);
      if (!picked) return;
      if (picked.on) { section = null; return refresh(); }
      pendingDraw = false;
      deps.allowMonitor(PICKED_WINDOW, id);
      deps.command({ type: "monitor", n: PICKED_WINDOW });
    },
    wholeScreen: () => monitor(deps.windowMonitor(), true),
    mute: (name) => {
      if (!page?.sound || typeof name !== "string" || ![...page.muted, ...(apps || [])].includes(name)) return;
      page.muted = page.muted.includes(name) ? page.muted.filter((m) => m !== name) : [...page.muted, name];
      deps.command({ type: "mute", muted: page.muted });
      refresh();
    },
    requests: openRequests,
    copyId: () => { if (page?.id) deps.copyText(page.id); },
    stop: () => deps.command({ type: "stop" }),
    tool: (name) => { if (TOOLS.includes(name)) setPen({ tool: name }); },
    color: (name) => { if (COLORS.includes(name)) setPen({ color: name }); },
    fade: () => setPen({ fade: !pen.fade }),
    undo: () => { if (alive(canvas)) canvas.webContents.send("draw:undo"); },
    clear: () => { if (alive(canvas)) canvas.webContents.send("draw:clear"); },
    done: () => stopDrawing(),
  };
  const owner = (e) => [bar, tools].find((win) => alive(win) && e?.sender === win.webContents) || null;
  ipcMain.on("bar:act", (e, name, arg) => {
    if (!live || !owner(e) || typeof name !== "string" || !Object.hasOwn(ACTIONS, name)) return;
    try { ACTIONS[name](arg); } catch (err) { log(`bar: ${name}: ${err && err.message}`); }
  });
  ipcMain.on("bar:size", (e, size) => {
    const win = owner(e);
    if (!win || !Number.isFinite(size?.w) || !Number.isFinite(size?.h)) return;
    win.size = size;
    place(win);
    if (win === tools) { if (!win.isVisible()) reveal(win); return; }
    win.ready = true;
    if (!win.isVisible()) refresh();
  });

  ipcMain.on("bar:drag", (e, phase) => { const win = owner(e); if (win?.size) dragged(win, phase); });

  return { begin, end, update, refresh, toggle, show, hide, stopDrawing, dropDrawing, displaysChanged, menu, view, toolsView, act: (name, arg) => ACTIONS[name]?.(arg),
           get state() { return { live, hidden, blocked, section, hotkey, drawing: alive(canvas), pen: { ...pen } }; } };
}

module.exports = { createShareBar, cleanState, isShown, placed, cleanSpot, HOTKEY, HOTKEY_TITLE };
