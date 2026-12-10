"use strict";
// «Пока вас не было» (Обзор MU Station): что случилось, пока окна никто не видел — файлы с Mac, обновление, RDP
// отключился. Сюда же идут все тосты: в отключённом сеансе RDP их некому показать, и они не теряются.
// Хранится 40 последних событий не старше 14 дней — %APPDATA%\Mac Utils Share\station-events.json. Только то, что видно в
// окне: заголовок и строка (имя файла с Mac — да, содержимое и адреса — нет).

const fs = require("fs");

const MAX = 40;
const KEEP_MS = 14 * 24 * 3600_000;
const KINDS = ["file", "update", "rdp", "link", "remote", "broadcast", "info"];

const clean = (v, max) => String(v ?? "").replace(/[\u0000-\u001f\u007f]/g, " ").trim().slice(0, max);

class Journal {
  constructor(file, { now = Date.now } = {}) {
    this.file = file || null;
    this.now = now;
    this.events = [];
    if (this.file) {
      try {
        const list = JSON.parse(fs.readFileSync(this.file, "utf8"));
        if (Array.isArray(list)) this.events = list.map(Journal.sanitize).filter(Boolean);
      } catch (_) {}
    }
    this.prune();
  }

  static sanitize(e) {
    if (!e || typeof e !== "object" || !Number.isFinite(e.at)) return null;
    const out = { at: e.at, kind: KINDS.includes(e.kind) ? e.kind : "info", title: clean(e.title, 160), body: clean(e.body, 240) };
    // key + params — текст по ключу словаря (station.ev.*): «Пока вас не было» перерисовывается на новом языке. Параметры —
    // только короткие строки и числа (имя файла, версия), не больше 8.
    if (typeof e.key === "string" && /^station\.ev\.[A-Za-z0-9.]{1,60}$/.test(e.key)) {
      out.key = e.key;
      const params = {};
      for (const [k, v] of Object.entries(e.params && typeof e.params === "object" ? e.params : {}).slice(0, 8)) {
        if (!/^\w{1,20}$/.test(k)) continue;
        if (typeof v === "number" && Number.isFinite(v)) params[k] = v;
        else if (typeof v === "string") params[k] = clean(v, 200);
      }
      if (Object.keys(params).length) out.params = params;
    }
    // seen — человек уже видел (тост показан при подключённом сеансе): в «Пока вас не было» не попадает.
    if (e.seen === true) out.seen = true;
    if (!out.title && !out.key) return null;
    // Путь — только у файла с Mac: «Показать файл» открывает Проводник на нём (main проверяет, что он в «С Mac»).
    if (out.kind === "file" && typeof e.path === "string") out.path = e.path.slice(0, 1000);
    return out;
  }

  prune() {
    const cut = this.now() - KEEP_MS;
    this.events = this.events.filter((e) => e.at >= cut).sort((a, b) => b.at - a.at).slice(0, MAX);
  }

  save() {
    if (!this.file) return;
    try { fs.writeFileSync(this.file, JSON.stringify(this.events)); } catch (_) {}
  }

  /** { kind, title, body, path? } → событие (или null, если пустое). */
  add(event) {
    const e = Journal.sanitize({ ...event, at: this.now() });
    if (!e) return null;
    this.events.unshift(e);
    this.prune();
    this.save();
    return e;
  }

  /** Новее seenAt и не виденные тостом — «пока вас не было»; иначе — последние limit событий. */
  view(seenAt = 0, limit = 6) {
    const unseen = this.events.filter((e) => e.at > seenAt && !e.seen);
    return unseen.length ? { away: true, items: unseen.slice(0, 12) } : { away: false, items: this.events.slice(0, limit) };
  }
}

module.exports = { Journal, MAX, KEEP_MS, KINDS };
