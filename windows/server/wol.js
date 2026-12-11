"use strict";
// «Разбудить ПК» (MU Link §6.7): какой сетевой адаптер ПК будить и в какой он сети. Mac шлёт magic packet сам и только
// из той же сети — ему нужны MAC-адрес адаптера, его адрес IPv4 и длина префикса. Только чтение os.networkInterfaces().
const os = require("os");

// Не тот адаптер: Tailscale, виртуальные (Hyper-V, WSL, VirtualBox, VMware), петля, Bluetooth, VPN.
const SKIP_NAME = /tailscale|vethernet|hyper-v|wsl|virtualbox|vmware|loopback|bluetooth|vpn|wireguard|zerotier/i;
const WIRED_NAME = /ethernet|\blan\b|подключение по локальной сети/i;

function privateIPv4(address) {
  const p = String(address || "").split(".").map(Number);
  if (p.length !== 4 || p.some((x) => !Number.isInteger(x) || x < 0 || x > 255)) return false;
  return p[0] === 10 || (p[0] === 172 && p[1] >= 16 && p[1] <= 31) || (p[0] === 192 && p[1] === 168);
}

function prefixOf(entry) {
  const fromCidr = Number(String(entry.cidr || "").split("/")[1]);
  if (Number.isInteger(fromCidr) && fromCidr >= 8 && fromCidr <= 30) return fromCidr;
  const bits = String(entry.netmask || "").split(".").map(Number).reduce((n, x) => n + ((x >>> 0).toString(2).match(/1/g) || []).length, 0);
  return bits >= 8 && bits <= 30 ? bits : null;
}

/**
 * Адаптер для Wake-on-LAN: { mac: "0A:1B:2C:3D:4E:5F", ip, prefix } или null (нет адаптера в частной сети IPv4).
 * Проводной — впереди: Wake-on-LAN по Wi-Fi почти никогда не работает.
 */
function wolInfo(ifaces = os.networkInterfaces()) {
  const found = [];
  for (const [name, list] of Object.entries(ifaces || {})) {
    if (SKIP_NAME.test(name)) continue;
    for (const e of list || []) {
      const family = e.family === 4 ? "IPv4" : e.family;
      if (family !== "IPv4" || e.internal || !privateIPv4(e.address)) continue;
      const mac = String(e.mac || "").toUpperCase().replace(/-/g, ":");
      if (!/^([0-9A-F]{2}:){5}[0-9A-F]{2}$/.test(mac) || /^(00:){5}00$/.test(mac)) continue;
      const prefix = prefixOf(e);
      if (!prefix) continue;
      found.push({ wired: WIRED_NAME.test(name), info: { mac, ip: e.address, prefix } });
    }
  }
  found.sort((a, b) => Number(b.wired) - Number(a.wired));
  return found.length ? found[0].info : null;
}

module.exports = { wolInfo, privateIPv4 };
