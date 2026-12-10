"use strict";
// Правила под RDP (server/rules.js): «Зима», общий буфер, трансляция в каждом сеансе.
const test = require("node:test");
const assert = require("node:assert/strict");
const R = require("../../server/rules");

const rdp = (o = {}) => ({ kind: "rdp", state: "active", client: "MACBOOKAIR", address: "100.64.0.7", width: 2560, height: 1600, rdpClipboard: true, ...o });
const peers = [{ name: "MacBook Air", address: "::ffff:100.64.0.7" }];

test("консоль и неизвестный сеанс — всё как обычно", () => {
  const base = { winter: "normal", clipboardViaRdp: false, broadcastBlocked: false, fromLinkedMac: false, remote: false };
  assert.deepEqual(R.decide(null), base);
  assert.deepEqual(R.decide({ kind: "console", state: "active" }, { peers }), base);
  assert.deepEqual(R.decide({ kind: "console", state: "locked" }, { peers }), base, "блокировку консоли «Зима» ловит сама");
});

test("RDP активен: зима — эко по умолчанию (или как выбрано); буфер через RDP — только с этого Mac и с rdpclip", () => {
  assert.deepEqual(R.decide(rdp(), { peers }), { winter: "eco", clipboardViaRdp: true, broadcastBlocked: false, fromLinkedMac: true, remote: true });
  assert.equal(R.decide(rdp(), { peers, prefs: { winterRdp: "normal" } }).winter, "normal");
  assert.equal(R.decide(rdp(), { peers, prefs: { winterRdp: "pause" } }).winter, "pause");
  assert.equal(R.decide(rdp(), { peers, prefs: { winterRdp: "что-то" } }).winter, "eco");
  assert.equal(R.decide(rdp({ rdpClipboard: false }), { peers }).clipboardViaRdp, false, "перенаправление буфера выключено в клиенте");
  const other = R.decide(rdp({ address: "100.64.0.9", client: "WORKLAPTOP" }), { peers });
  assert.deepEqual([other.fromLinkedMac, other.clipboardViaRdp], [false, false], "RDP с другого компьютера — общий буфер MU Link не трогаем");
  assert.equal(R.decide(rdp({ locked: true, state: "locked" }), { peers }).winter, "pause");
});

test("отключённый сеанс: зима спрятана, трансляция не начинается", () => {
  const r = R.decide(rdp({ state: "disconnected" }), { peers });
  assert.deepEqual([r.winter, r.broadcastBlocked, r.clipboardViaRdp], ["hide", true, false]);
  assert.equal(R.decide({ kind: "console", state: "disconnected" }).broadcastBlocked, true, "консоль без экрана (переключили на RDP и закрыли) — тоже");
});

test("свой Mac: по адресу (IPv4-в-IPv6) или по имени клиента (Windows App — до 15 символов, без пробелов)", () => {
  assert.equal(R.fromLinkedMac(rdp({ address: "" }), peers), true, "имя MacBook Air ↔ MACBOOKAIR");
  assert.equal(R.fromLinkedMac(rdp({ address: "", client: "MACBOOK-PRO-ОФИС" }), [{ name: "MacBook Pro офис", address: "" }]), true);
  assert.equal(R.fromLinkedMac(rdp({ address: "", client: "MA" }), [{ name: "MA", address: "" }]), false, "слишком короткое имя не сравниваем");
  assert.equal(R.fromLinkedMac(rdp(), []), false, "Mac не на связи — не знаем");
  assert.equal(R.fromLinkedMac({ kind: "console", state: "active" }, peers), false);
});

test("status.session для Mac: без адреса клиента, idleSec — целое или null", () => {
  const s = rdp();
  assert.deepEqual(R.statusSession(s, R.decide(s, { peers }), 4.6), { kind: "rdp", state: "active", client: "MACBOOKAIR", fromLinkedMac: true, clipboardViaRdp: true, idleSec: 5 });
  assert.equal(R.statusSession({ kind: "console", state: "active", client: "" }, R.decide(null), null).idleSec, null);
  assert.equal(R.statusSession(null, null), null);
  assert.ok(!JSON.stringify(R.statusSession(s, R.decide(s, { peers }), 1)).includes("100.64"));
});

test("свой Mac по имени: Windows App режет до 15 символов до удаления знаков; префикс — от 6 символов; чем совпал", () => {
  const mac = [{ name: "Maksyms-MacBook-Pro", address: "100.64.0.7" }];
  assert.equal(R.linkMatch(rdp({ address: "192.168.1.20", client: "MAKSYMS-MACBOOK" }), mac), "name");
  assert.equal(R.linkMatch(rdp({ address: "100.64.0.7", client: "X" }), mac), "address");
  assert.equal(R.linkMatch(rdp({ address: "", client: "MACBOOKAIR" }), [{ name: "MacBook Air (офис)", address: "" }]), "name", "префикс");
  assert.equal(R.linkMatch(rdp({ address: "", client: "MAKS" }), mac), null, "короткий префикс — не совпадение");
  assert.equal(R.linkMatch(rdp({ address: "", client: "WORKLAPTOP" }), mac), null);
});
