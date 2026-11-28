"use strict";
// Совместимость с Mac: общие векторы Tests/Fixtures/mu-link/vectors.json (тот же файл в ветке development).
const test = require("node:test");
const assert = require("node:assert/strict");
const path = require("path");
const P = require("../../link/protocol");
const v = require(path.join(__dirname, "../../../Tests/Fixtures/mu-link/vectors.json"));

test("ключи из seed дают те же публичные ключи, что на Mac", () => {
  assert.equal(P.publicKeyOf(P.privateKeyFromSeed(P.fromB64u(v.macSeed))), v.macPub);
  assert.equal(P.publicKeyOf(P.privateKeyFromSeed(P.fromB64u(v.pcSeed))), v.pcPub);
});

test("канонические строки совпадают байт в байт", () => {
  for (const [kind, key] of [["server", "serverMessage"], ["client", "clientMessage"], ["pair-mac", "pairMacMessage"], ["pair-pc", "pairPcMessage"]]) {
    assert.equal(P.message(kind, v.macPub, v.pcPub, v.clientNonce, v.serverNonce), v[key]);
  }
});

test("подписи и доказательства кода из векторов проходят, чужие — нет", () => {
  assert.ok(P.verify(v.pcPub, v.serverSig, v.serverMessage));
  assert.ok(P.verify(v.macPub, v.clientSig, v.clientMessage));
  assert.ok(!P.verify(v.macPub, v.serverSig, v.serverMessage));
  assert.ok(!P.verify(v.pcPub, v.serverSig, v.clientMessage));
  assert.ok(!P.verify("короткий", v.serverSig, v.serverMessage));
  assert.equal(P.proof(v.code, v.pairMacMessage), v.pairMacProof);
  assert.equal(P.proof(v.code, v.pairPcMessage), v.pairPcProof);
  assert.ok(P.proofMatches(v.pairMacProof, v.code, v.pairMacMessage));
  assert.ok(!P.proofMatches(v.pairMacProof, "000000", v.pairMacMessage));
  assert.ok(!P.proofMatches("!!", v.code, v.pairMacMessage));
  const pc = P.privateKeyFromSeed(P.fromB64u(v.pcSeed));
  assert.ok(P.verify(v.pcPub, P.sign(pc, v.serverMessage), v.serverMessage));
});

test("все кадры векторов разбираются; незнакомый тип и v:2 — не ошибка", () => {
  for (const [name, f] of Object.entries(v.frames)) assert.doesNotThrow(() => P.decode(JSON.stringify(f)), name);
  const future = P.decode(JSON.stringify(v.frames.future));
  assert.equal(future.type, "clipboard");
  assert.equal(future.v, 2);
  assert.deepEqual(v.frames.helloPc.caps, P.CAPS);
  assert.equal(v.frames.ack.id, v.frames.lock.id, "ack повторяет id команды");
});

test("кривые кадры отклоняются", () => {
  for (const bad of ["", "[]", "{}", '{"v":1}', '{"type":"ping"}', '{"v":"1","type":"ping"}', '{"v":1,"type":"hello"}', '{"v":1,"type":"auth"}', "не json"]) {
    assert.throws(() => P.decode(bad), undefined, bad);
  }
  assert.throws(() => P.decode(" ".repeat(P.MAX_FRAME + 1)));
});

test("base64url строгий, отпечаток как у share", () => {
  assert.equal(P.fromB64u("ab="), null);
  assert.equal(P.fromB64u("a"), null);
  assert.equal(P.fromB64u("a+b/"), null);
  assert.equal(P.fingerprint(v.macPub).length, 19);
  assert.match(P.fingerprint(v.macPub), /^[0-9a-f]{4}(-[0-9a-f]{4}){3}$/);
  assert.match(P.newCode(), /^\d{6}$/);
});

test("адреса Tailscale: только 100.64.0.0/10 и fd7a:115c:a1e0::/48", () => {
  for (const ok of ["100.64.0.1", "100.110.229.14", "100.127.255.254", "::ffff:100.100.1.1", "fd7a:115c:a1e0:ab12::1"]) assert.ok(P.isTailscale(ok), ok);
  for (const no of ["100.63.0.1", "100.128.0.1", "192.168.1.5", "10.0.0.1", "127.0.0.1", "0.0.0.0", "::", "fd7a:115c:a1e1::1", "", null]) assert.ok(!P.isTailscale(no), String(no));
  const list = P.tailscaleAddresses({
    Ethernet: [{ address: "192.168.1.5", internal: false }, { address: "fe80::1", internal: false }],
    Tailscale: [{ address: "100.110.229.14", internal: false }, { address: "fd7a:115c:a1e0::5", internal: false }],
    Loopback: [{ address: "127.0.0.1", internal: true }],
  });
  assert.deepEqual(list, ["100.110.229.14", "fd7a:115c:a1e0::5"]);
});
