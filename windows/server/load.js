"use strict";
// Нагрузка ПК для Mac (`status.load`, MU Link §6.6): процессор, память, свободно на системном диске, время работы.
// Только чтение через os и fs.statfs; без сторонних программ и без WMI.
const os = require("os");
const fs = require("fs");
const path = require("path");

const cpuTotals = (cpus) => cpus.reduce((acc, c) => {
  const t = c.times || {};
  const all = (t.user || 0) + (t.nice || 0) + (t.sys || 0) + (t.idle || 0) + (t.irq || 0);
  return { idle: acc.idle + (t.idle || 0), all: acc.all + all };
}, { idle: 0, all: 0 });

class LoadSampler {
  /** deps (тесты): { cpus, totalmem, freemem, uptime, statfs, systemDrive } */
  constructor(deps = {}) {
    this.cpus = deps.cpus || os.cpus;
    this.totalmem = deps.totalmem || os.totalmem;
    this.freemem = deps.freemem || os.freemem;
    this.uptime = deps.uptime || os.uptime;
    this.statfs = deps.statfs || ((p) => fs.statfsSync(p));
    this.drive = deps.systemDrive || ((process.env.SystemDrive || "C:") + path.sep);
    this.prev = null;
  }

  /** Процессор, % между двумя вызовами (первый — null). */
  cpu() {
    let now;
    try { now = cpuTotals(this.cpus()); } catch (_) { return null; }
    const prev = this.prev; this.prev = now;
    if (!prev) return null;
    const all = now.all - prev.all, idle = now.idle - prev.idle;
    if (all <= 0) return null;
    return Math.min(100, Math.max(0, Math.round(100 * (1 - idle / all))));
  }

  sample() {
    let mem = null, diskFreeGB = null, uptime = null;
    try { const total = this.totalmem(); if (total > 0) mem = Math.round(100 * (1 - this.freemem() / total)); } catch (_) {}
    try { const s = this.statfs(this.drive); diskFreeGB = Math.round((Number(s.bavail) * Number(s.bsize)) / 1e9); } catch (_) {}
    try { uptime = Math.round(this.uptime()); } catch (_) {}
    return { cpu: this.cpu(), mem, diskFreeGB: Number.isFinite(diskFreeGB) ? diskFreeGB : null, uptime };
  }
}

module.exports = { LoadSampler, cpuTotals };
