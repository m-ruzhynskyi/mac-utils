"use strict";
// Нагрузка ПК для status.load (server/load.js).
const test = require("node:test");
const assert = require("node:assert/strict");
const { LoadSampler } = require("../../server/load");

test("процессор — между замерами; память, диск, время работы; сбой — null, а не исключение", () => {
  let idle = 100, busy = 100;
  const s = new LoadSampler({ cpus: () => [{ times: { user: busy, nice: 0, sys: 0, idle, irq: 0 } }], totalmem: () => 16e9, freemem: () => 4e9,
    uptime: () => 3600.4, statfs: () => ({ bavail: 50e6, bsize: 4096 }), systemDrive: "C:\\" });
  const first = s.sample();
  assert.deepEqual(first, { cpu: null, mem: 75, diskFreeGB: 205, uptime: 3600 }, "первый замер процессора — null");
  busy += 30; idle += 70;
  assert.equal(s.sample().cpu, 30);
  const broken = new LoadSampler({ cpus: () => { throw new Error("x"); }, totalmem: () => 0, freemem: () => 0, uptime: () => { throw new Error("x"); },
    statfs: () => { throw new Error("нет диска"); } });
  assert.deepEqual(broken.sample(), { cpu: null, mem: null, diskFreeGB: null, uptime: null });
});
