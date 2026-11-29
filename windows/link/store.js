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
    this.defaultName = cleanName(hostname) || "ПК";
    if (file) {
      try {
        const d = JSON.parse(fs.readFileSync(file, "utf8"));
        this.data.name = cleanName(d.name);
        this.data.macs = Array.isArray(d.macs) ? d.macs.filter((m) => m && typeof m.pub === "string").map((m) => ({
          pub: m.pub, name: cleanName(m.name) || "Mac", pairedAt: String(m.pairedAt || "") })) : [];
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

  add(pub, name) {
    this.data.macs = this.data.macs.filter((m) => m.pub !== pub);
    this.data.macs.push({ pub, name: cleanName(name) || "Mac", pairedAt: new Date().toISOString() });
    this.save();
  }

  remove(pub) {
    const before = this.data.macs.length;
    this.data.macs = this.data.macs.filter((m) => m.pub !== pub);
    if (this.data.macs.length !== before) this.save();
  }

  save() { if (this.file) writeAtomic(this.file, JSON.stringify(this.data, null, 2)); }
}

module.exports = { LinkStore, cleanName };
