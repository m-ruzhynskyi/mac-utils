"use strict";
// MU Link §7.2: приём файлов Mac → ПК в «Рабочий стол\С Mac». Имена — безопасные для Windows и только внутри папки;
// недокачанное — `<имя>.mu-part` рядом, по sha256 + size находится после переподключения (7 дней); место — до начала.
// Логика без Electron: тесты — node --test (tests/link/files.test.cjs).
const fs = require("fs");
const fsp = fs.promises;
const path = require("path");
const crypto = require("crypto");

const FILES = {
  ackEvery: 4 * 1024 * 1024,
  reserve: 64 * 1024 * 1024,
  partialDays: 7,
  maxSegment: 255,
  maxName: 1024,
};
const RESERVED = /^(con|prn|aux|nul|com[1-9¹²³]|lpt[1-9¹²³]|conin\$|conout\$)(\..*)?$/i;

/** Один сегмент имени для Windows: запрещённые символы → «_», без точек и пробелов в конце, зарезервированные — с «_». */
function cleanSegment(seg) {
  let s = String(seg).replace(/[<>:"\\|?*\u0000-\u001f\u007f]/g, "_").replace(/[. ]+$/g, "");
  if (!s) return null;
  if (RESERVED.test(s)) s = "_" + s;
  if (s.length > FILES.maxSegment) {
    const ext = path.extname(s);
    s = ext && ext.length < 32 ? s.slice(0, FILES.maxSegment - ext.length) + ext : s.slice(0, FILES.maxSegment);
  }
  return s;
}

/**
 * Имя из `file-offer` → массив безопасных сегментов, или null (`bad-name`).
 * Нельзя: пустое, абсолютное (`/x`, `C:…`, `\\server`), сегменты `.`/`..`/пустые, длиннее 1024.
 */
function safeRelative(name) {
  if (typeof name !== "string") return null;
  // С Mac имена приходят и разложенными (NFD: «й» = «и» + знак) — на ПК к NFC, иначе «отчёт» ≠ «отчёт».
  name = name.normalize("NFC");
  if (!name || name.length > FILES.maxName) return null;
  if (name.startsWith("/") || name.startsWith("\\") || /^[a-zA-Z]:/.test(name)) return null;
  const raw = name.split("/");
  if (raw.some((p) => p === "" || p === "." || p === "..")) return null;
  // Обратная косая внутри сегмента — не разделитель (Mac), а символ: заменяется вместе с прочими.
  const out = raw.map(cleanSegment);
  if (out.some((p) => !p)) return null;
  return out;
}

/** Путь внутри папки, или null, если после разрешения он вне её. */
function inside(base, segments) {
  const root = path.resolve(base);
  const full = path.resolve(root, ...segments);
  const rel = path.relative(root, full);
  if (!rel || rel.startsWith("..") || path.isAbsolute(rel)) return null;
  return full;
}

/** Временный файл рядом с целевым: «<имя>.mu-part», имя — не длиннее 255 (длинное укорачивается). */
function partPath(target) {
  const dir = path.dirname(target);
  let base = path.basename(target);
  const suffix = ".mu-part";
  if (base.length + suffix.length > FILES.maxSegment) base = base.slice(0, FILES.maxSegment - suffix.length);
  return path.join(dir, base + suffix);
}

/** Свободное имя: «отчёт.xlsx» занято → «отчёт (2).xlsx», «отчёт (3).xlsx»… */
async function freeName(full, exists = (p) => fsp.access(p).then(() => true, () => false)) {
  if (!(await exists(full))) return full;
  const dir = path.dirname(full), ext = path.extname(full), base = path.basename(full, ext);
  for (let n = 2; n < 10000; n++) {
    const candidate = path.join(dir, `${base} (${n})${ext}`);
    if (!(await exists(candidate))) return candidate;
  }
  return path.join(dir, `${base} (${Date.now()})${ext}`);
}

async function sha256File(file) {
  const hash = crypto.createHash("sha256");
  await new Promise((resolve, reject) => {
    fs.createReadStream(file).on("data", (d) => hash.update(d)).on("end", resolve).on("error", reject);
  });
  return hash.digest("hex");
}

/** Свободно байт на диске папки (Node ≥ 18.15: fs.statfs). Нет данных — Infinity. */
async function freeBytes(dir) {
  try { const st = await fsp.statfs(dir); return Number(st.bavail) * Number(st.bsize); } catch (_) { return Infinity; }
}

/**
 * Приём файлов. Общий на все соединения: индекс недокачанного (`sha256-size` → временный файл) — в JSON (userData).
 * folder(): папка «С Mac»; free(dir): свободно байт; enabled(): приём включён.
 */
class FileReceiver {
  constructor(o = {}) {
    this.folder = o.folder;
    this.indexFile = o.indexFile || null;
    this.free = o.free || freeBytes;
    this.enabled = o.enabled || (() => true);
    this.now = o.now || (() => Date.now());
    this.log = o.log || (() => {});
    // Файл принят целиком ({ name, path, size }): MU Station показывает тост и пишет в «Пока вас не было».
    this.onReceived = o.onReceived || (() => {});
    this.index = this.loadIndex();
  }

  loadIndex() {
    if (!this.indexFile) return {};
    try { return JSON.parse(fs.readFileSync(this.indexFile, "utf8")) || {}; } catch (_) { return {}; }
  }

  async saveIndex() {
    if (!this.indexFile) return;
    try { await fsp.writeFile(this.indexFile, JSON.stringify(this.index)); } catch (_) {}
  }

  /** Убрать недокачанное старше 7 дней (и записи без файла). */
  async cleanup() {
    const limit = this.now() - FILES.partialDays * 86400000;
    for (const [key, e] of Object.entries(this.index)) {
      const gone = !(await fsp.access(e.temp).then(() => true, () => false));
      if (gone || e.at < limit) {
        if (!gone) await fsp.rm(e.temp, { force: true });
        delete this.index[key];
      }
    }
    await this.saveIndex();
  }

  /**
   * `file-offer` → { accept: { offset, name } , state } | { cancel: reason }.
   * state — для кусков этого файла (держит сессия).
   */
  async offer(f) {
    if (!this.enabled()) return { cancel: "disabled" };
    const size = Number(f.size), batchSize = Number.isFinite(Number(f.batchSize)) ? Number(f.batchSize) : size;
    if (!Number.isSafeInteger(size) || size < 0 || typeof f.file !== "string" || !/^[0-9a-f]{64}$/i.test(String(f.sha256 || ""))) {
      return { cancel: "bad-name" };
    }
    const segments = safeRelative(f.name);
    const base = this.folder();
    const target = segments && inside(base, segments);
    if (!target) return { cancel: "bad-name" };
    const sha = String(f.sha256).toLowerCase();
    const key = `${sha}-${size}`;
    try {
      await fsp.mkdir(path.dirname(target), { recursive: true });
      let entry = this.index[key];
      let have = 0;
      if (entry) {
        const st = await fsp.stat(entry.temp).catch(() => null);
        if (st && st.size <= size) have = st.size; else { await fsp.rm(entry.temp, { force: true }); entry = null; }
      }
      if (!entry) {
        const temp = await freeName(partPath(target));
        await fsp.writeFile(temp, Buffer.alloc(0));
        entry = { temp, at: this.now() };
        this.index[key] = entry;
      }
      entry.target = target;
      entry.at = this.now();
      if ((await this.free(path.dirname(target))) < Math.max(0, batchSize - have) + FILES.reserve) {
        if (have === 0) { await fsp.rm(entry.temp, { force: true }); delete this.index[key]; }
        await this.saveIndex();
        return { cancel: "no-space" };
      }
      await this.saveIndex();
      const name = path.relative(path.resolve(base), target).split(path.sep).join("/");
      return { accept: { offset: have, name }, state: { file: String(f.file).toLowerCase(), key, sha, size, temp: entry.temp, target, got: have, acked: have, base } };
    } catch (e) {
      this.log(`files: не принять «${f.name}»: ${e && e.message}`);
      return { cancel: "io" };
    }
  }

  /** Кусок → ответы: [{ type, fields }]. Ошибка порядка/записи — file-cancel io. Собрали size — проверка и file-done. */
  async chunk(st, chunk) {
    if (chunk.offset !== st.got || st.got + chunk.data.length > st.size) return this.fail(st, "io");
    try {
      const fh = await fsp.open(st.temp, "r+");
      try { await fh.write(chunk.data, 0, chunk.data.length, st.got); } finally { await fh.close(); }
    } catch (e) {
      return this.fail(st, "io");
    }
    st.got += chunk.data.length;
    const out = [];
    if (st.got - st.acked >= FILES.ackEvery || st.got === st.size) {
      st.acked = st.got;
      out.push({ type: "file-ack", fields: { file: st.file, offset: st.got } });
    }
    if (st.got === st.size) out.push(...(await this.finish(st)));
    return out;
  }

  /** Всё записано: sha256 → свободное имя → переименовать → file-done. */
  async finish(st) {
    try {
      const sha = await sha256File(st.temp);
      if (sha !== st.sha) {
        await fsp.rm(st.temp, { force: true });
        delete this.index[st.key];
        await this.saveIndex();
        return [{ type: "file-cancel", fields: { file: st.file, reason: "bad-hash" } }];
      }
      const final = await freeName(st.target);
      if (!inside(st.base, [path.relative(path.resolve(st.base), final)])) return this.fail(st, "bad-name");
      await fsp.rename(st.temp, final);
      delete this.index[st.key];
      await this.saveIndex();
      const name = path.relative(path.resolve(st.base), final).split(path.sep).join("/");
      this.log(`files: «${name}» (${st.size} байт) — в «С Mac»`);
      try { this.onReceived({ name, path: final, size: st.size }); } catch (_) {}
      return [{ type: "file-done", fields: { file: st.file, name } }];
    } catch (e) {
      return this.fail(st, "io");
    }
  }

  async fail(st, reason) {
    await fsp.rm(st.temp, { force: true }).catch(() => {});
    delete this.index[st.key];
    await this.saveIndex();
    return [{ type: "file-cancel", fields: { file: st.file, reason } }];
  }

  /** Mac отменил без связи и сказал после переподключения: убрать недокачанное по ключу sha256 + size. */
  async cancelKey(sha256, size) {
    const key = `${String(sha256 || "").toLowerCase()}-${Number(size)}`;
    const e = this.index[key];
    if (!e) return false;
    await fsp.rm(e.temp, { force: true }).catch(() => {});
    delete this.index[key];
    await this.saveIndex();
    this.log(`files: отменённое без связи — недокачанное убрано`);
    return true;
  }

  /** Mac отменил: временный файл удалить. */
  async cancel(st) {
    if (!st) return;
    await fsp.rm(st.temp, { force: true }).catch(() => {});
    delete this.index[st.key];
    await this.saveIndex();
  }
}

module.exports = { FILES, cleanSegment, safeRelative, inside, freeName, partPath, FileReceiver, sha256File };
