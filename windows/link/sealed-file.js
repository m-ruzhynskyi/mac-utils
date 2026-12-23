"use strict";
// Файлы MU Link под DPAPI (аудит F12): { v: 2, sealed: "<base64>" } через Electron safeStorage. Открытый файл прежней версии
// при первом чтении заменяется запечатанным. Предел: DPAPI защищает от копии файла на другом ПК, из резервной копии и с
// диска; программа того же пользователя может вызвать DPAPI сама.
const fs = require("fs");
const path = require("path");

function writeAtomic(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.${process.pid}.${Date.now()}.tmp`;
  try {
    // На диск — до замены: после сбоя питания на месте либо старый файл, либо новый целиком.
    const fd = fs.openSync(tmp, "w", 0o600);
    try { fs.writeFileSync(fd, text); fs.fsyncSync(fd); } finally { fs.closeSync(fd); }
    fs.renameSync(tmp, file);
  } catch (e) {
    try { fs.rmSync(tmp, { force: true }); } catch (_) {}
    throw e;
  }
}

/**
 * Печать Windows. Не Windows — null (на Mac safeStorage открыл бы окно «Связки ключей»). Вызывать после app ready.
 * DPAPI недоступна — тоже null: файлы остаются открытыми, причину показывает окно.
 */
function windowsSealer(electron, { platform = process.platform } = {}) {
  if (platform !== "win32" || !electron.safeStorage) return null;
  try { if (!electron.safeStorage.isEncryptionAvailable()) return null; } catch (_) { return null; }
  return {
    seal: (text) => electron.safeStorage.encryptString(text).toString("base64"),
    open: (b64) => electron.safeStorage.decryptString(Buffer.from(b64, "base64")),
  };
}

/**
 * { data, state }: "missing" | "plain" | "sealed" — прочитан; "locked" — запечатан, а печати сейчас нет (файл не трогать);
 * "broken" — не разобрать: копия рядом (.unreadable-<дата>). sealed: true — файл был запечатан: сбой DPAPI может пройти.
 */
function read(file, sealer) {
  let text;
  try { text = fs.readFileSync(file, "utf8"); } catch (e) {
    // Файл есть, но не читается (занят, нет прав) — не считать его пустым и не затирать.
    return { data: null, state: e && e.code === "ENOENT" ? "missing" : "locked" };
  }
  let sealed = false;
  try {
    const raw = JSON.parse(text);
    sealed = typeof raw?.sealed === "string";
    if (!sealed) return raw && typeof raw === "object" ? { data: raw, state: "plain" } : broken(file, text, sealed);
    if (!sealer) return { data: null, state: "locked" };
    return { data: JSON.parse(sealer.open(raw.sealed)), state: "sealed" };
  } catch (_) { return broken(file, text, sealed); }
}

/** Копия с датой: следующий сбой не затирает прежнюю, а тот же файл при каждом запуске не копируется заново. */
function broken(file, text, sealed) {
  try {
    const dir = path.dirname(file), prefix = `${path.basename(file)}.unreadable`;
    const same = (name) => { try { return fs.readFileSync(path.join(dir, name), "utf8") === text; } catch (_) { return false; } };
    if (!fs.readdirSync(dir).some((name) => name.startsWith(prefix) && same(name))) {
      fs.writeFileSync(`${file}.unreadable-${new Date().toISOString().replace(/[:.]/g, "-")}`, text, { mode: 0o600, flag: "wx" });
    }
  } catch (_) {}
  return { data: null, state: "broken", sealed };
}

/** Атомарная запись: с печатью — запечатанный файл, без неё — открытый JSON, как раньше. Бросает при ошибке диска. */
function write(file, data, sealer) {
  writeAtomic(file, sealer ? JSON.stringify({ v: 2, sealed: sealer.seal(JSON.stringify(data)) }) : JSON.stringify(data, null, 2));
}

module.exports = { writeAtomic, windowsSealer, read, write };
