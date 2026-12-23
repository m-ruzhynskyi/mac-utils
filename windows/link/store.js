"use strict";
// Связанные Mac и имя этого ПК: %APPDATA%\Mac Utils Share\mu-link.json, запечатан DPAPI (sealed-file.js). Без связанных Mac удалённые функции выключены.
const os = require("os");
const sealedFile = require("./sealed-file");

const MAX_NAME = 60;
/** «Пускать старые Mac», пока человек не выбрал сам. В файл не пишется: следующий выпуск сменит умолчание (Б2). */
const ALLOW_OLD_DEFAULT = true;
const cleanName = (s) => String(s || "").replace(/[\u0000-\u001f]/g, "").trim().slice(0, MAX_NAME);

class LinkStore {
  /** file — путь; null — только в памяти (тесты). hostname — имя ПК по умолчанию. */
  constructor(file, { hostname = os.hostname(), sealer = null } = {}) {
    this.file = file;
    this.sealer = sealer;
    /** Чем кончилось чтение (sealed-file.js): "locked" — запечатан, а DPAPI нет: файл не затирается. */
    this.fileState = "missing";
    this.data = { v: 1, name: "", macs: [] };
    // Аудит F6: изменения ещё не в файле (error — код ошибки); revoked — отвязанные Mac, чья отвязка не записана.
    this.dirty = false;
    this.error = null;
    this.revoked = [];
    this.defaultName = cleanName(hostname) || "ПК";
    if (file) {
      const { data: d, state } = sealedFile.read(file, sealer);
      this.fileState = state;
      if (d) {
        this.data.name = cleanName(d.name);
        this.data.macs = Array.isArray(d.macs) ? d.macs.filter((m) => m && typeof m.pub === "string").map((m) => ({
          pub: m.pub, name: cleanName(m.name) || "Mac", pairedAt: String(m.pairedAt || ""), ...(m.proto === 2 ? { proto: 2 } : {}),
          ...(typeof m.address === "string" && m.address ? { address: m.address.slice(0, 64) } : {}) })) : [];
        if (typeof d.allowOld === "boolean") this.data.allowOld = d.allowOld;
        // Перенос: открытый файл прежней версии — сразу под печать. Не вышло — остаётся dirty, сервер повторит.
        if (sealer && state === "plain") this.save();
      }
    }
  }

  /** Имя ПК из настроек («Имя этого ПК»), по умолчанию — имя компьютера Windows. */
  get name() { return this.data.name || this.defaultName; }
  setName(name) { this.data.name = cleanName(name); this.save(); return this.name; }

  get macs() { return this.data.macs.slice(); }
  get hasPairs() { return this.data.macs.length > 0; }
  isKnown(pub) { return this.data.macs.some((m) => m.pub === pub); }
  nameOf(pub) { return this.data.macs.find((m) => m.pub === pub)?.name; }

  /** Версия протокола пары: 2 — «только v2» (понизить нельзя, сбрасывает только отвязка). */
  protoOf(pub) { return this.data.macs.find((m) => m.pub === pub)?.proto === 2 ? 2 : 1; }
  markV2(pub) {
    const m = this.data.macs.find((x) => x.pub === pub);
    if (!m || m.proto === 2) return;
    m.proto = 2;
    this.save();
  }

  /** «Пускать старые Mac (без защиты сеанса)». В файле — только явный выбор. */
  get allowOld() { return this.data.allowOld ?? ALLOW_OLD_DEFAULT; }
  setAllowOld(on) { this.data.allowOld = !!on; this.save(); }

  /** Mac сменил ключ (key-update): то же имя и адрес. false — файл не записан, действует старый ключ. */
  replaceKey(oldPub, newPub) {
    const before = this.data.macs, revoked = this.revoked, was = { dirty: this.dirty, error: this.error };
    this.data.macs = before.map((m) => (m.pub === oldPub ? { ...m, pub: newPub, proto: 2 } : m));
    this.revoked = revoked.filter((m) => m.pub !== newPub);
    if (this.save()) return true;
    this.data.macs = before; this.revoked = revoked;
    Object.assign(this, was);
    return false;
  }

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

  /** Новая пара — только по v2. */
  add(pub, name, { proto = 2 } = {}) {
    this.revoked = this.revoked.filter((m) => m.pub !== pub);
    this.data.macs = this.data.macs.filter((m) => m.pub !== pub);
    this.data.macs.push({ pub, name: cleanName(name) || "Mac", pairedAt: new Date().toISOString(), ...(proto === 2 ? { proto: 2 } : {}) });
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
    try {
      // Запечатанный файл открыть нечем: затереть его пустым списком нельзя.
      if (this.fileState === "locked") throw Object.assign(new Error("DPAPI"), { code: "DPAPI" });
      if (this.file) sealedFile.write(this.file, this.data, this.sealer);
    } catch (e) {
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
