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
  }
  return out;
}

module.exports = { JsonFile, normalizeScene };
