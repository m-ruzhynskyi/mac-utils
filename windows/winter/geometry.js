"use strict";
// Что прислал mu-winter.exe (физические пиксели всего рабочего стола) → окна и панель задач каждого монитора
// в его локальных DIP (0,0 — левый верх монитора). Чистые функции: тесты в Node (tests/winter/geometry.test.cjs).
// Перевод — от физической рамки монитора (screen.dipToScreenRect у Electron) к его DIP-размеру: так же, как окно меток
// Share (overlay-place.js), без DIP-арифметики Electron между мониторами с разным масштабом.

const FLAG = { topmost: 1, maximized: 2, hiddenFromCapture: 4, toolwindow: 8 };
/** SHQueryUserNotificationState: 2 — полноэкранная программа, 3 — игра (Direct3D), 4 — презентация. */
const FULLSCREEN_STATES = new Set([2, 3, 4]);

/** Строка JSON от помощника → данные или null (оборванная строка, мусор). */
function parseHelperLine(line) {
  let raw;
  try { raw = JSON.parse(String(line)); } catch (_) { return null; }
  if (!raw || typeof raw !== "object" || !Array.isArray(raw.w)) return null;
  const num = (v) => (Number.isFinite(v) ? v : 0);
  const windows = [];
  for (const a of raw.w) {
    if (!Array.isArray(a) || a.length < 7) continue;
    const [hwnd, pid, x, y, w, h, flags] = a.map(num);
    if (!(w > 0 && h > 0)) continue;
    windows.push({ hwnd, pid, x, y, w, h, flags });
  }
  const rects = (list) => (Array.isArray(list) ? list.filter((r) => Array.isArray(r) && r.length >= 4).map((r) => ({ x: num(r[0]), y: num(r[1]), w: num(r[2]), h: num(r[3]) })) : []);
  const names = {};
  if (raw.names && typeof raw.names === "object") {
    for (const [pid, name] of Object.entries(raw.names)) if (typeof name === "string" && name.length < 260) names[pid] = name;
  }
  return {
    windows, bars: rects(raw.bars), monitors: rects(raw.m),
    autohide: raw.autohide === 1, centered: raw.centered !== 0,
    qu: num(raw.qu), fg: num(raw.fg), names,
  };
}

const fullscreenApp = (payload) => !!payload && FULLSCREEN_STATES.has(payload.qu);

/**
 * На каких мониторах полный экран (SHQueryUserNotificationState общий на всю систему — уточняем по окнам): монитор,
 * который целиком закрывает самое переднее его окно. null — полного экрана нет. "all" — только для игры Direct3D (3),
 * у которой окна в списке может не быть: тогда везде. «Занят» (2) и презентация (4) без окна на весь монитор — не полный
 * экран: QUNS_BUSY бывает и без него, и тогда зима пропадала бы со всех мониторов насовсем.
 */
function fullscreenMonitors(payload) {
  if (!fullscreenApp(payload)) return null;
  const out = [];
  for (const m of payload.monitors) {
    const front = payload.windows.find((w) => !(w.flags & FLAG.toolwindow) && intersects(w, m));
    if (front && front.x <= m.x + 1 && front.y <= m.y + 1 && front.x + front.w >= m.x + m.w - 1 && front.y + front.h >= m.y + m.h - 1) out.push(m);
  }
  return out.length ? out : payload.qu === 3 ? "all" : null;
}
/** Физическая рамка монитора Electron {x, y, width, height} — среди мониторов с полным экраном? */
const coveredBy = (list, phys) => list === "all" || (Array.isArray(list) && list.some((m) => Math.abs(m.x - phys.x) <= 2 && Math.abs(m.y - phys.y) <= 2 && Math.abs(m.w - phys.width) <= 2 && Math.abs(m.h - phys.height) <= 2));
const frontmostExe = (payload) => (payload && payload.fg ? payload.names[String(payload.fg)] || null : null);

const intersects = (a, b) => a.x < b.x + b.w && a.x + a.w > b.x && a.y < b.y + b.h && a.y + a.h > b.y;

/** Физический прямоугольник → локальные DIP монитора. phys — {x, y, width, height}, size — DIP-размер {width, height}. */
function toLocal(r, phys, size) {
  const kx = size.width / phys.width, ky = size.height / phys.height;
  return { x: (r.x - phys.x) * kx, y: (r.y - phys.y) * ky, w: r.w * kx, h: r.h * ky };
}

/** Край, к которому прижата панель задач (по физической рамке монитора). */
function barEdge(bar, mon) {
  const horizontal = bar.w >= bar.h;
  if (horizontal) return Math.abs(bar.y - mon.y) <= Math.abs(bar.y + bar.h - (mon.y + mon.h)) ? "top" : "bottom";
  return Math.abs(bar.x - mon.x) <= Math.abs(bar.x + bar.w - (mon.x + mon.w)) ? "left" : "right";
}

/**
 * Окна и панель задач одного монитора.
 * display — { bounds: {width, height} } (DIP), phys — его физическая рамка {x, y, width, height}.
 * Окна, задевающие монитор, — спереди назад (как прислал помощник), рамки локальные: кромки за экраном обрежет ядро.
 */
function forDisplay(payload, display, phys) {
  const mon = { x: phys.x, y: phys.y, w: phys.width, h: phys.height };
  const size = display.bounds;
  const windows = [];
  for (const w of payload.windows) {
    if (!intersects(w, mon)) continue;
    windows.push({
      id: w.hwnd, pid: w.pid, exe: payload.names[String(w.pid)] || null,
      frame: toLocal(w, phys, size),
      topmost: !!(w.flags & FLAG.topmost), maximized: !!(w.flags & FLAG.maximized),
      hiddenFromCapture: !!(w.flags & FLAG.hiddenFromCapture),
    });
  }
  let taskbar = null;
  // Панель этого монитора: её центр внутри монитора (основная и Shell_SecondaryTrayWnd на остальных).
  const bar = payload.bars.find((b) => {
    const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
    return cx >= mon.x && cx < mon.x + mon.w && cy >= mon.y && cy < mon.y + mon.h;
  });
  if (bar) taskbar = { frame: toLocal(bar, phys, size), edge: barEdge(bar, mon), autohide: payload.autohide, centered: payload.centered };
  return { windows, taskbar };
}

/** Ключ монитора для настроек и сохранённой сцены: id дисплея Electron стабилен, пока монитор подключён к тому же порту. */
const displayKey = (display) => String(display.id);

/** Подпись монитора в настройках: «Монитор 1 · основной · 2560×1440». Без имён устройств. */
function displayTitle(display, index, primaryId) {
  const phys = display.size && display.scaleFactor ? `${Math.round(display.size.width * display.scaleFactor)}×${Math.round(display.size.height * display.scaleFactor)}` : "";
  const { t } = require("../i18n"); // подпись — на текущем языке (окно настроек перезагружается при смене)
  return [t("winter.display.title", { n: index + 1 }), display.id === primaryId ? t("winter.display.primary") : null, phys || null].filter(Boolean).join(" · ");
}

/** Строка помощника {"alt":0|1} — зажат ли Alt (для Alt-клика по сугробу); иначе null. */
/** Строка помощника {"cur":[x,y]} — курсор в физических пикселях; не она — null. */
function parseCurLine(line) {
  const s = String(line);
  if (!s.startsWith('{"cur":')) return null;
  try {
    const v = JSON.parse(s).cur;
    return Array.isArray(v) && v.length === 2 && v.every(Number.isFinite) ? { x: v[0], y: v[1] } : null;
  } catch (_) { return null; }
}

function parseAltLine(line) {
  const s = String(line);
  if (!s.startsWith('{"alt":')) return null;
  try { const v = JSON.parse(s); return v && typeof v === "object" && !Array.isArray(v.w) ? Number(v.alt) === 1 : null; } catch (_) { return null; }
}

/** Строка помощника-флага {"<key>":0|1} → true/false; другая строка → null. */
function parseFlagLine(line, key) {
  const s = String(line);
  if (!s.startsWith(`{"${key}":`)) return null;
  try { const v = JSON.parse(s); return v && typeof v === "object" && !Array.isArray(v.w) ? Number(v[key]) === 1 : null; } catch (_) { return null; }
}
/** {"mic":0|1} — занят ли микрофон. */
const parseMicLine = (line) => parseFlagLine(line, "mic");
/** {"sun":0|1} — идёт ли сеанс Sunshine. */
const parseSunLine = (line) => parseFlagLine(line, "sun");

module.exports = { FLAG, parseHelperLine, parseCurLine, parseAltLine, parseMicLine, parseSunLine, fullscreenApp, fullscreenMonitors, coveredBy, frontmostExe, toLocal, barEdge, forDisplay, displayKey, displayTitle };
