"use strict";
// Связанные Mac и имя этого ПК: %APPDATA%\Mac Utils Share\mu-link.json. Без связанных Mac удалённые функции выключены.
const fs = require("fs");
const os = require("os");
const { writeAtomic } = require("./identity");

const MAX_NAME = 60;
const cleanName = (s) => String(s || "").replace(/[\u0000-\u001f]/g, "").trim().slice(0, MAX_NAME);

class LinkStore {
  /** file — путь; null — только в памяти (тесты). hostname — имя ПК по умолчанию. */
  constructor(file, { hostname = os.hostname() } = {}) {
    this.file = file;
    this.data = { v: 1, name: "", macs: [] };
    // Аудит F6: изменения ещё не в файле (error — код ошибки); revoked — отвязанные Mac, чья отвязка не записана.
    this.dirty = false;
    this.error = null;
    this.revoked = [];
    this.defaultName = cleanName(hostname) || "ПК";
    if (file) {
      try {
        const d = JSON.parse(fs.readFileSync(file, "utf8"));
        this.data.name = cleanName(d.name);
        this.data.macs = Array.isArray(d.macs) ? d.macs.filter((m) => m && typeof m.pub === "string").map((m) => ({
          pub: m.pub, name: cleanName(m.name) || "Mac", pairedAt: String(m.pairedAt || ""),
          ...(typeof m.address === "string" && m.address ? { address: m.address.slice(0, 64) } : {}) })) : [];
      } catch (_) {}
    }
  }

  /** Имя ПК из настроек («Имя этого ПК»), по умолчанию — имя компьютера Windows. */
  get name() { return this.data.name || this.defaultName; }
  setName(name) { this.data.name = cleanName(name); this.save(); return this.name; }

  get macs() { return this.data.macs.slice(); }
  get hasPairs() { return this.data.macs.length > 0; }
  isKnown(pub) { return this.data.macs.some((m) => m.pub === pub); }
  nameOf(pub) { return this.data.macs.find((m) => m.pub === pub)?.name; }

  /** Адреса, с которых входили связанные Mac: им — зарезервированные места (аудит F4), и сразу после перезапуска ПК. */
  knowsAddress(address) { return !!address && this.data.macs.some((m) => m.address === address); }
  noteAddress(pub, address) {
    const m = this.data.macs.find((x) => x.pub === pub);
    if (!m || !address || m.address === address) return;
    m.address = address;
    this.save();
  }

  /** Отвязка есть в памяти, но не в файле: после перезапуска ключ вернулся бы. */
  get pendingRevocations() { return this.revoked.slice(); }

  add(pub, name) {
    this.revoked = this.revoked.filter((m) => m.pub !== pub);
    this.data.macs = this.data.macs.filter((m) => m.pub !== pub);
    this.data.macs.push({ pub, name: cleanName(name) || "Mac", pairedAt: new Date().toISOString() });
    this.save();
  }

  /** Ключ не принимается сразу; true — отвязка записана (завершена), false — файл не записался, повторить save(). */
  remove(pub) {
    const mac = this.data.macs.find((m) => m.pub === pub);
    if (mac) {
      this.data.macs = this.data.macs.filter((m) => m.pub !== pub);
      this.revoked.push(mac);
      this.save();
    } else if (this.revoked.some((m) => m.pub === pub)) this.save();
    return !this.revoked.some((m) => m.pub === pub);
  }

  /** Записать (временный файл + замена). Не бросает: false — не вышло, причина в error, изменения остаются в памяти. */
  save() {
    try { if (this.file) writeAtomic(this.file, JSON.stringify(this.data, null, 2)); } catch (e) {
      this.dirty = true;
      this.error = String((e && (e.code || e.message)) || e);
      return false;
    }
    this.dirty = false;
    this.error = null;
    this.revoked = [];
    return true;
  }
}

module.exports = { LinkStore, cleanName };
