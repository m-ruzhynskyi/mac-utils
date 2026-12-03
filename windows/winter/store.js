"use strict";
// Файлы «Зимы» в %APPDATA%\Mac Utils Share: winter-settings.json (настройки) и winter-scene.json (сцена: сколько снега
// на земле у каждого монитора, позже — снеговики и ёлка). Запись — через временный файл и rename: оборванная запись
// не портит прежний файл. Битый или чужой файл — значения по умолчанию, без падения.
const fs = require("fs");
const path = require("path");

class JsonFile {
  /** normalize(raw) → данные; вызывается и на чтении, и на записи. */
  constructor(file, normalize, { fsys = fs } = {}) {
    this.file = file;
    this.normalize = normalize;
    this.fs = fsys;
    this.data = normalize(this.read());
    this.timer = null;
  }

  read() {
    try { return JSON.parse(this.fs.readFileSync(this.file, "utf8")); } catch (_) { return null; }
  }

  set(next) {
    this.data = this.normalize(next);
    this.write();
    return this.data;
  }

  write() {
    clearTimeout(this.timer); this.timer = null;
    try {
      this.fs.mkdirSync(path.dirname(this.file), { recursive: true });
      const tmp = `${this.file}.tmp`;
      this.fs.writeFileSync(tmp, JSON.stringify(this.data, null, 1));
      this.fs.renameSync(tmp, this.file);
      return true;
    } catch (_) { return false; }
  }

  /** Отложенная запись (сцена меняется часто): не чаще раза в delay мс; flush() — сразу (выход). */
  setLater(next, delay = 5000) {
    this.data = this.normalize(next);
    if (!this.timer) { this.timer = setTimeout(() => this.write(), delay); this.timer.unref?.(); }
  }

  flush() { if (this.timer) this.write(); }
}

/** Сцена: { displays: { [key]: { ground: 0…1 } } } — только числа, без имён окон и программ. */
function normalizeScene(raw) {
  const out = { displays: {} };
  const src = raw && typeof raw === "object" && raw.displays && typeof raw.displays === "object" ? raw.displays : {};
  for (const [key, v] of Object.entries(src)) {
    if (!/^[\w.-]{1,40}$/.test(key) || !v || typeof v !== "object") continue;
    const ground = Number(v.ground);
    out.displays[key] = { ground: Number.isFinite(ground) ? Math.min(1, Math.max(0, ground)) : 0 };
    const decor = normalizeDecor(v.decor);
    if (decor.length) out.displays[key].decor = decor;
  }
  return out;
}

/** Снеговики и ёлки экрана: [{kind, tiers, scale, x, onDock, seed}] — только числа, не больше 13 (10 + 3). */
function normalizeDecor(raw) {
  if (!Array.isArray(raw)) return [];
  const num = (v, a, b, d) => { const n = Number(v); return Number.isFinite(n) ? Math.min(b, Math.max(a, n)) : d; };
  const out = [];
  for (const d of raw.slice(0, 13)) {
    if (!d || (d.kind !== "snowman" && d.kind !== "tree")) continue;
    const tiers = Array.isArray(d.tiers) ? d.tiers.slice(0, 3).map((r) => Math.round(num(r, 1, 23, 6) * 1000) / 1000) : [];
    if (d.kind === "snowman" && !tiers.length) continue;
    out.push({ kind: d.kind, tiers: d.kind === "snowman" ? tiers : [], scale: Math.round(num(d.scale, 0.5, 2, 1) * 1000) / 1000,
      x: Math.round(num(d.x, 0, 100000, 0) * 10) / 10, onDock: false, seed: Math.round(num(d.seed, 1, 100000, 1)) });
  }
  return out;
}

module.exports = { JsonFile, normalizeScene, normalizeDecor };
