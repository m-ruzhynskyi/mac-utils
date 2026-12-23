"use strict";
// MU Link §7.2: приём файлов Mac → ПК в «Рабочий стол\С Mac» или в папку под курсором (`file-target` с `batch`).
// Имена — безопасные для Windows и только внутри папки; недокачанное — `<имя>.mu-part` рядом, по sha256 + size находится
// после переподключения (7 дней); место — до начала. Готовый файл получает метку «из интернета» (Zone.Identifier).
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
  maxBatches: 200, // папок пакетов в mu-link-batches.json — старые выкидываются
  // Новые файлы в папку пакета — только пока пакет живой: не дольше 10 мин после file-target или прошлого файла пакета,
  // и только от того Mac, что его бросил (ревью pc-files №2, Р2-1). Докачка по ключу sha256 + size — как раньше, 7 дней.
  bindMs: 10 * 60 * 1000,
};
const RESERVED = /^(con|prn|aux|nul|com[1-9¹²³]|lpt[1-9¹²³]|conin\$|conout\$) *(\..*)?$/i;
// Аудит F13: файлы, которые Проводник исполняет или читает уже при просмотре папки (ярлыки, библиотеки, оформление папки).
const SHELL_FILES = /^(desktop\.ini|autorun\.inf|folder\.htt)$/i;
const SHELL_TYPES = /\.(lnk|url|website|pif|scf|library-ms|search-ms|searchconnector-ms|appref-ms|settingcontent-ms|\{[0-9a-f-]{36}\})$/i;
// Аудит F17: что Windows запускает двойным щелчком или грузит как код, и образы дисков с программами. Без метки «из
// интернета» SmartScreen их не проверит — такие файлы не принимаются.
const PROGRAMS = new RegExp("\\.(" + [
  "exe|com|scr|cpl|dll|ocx|sys|xll|msc|gadget|application", "msi|msp|mst|msix|msixbundle|appx|appxbundle|appinstaller|diagcab",
  "bat|cmd|ps1|psm1|psd1|ps1xml|vbs|vbe|vb|js|jse|ws|wsf|wsh|wsc|sct|hta|chm|hlp|inf|reg", "jar|jnlp|py|pyw|pyz|pyzw|pl|rb|sh",
  "iso|img|vhd|vhdx",
].join("|") + ")$", "i");

/**
 * Один сегмент имени для Windows: запрещённые, управляющие и невидимые/направляющие символы Юникода (Cf: U+200B–U+200F,
 * U+202A–U+202E, U+2066–U+2069, U+FEFF…) → «_» («отчёт‮fdp.exe» не притворится PDF); без точек и пробелов в конце;
 * зарезервированные («CON», «CON .txt») и служебные Проводника (desktop.ini) — с «_» впереди, служебные типы (.lnk, .url,
 * .library-ms, папка с CLSID…) — с «_» в конце: «ярлык.lnk_» Windows как ярлык не откроет.
 */
function cleanSegment(seg) {
  let s = String(seg).replace(/[<>:"\\|?*\u0000-\u001f\u007f]|\p{Cf}/gu, "_").replace(/[. ]+$/g, "");
  if (!s) return null;
  if (s.length > FILES.maxSegment) {
    const ext = path.extname(s);
    s = ext && ext.length < 32 ? s.slice(0, FILES.maxSegment - ext.length) + ext : s.slice(0, FILES.maxSegment).replace(/[. ]+$/g, "");
  }
  // Проверки — после укорачивания: обрезанный хвост не должен открыть «.lnk».
  if (RESERVED.test(s) || SHELL_FILES.test(s)) s = ("_" + s).slice(0, FILES.maxSegment);
  if (SHELL_TYPES.test(s)) s = s.slice(0, FILES.maxSegment - 1) + "_";
  return s;
}

/** Имя из сети — в журнал (аудит F16): одной строкой, без управляющих и направляющих символов, не длиннее 120. */
function logName(name) {
  const s = String(name ?? "").replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/gu, "_");
  return s.length > 120 ? s.slice(0, 119) + "…" : s;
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

/** Содержимое потока Zone.Identifier: файл «из интернета» (зона 3) — SmartScreen и Office проверят его, как скачанный. */
const ZONE_IDENTIFIER = "[ZoneTransfer]\r\nZoneId=3\r\n";

/**
 * Метка «из интернета» на готовом файле — только на Windows (на других системах «файл:поток» — это просто другое имя).
 * false — не вышло (FAT32, exFAT, сетевой диск): решает finish() — в журнал, программу не принимать (аудит F17).
 */
async function markFromInternet(file, platform = process.platform) {
  if (platform !== "win32") return false;
  try { await fsp.writeFile(`${file}:Zone.Identifier`, ZONE_IDENTIFIER); return true; } catch (_) { return false; }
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
    // Пакет принят целиком ({ count, bytes, dir, kind, folder }): один тост «Получено с Mac: N файлов → папка».
    this.onBatch = o.onBatch || (() => {});
    // Папка пакета всё ещё годится (разрешённое место, не запретное, без скрытых на пути) — повтор проверки
    // drop-target при каждом file-offer (Р2-9). Нет — пакет идёт в «С Mac».
    this.placeOk = o.placeOk || (async () => true);
    this.markWeb = o.markWeb || (async (file) => process.platform !== "win32" || markFromInternet(file));
    this.index = this.loadIndex();
    // Папки пакетов (`file-target` с `batch`, §7.2 «Папка под курсором»): batch → { dir, real, kind, folder, at, last, pub, tops },
    // 7 дней; новые файлы — только bindMs после last и от того же Mac (pub).
    this.batchFile = o.batchFile || null;
    this.batches = this.loadBatches();
    // Сколько файлов пакета уже на месте (для тоста в конце пакета) — только в памяти.
    this.batchDone = new Map();
  }

  loadBatches() {
    if (!this.batchFile) return {};
    try { const d = JSON.parse(fs.readFileSync(this.batchFile, "utf8")); return d && typeof d === "object" ? d : {}; } catch (_) { return {}; }
  }

  async saveBatches() {
    if (!this.batchFile) return;
    try { await fsp.writeFile(this.batchFile, JSON.stringify(this.batches)); } catch (_) {}
  }

  /**
   * Запомнить папку пакета: target — { kind: "folder"|"desktop"|"default", dir, folder }. «default» не запоминаем.
   * pub — ключ Mac, бросившего пакет: новые файлы пакета принимаются в эту папку только от него (Р2-1).
   */
  async setBatchTarget(batch, target, { pub = null } = {}) {
    const id = String(batch || "").toLowerCase();
    if (!/^[0-9a-f-]{8,64}$/.test(id) || !target) return;
    if (target.kind === "default" || !target.dir) {
      if (!(id in this.batches)) return;
      delete this.batches[id];
    } else {
      const at = this.now();
      // real — настоящий путь в момент привязки: потом папка не должна вести в другое место (Р2-9).
      const real = await fsp.realpath(String(target.dir)).then(String, () => String(target.dir));
      this.batches[id] = { dir: String(target.dir), real, kind: target.kind, folder: target.folder || "", at, last: at, pub: pub ? String(pub) : null, tops: {} };
      const ids = Object.keys(this.batches);
      if (ids.length > FILES.maxBatches) {
        ids.sort((a, b) => (this.batches[a].at || 0) - (this.batches[b].at || 0));
        for (const old of ids.slice(0, ids.length - FILES.maxBatches)) delete this.batches[old];
      }
    }
    await this.saveBatches();
  }

  /**
   * §7.2 «Структура пакета под целью»: верхняя папка пакета в папке под курсором — новая, со свободным именем
   * («Фото» занято → «Фото (2)»), одна на пакет (запомнена вместе с папкой пакета — для докачки).
   */
  async topFor(batch, base, top) {
    const e = batch ? this.batches[String(batch).toLowerCase()] : null;
    if (!e) return null;
    e.tops = e.tops && typeof e.tops === "object" ? e.tops : {};
    const key = top.toLowerCase();
    if (typeof e.tops[key] === "string" && e.tops[key]) return e.tops[key];
    const free = path.basename(await freeName(path.join(base, top)));
    e.tops[key] = free;
    await this.saveBatches();
    return free;
  }

  /**
   * Куда писать файл пакета: запомненная папка или «С Mac». Папка пакета — только если она ещё есть и по-прежнему та
   * самая (realpath совпадает с запомненным: сама папка не стала точкой соединения) и годится (placeOk); новый файл
   * (не докачка) — ещё и пока пакет живой (bindMs) и от того же Mac (pub).
   */
  async baseFor(batch, { pub = null, resume = false } = {}) {
    const def = { dir: this.folder(), kind: "default", folder: "" };
    const e = batch ? this.batches[String(batch).toLowerCase()] : null;
    if (!e || !e.dir) return def;
    if (!resume) {
      const fresh = this.now() - (e.last || e.at || 0) <= FILES.bindMs;
      if (!fresh || !e.pub || !pub || e.pub !== String(pub)) {
        this.log(`files: пакет ${fresh ? "брошен другим Mac" : "давно не живой"} — новый файл в «С Mac»`);
        return def;
      }
    }
    const st = await fsp.stat(e.dir).catch(() => null);
    if (!st || !st.isDirectory()) return def;
    const real = await fsp.realpath(e.dir).then(String, () => null);
    if (!real || real.toLowerCase() !== String(e.real || e.dir).toLowerCase()) { this.log("files: папка пакета теперь ведёт в другое место — «С Mac»"); return def; }
    let ok = false;
    try { ok = !!(await this.placeOk(real.replace(/^\\\\\?\\/, ""))); } catch (_) { ok = false; }
    if (!ok) { this.log("files: папка пакета больше не годится — «С Mac»"); return def; }
    return { dir: e.dir, kind: e.kind, folder: e.folder || "" };
  }

  /** Пакет жив: файл пакета принят или докачан в его папку — окно bindMs считается заново. */
  touchBatch(batch) {
    const e = batch ? this.batches[String(batch).toLowerCase()] : null;
    if (e) e.last = this.now();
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
    let batchesChanged = false;
    for (const [id, e] of Object.entries(this.batches)) if (!e || !(e.at >= limit)) { delete this.batches[id]; batchesChanged = true; }
    if (batchesChanged) await this.saveBatches();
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
  async offer(f, { forceDefault = false, pub = null } = {}) {
    if (!this.enabled()) return { cancel: "disabled" };
    const size = Number(f.size), batchSize = Number.isFinite(Number(f.batchSize)) ? Number(f.batchSize) : size;
    if (!Number.isSafeInteger(size) || size < 0 || typeof f.file !== "string" || !/^[0-9a-f]{64}$/i.test(String(f.sha256 || ""))) {
      return { cancel: "bad-name" };
    }
    let segments = safeRelative(f.name);
    const sha = String(f.sha256).toLowerCase();
    const key = `${sha}-${size}`;
    const batchId = typeof f.batch === "string" ? f.batch.toLowerCase() : null;
    // Докачка — недокачанное этого ключа лежит в папке этого же пакета (а не просто тот же sha256 + size где-то ещё).
    const resume = !!(batchId && this.index[key] && this.index[key].batch === batchId);
    const where = forceDefault ? { dir: this.folder(), kind: "default", folder: "" } : await this.baseFor(f.batch, { pub, resume });
    const base = where.dir;
    // Под курсором верхний сегмент на «.» («.config/git/config», «.bashrc») — с «_» в начале: в профиле и папках
    // пользователя такие имена читают программы (Р2-3).
    if (segments && where.kind !== "default" && segments[0].startsWith(".")) segments = ["_" + segments[0], ...segments.slice(1)];
    // Под курсором — в существующие папки цели не пишем: файл с папкой идёт в новую верхнюю папку пакета.
    if (segments && segments.length > 1 && where.kind !== "default") {
      const top = await this.topFor(f.batch, base, segments[0]);
      if (!top) return { cancel: "bad-name" };
      segments = [top, ...segments.slice(1)];
    }
    const target = segments && inside(base, segments);
    if (!target) return { cancel: "bad-name" };
    try {
      // Папки — по одной, каждая сразу проверяется (Р2-9): точка соединения или ссылка на пути — bad-name, и по ту
      // сторону ссылки ничего не создаётся.
      if (where.kind === "default") await fsp.mkdir(base, { recursive: true });
      if (!(await this.mkdirInside(base, path.dirname(target))) || !(await this.realInside(base, path.dirname(target)))) {
        this.log(`files: «${logName(f.name)}» — путь уводит за папку (ссылка или точка соединения)`);
        return { cancel: "bad-name" };
      }
      // Под курсором — настоящая проба записи (ACL Windows): EACCES/EPERM уйдёт в catch → «С Mac».
      if (where.kind !== "default") {
        const probe = path.join(path.dirname(target), `.mu-write-${crypto.randomBytes(6).toString("hex")}.tmp`);
        await (await fsp.open(probe, "wx")).close();
        await fsp.rm(probe, { force: true });
      }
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
      if (where.kind !== "default" && batchId) entry.batch = batchId; else delete entry.batch;
      // batchSize меньше size не уменьшает запас (§7.2).
      if ((await this.free(path.dirname(target))) < Math.max(0, Math.max(batchSize, size) - have) + FILES.reserve) {
        if (have === 0) { await fsp.rm(entry.temp, { force: true }); delete this.index[key]; }
        await this.saveIndex();
        return { cancel: "no-space" };
      }
      await this.saveIndex();
      const name = path.relative(path.resolve(base), target).split(path.sep).join("/");
      const batch = typeof f.batch === "string" ? f.batch.toLowerCase() : null;
      if (where.kind !== "default") { this.touchBatch(batch); await this.saveBatches(); }
      return { accept: { offset: have, name, kind: where.kind, ...(where.kind === "folder" ? { folder: where.folder } : {}) },
        state: { file: String(f.file).toLowerCase(), key, sha, size, temp: entry.temp, target, got: have, acked: have, base,
          batch, last: batchSize === size, where } };
    } catch (e) {
      // В папку под курсором нельзя писать (ACL) — в «С Mac», и остальное из пакета — туда же (§7.2).
      if (!forceDefault && where.kind !== "default" && e && (e.code === "EACCES" || e.code === "EPERM")) {
        this.log(`files: в папку под курсором не записать (${e.code}) — «С Mac»`);
        await this.setBatchTarget(f.batch, { kind: "default" });
        return this.offer(f, { forceDefault: true });
      }
      this.log(`files: не принять «${logName(f.name)}»: ${(e && e.code) || "ошибка"}`);
      return { cancel: "io" };
    }
  }

  /**
   * Создать dir внутри base по одной папке: после каждой — lstat (не ссылка, не точка соединения, папка) и realpath
   * внутри настоящей base. Нет — false (дальше не создаётся).
   */
  async mkdirInside(base, dir) {
    try {
      const rb = await fsp.realpath(base);
      const rel = path.relative(path.resolve(base), path.resolve(dir));
      if (rel.startsWith("..") || path.isAbsolute(rel)) return false;
      let p = path.resolve(base);
      for (const seg of rel ? rel.split(path.sep) : []) {
        p = path.join(p, seg);
        await fsp.mkdir(p).catch((e) => { if (!e || e.code !== "EEXIST") throw e; });
        const st = await fsp.lstat(p);
        if (st.isSymbolicLink() || !st.isDirectory()) return false;
        const r = path.relative(rb, await fsp.realpath(p));
        if (!r || r.startsWith("..") || path.isAbsolute(r)) return false;
      }
      return true;
    } catch (e) {
      if (e && (e.code === "EACCES" || e.code === "EPERM")) throw e;
      return false;
    }
  }

  /** dir (создан) внутри base по настоящим путям, и между ними нет ссылок и точек соединения. */
  async realInside(base, dir) {
    try {
      const rb = await fsp.realpath(base), rd = await fsp.realpath(dir);
      const rel = path.relative(rb, rd);
      if (rel.startsWith("..") || path.isAbsolute(rel)) return false;
      for (let p = path.resolve(dir), b = path.resolve(base); p !== b && p.length > b.length; p = path.dirname(p)) {
        const st = await fsp.lstat(p);
        if (st.isSymbolicLink()) return false;
      }
      return true;
    } catch (_) { return false; }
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

  /** Всё записано: sha256 → метка «из интернета» → свободное имя → переименовать → file-done. */
  async finish(st) {
    try {
      const sha = await sha256File(st.temp);
      if (sha !== st.sha) {
        await fsp.rm(st.temp, { force: true });
        delete this.index[st.key];
        await this.saveIndex();
        return [{ type: "file-cancel", fields: { file: st.file, reason: "bad-hash" } }];
      }
      // Метка — ещё на `.mu-part` (поток переезжает вместе с файлом): программа без неё не появится в папке ни на миг.
      // Не записалась — в журнал; программу не принимаем, остальное — принимаем (аудит F17, на Mac так же).
      let marked = false;
      try { marked = (await this.markWeb(st.temp)) === true; } catch (_) {}
      if (!marked) {
        const program = PROGRAMS.test(path.basename(st.target));
        this.log(`files: «${logName(path.basename(st.target))}» — метка «из интернета» не записана${program ? ", программа не принята" : ""}`);
        if (program) return this.fail(st, "io");
      }
      const final = await freeName(st.target);
      if (!inside(st.base, [path.relative(path.resolve(st.base), final)])) return this.fail(st, "bad-name");
      await fsp.rename(st.temp, final);
      delete this.index[st.key];
      await this.saveIndex();
      const name = path.relative(path.resolve(st.base), final).split(path.sep).join("/");
      const where = st.where || { kind: "default", folder: "" };
      if (where.kind !== "default") { this.touchBatch(st.batch); await this.saveBatches(); }
      this.log(`files: «${logName(name)}» (${st.size} байт) — в ${where.kind === "default" ? "«С Mac»" : where.kind === "desktop" ? "«Рабочий стол»" : "папку под курсором"}`);
      try { this.onReceived({ name, path: final, size: st.size, kind: where.kind, folder: where.folder || "", dir: st.base }); } catch (_) {}
      this.countBatch(st, final);
      return [{ type: "file-done", fields: { file: st.file, name } }];
    } catch (e) {
      return this.fail(st, "io");
    }
  }

  /** Файл пакета на месте: последний файл пакета (batchSize == size) — один тост на весь пакет. */
  countBatch(st, final) {
    const id = st.batch || `file:${st.file}`;
    const done = this.batchDone.get(id) || { count: 0, bytes: 0, first: final };
    done.count += 1; done.bytes += st.size;
    if (!st.last) { this.batchDone.set(id, done); return; }
    this.batchDone.delete(id);
    const where = st.where || { kind: "default", folder: "" };
    try { this.onBatch({ count: done.count, bytes: done.bytes, dir: st.base, kind: where.kind, folder: where.folder || "", first: done.first }); } catch (_) {}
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

module.exports = { FILES, cleanSegment, logName, safeRelative, inside, freeName, partPath, FileReceiver, sha256File, freeBytes, markFromInternet, ZONE_IDENTIFIER };
