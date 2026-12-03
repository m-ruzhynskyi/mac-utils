"use strict";
// Обои «Зимы» (этап 7): поставить свои зимние обои на все экраны и вернуть прежние. Только по явному действию в окне
// настроек — сама зима обои не трогает никогда. Картинку рисует окно настроек (winter/wallpapers.js) и присылает PNG;
// здесь — проверка, файл в userData, запомнить прежние обои каждого монитора и вызвать mu-winter.exe wallpaper.
const fs = require("fs");
const path = require("path");

const PNG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const MAX_BYTES = 120 * 1024 * 1024;
const MAX_SIDE = 7680;

/** Строка `wallpaper get` → [{ id, path, x, y, w, h }]; мусор → []. */
function parseMonitors(line) {
  try {
    const v = JSON.parse(String(line).trim());
    if (!v || !Array.isArray(v.m)) return [];
    return v.m.filter((m) => Array.isArray(m) && typeof m[0] === "string" && m[0] && typeof m[1] === "string")
      .map(([id, p, x, y, w, h]) => ({ id, path: p, x: Number(x) || 0, y: Number(y) || 0, w: Number(w) || 0, h: Number(h) || 0 }));
  } catch (_) { return []; }
}
const okOf = (line) => { try { return JSON.parse(String(line).trim()).ok === 1; } catch (_) { return false; } };

/** Размер картинки: самый большой монитор в физических пикселях (обои растягиваются с заполнением). */
function neededSize(displays) {
  let w = 1920, h = 1080;
  for (const d of displays || []) {
    const k = d.scaleFactor || 1, dw = Math.round(d.bounds.width * k), dh = Math.round(d.bounds.height * k);
    if (dw * dh > w * h) { w = dw; h = dh; }
  }
  const s = Math.min(1, MAX_SIDE / Math.max(w, h));
  return { w: Math.round(w * s), h: Math.round(h * s) };
}

/**
 * dir — папка для картинок; stateFile — что стоит сейчас и что было до нас; run(args) → Promise<stdout> (mu-winter.exe);
 * ids — допустимые обои.
 */
function createWallpapers({ dir, stateFile, run, ids, log = () => {}, exists = fs.existsSync }) {
  const read = () => { try { const v = JSON.parse(fs.readFileSync(stateFile, "utf8")); return { current: ids.includes(v.current) ? v.current : null, previous: Array.isArray(v.previous) ? v.previous : null }; } catch (_) { return { current: null, previous: null }; } };
  let state = read();
  const save = () => { try { fs.mkdirSync(path.dirname(stateFile), { recursive: true }); fs.writeFileSync(stateFile, JSON.stringify(state)); } catch (e) { log(`winter: обои: ${e && e.message}`); } };
  const ours = (p) => !!p && path.resolve(p).toLowerCase().startsWith(path.resolve(dir).toLowerCase() + path.sep);
  let busy = false;

  /** Поставить обои id на все экраны; bytes — PNG от окна настроек. */
  async function apply(id, bytes, size) {
    if (busy) return { ok: false, error: "busy" };
    if (!ids.includes(id)) return { ok: false, error: "id" };
    const buf = Buffer.isBuffer(bytes) ? bytes : bytes instanceof Uint8Array || bytes instanceof ArrayBuffer ? Buffer.from(bytes) : null;
    if (!buf || buf.length < 64 || buf.length > MAX_BYTES || !buf.subarray(0, 8).equals(PNG)) return { ok: false, error: "image" };
    const w = Math.min(MAX_SIDE, Math.max(1, Math.round(Number(size && size.w) || 0))), h = Math.min(MAX_SIDE, Math.max(1, Math.round(Number(size && size.h) || 0)));
    busy = true;
    try {
      fs.mkdirSync(dir, { recursive: true });
      const file = path.join(dir, `${id}-${w}x${h}.png`);
      fs.writeFileSync(file, buf);
      const monitors = parseMonitors(await run(["wallpaper", "get"]));
      // Прежние запоминаем один раз — пока не вернули: смена одних наших обоев на другие их не затирает.
      if (!state.previous) {
        const prev = monitors.filter((m) => !ours(m.path)).map((m) => [m.id, m.path]);
        if (prev.length) state.previous = prev;
      }
      const ok = okOf(await run(["wallpaper", "set", "*", file]));
      if (ok) state.current = id;
      save();
      log(`winter: обои ${id} ${w}×${h} — ${ok ? "поставлены" : "не получилось"}`);
      return { ok, error: ok ? null : "set" };
    } catch (e) {
      log(`winter: обои: ${e && e.message}`);
      return { ok: false, error: "set" };
    } finally { busy = false; }
  }

  /** Вернуть обои, что стояли до нас, — каждому монитору свои. */
  async function restore() {
    if (busy || !state.previous) return { ok: false, error: busy ? "busy" : "nothing" };
    busy = true;
    try {
      const monitors = parseMonitors(await run(["wallpaper", "get"]));
      const present = new Set(monitors.map((m) => m.id));
      let done = 0;
      for (const [id, p] of state.previous) {
        if (!p || !exists(p)) continue;
        const target = present.has(id) ? id : null;
        if (!target) continue;
        if (okOf(await run(["wallpaper", "set", target, p]))) done++;
      }
      // Мониторы сменились: ставим первую из прежних на все.
      if (!done) {
        const first = state.previous.find(([, p]) => p && exists(p));
        if (first && okOf(await run(["wallpaper", "set", "*", first[1]]))) done++;
      }
      if (done) { state = { current: null, previous: null }; save(); }
      log(`winter: обои — ${done ? "вернули прежние" : "прежние не нашлись"}`);
      return { ok: done > 0, error: done ? null : "missing" };
    } catch (e) {
      log(`winter: обои: ${e && e.message}`);
      return { ok: false, error: "set" };
    } finally { busy = false; }
  }

  return { apply, restore, get view() { return { current: state.current, canRestore: !!state.previous, busy }; } };
}

module.exports = { createWallpapers, parseMonitors, neededSize };
