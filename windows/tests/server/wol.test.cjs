"use strict";
// «Разбудить ПК» (§6.7): какой адаптер ПК отдаёт Mac в status.wol.
const test = require("node:test");
const assert = require("node:assert/strict");
const { wolInfo, privateIPv4 } = require("../../server/wol");

const nic = (address, mac, extra = {}) => ({ address, mac, family: "IPv4", internal: false, netmask: "255.255.255.0", cidr: `${address}/24`, ...extra });

test("проводной адаптер в частной сети — впереди Wi-Fi; MAC — с двоеточиями, заглавными", () => {
  const info = wolInfo({
    "Wi-Fi": [nic("192.168.1.31", "aa-bb-cc-dd-ee-01")],
    Ethernet: [nic("192.168.1.20", "0a-1b-2c-3d-4e-5f"), { address: "fe80::1", family: "IPv6", internal: false, mac: "0a-1b-2c-3d-4e-5f" }],
  });
  assert.deepEqual(info, { mac: "0A:1B:2C:3D:4E:5F", ip: "192.168.1.20", prefix: 24 });
});

test("Tailscale, виртуальные, петля, публичные адреса и пустой MAC — не будим", () => {
  assert.equal(wolInfo({
    Tailscale: [nic("100.64.0.9", "11:22:33:44:55:66")],
    "vEthernet (WSL)": [nic("172.20.0.1", "11:22:33:44:55:67")],
    "Loopback Pseudo-Interface 1": [nic("127.0.0.1", "00:00:00:00:00:00", { internal: true })],
    Ethernet: [nic("203.0.113.5", "11:22:33:44:55:68")],
    "Ethernet 2": [nic("10.0.0.5", "00:00:00:00:00:00")],
  }), null);
  assert.equal(wolInfo({}), null);
  assert.equal(wolInfo(null), null);
});

test("префикс — из cidr, иначе из маски; странная маска — адаптер пропускаем", () => {
  assert.equal(wolInfo({ Ethernet: [nic("10.1.2.3", "0a:1b:2c:3d:4e:5f", { cidr: undefined, netmask: "255.255.252.0" })] }).prefix, 22);
  assert.equal(wolInfo({ Ethernet: [nic("10.1.2.3", "0a:1b:2c:3d:4e:5f", { cidr: undefined, netmask: "255.255.255.255" })] }), null);
  assert.equal(wolInfo({ Ethernet: [nic("10.1.2.3", "0a:1b:2c:3d:4e:5f", { family: 4 })] }).ip, "10.1.2.3", "family числом — старый Node");
});

test("частные сети IPv4", () => {
  for (const a of ["10.0.0.1", "172.16.5.4", "172.31.0.1", "192.168.0.10"]) assert.ok(privateIPv4(a), a);
  for (const a of ["172.32.0.1", "100.64.0.1", "8.8.8.8", "192.169.0.1", "x", ""]) assert.ok(!privateIPv4(a), a);
});
