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
  const NEW = ["files-drop", "files-out"];
  assert.deepEqual(v.frames.helloPcFiles2.caps, P.CAPS, "MU Station с папкой под курсором и файлами на Mac (§7.2, §7.3)");
  assert.deepEqual(v.frames.helloPcPower.caps, P.CAPS.filter((c) => !NEW.includes(c)), "MU Station с «Питанием с Mac» (§6.8)");
  assert.deepEqual(v.frames.helloPcWol.caps, P.CAPS.filter((c) => ![...NEW, "power-ctl"].includes(c)), "MU Station с «Разбудить» (§6.7)");
  assert.deepEqual(v.frames.helloPcServer.caps, P.CAPS.filter((c) => ![...NEW, "wol", "power-ctl"].includes(c)), "Share со «Сервером» (§6.6)");
  assert.deepEqual(v.frames.helloPc.caps, P.CAPS.filter((c) => ![...NEW, "session", "load", "wol", "power-ctl"].includes(c)), "helloPc — прежний (двойник ПК на Mac)");
  assert.deepEqual(v.frames.helloMacFiles.caps, [P.MAC_CAPS.filesIn], "Mac с приёмом файлов (§7.3)");
  assert.ok(!P.CAPS.includes("shutdown"), "\"shutdown\" ранних бет Mac не читает — выключение только по \"power-ctl\"");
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

test("двоичный кадр §7 (кусок картинки буфера) — те же байты, что на Mac", () => {
  const c = v.chunk;
  const frame = P.encodeChunk(P.CHUNK.kindClip, c.transfer, c.offset, Buffer.from(c.payloadHex, "hex"));
  assert.equal(frame.toString("hex"), c.frameHex);
  const back = P.decodeChunk(frame);
  assert.deepEqual([back.kind, back.transfer, back.offset, back.data.toString("hex")], [2, c.transfer, c.offset, c.payloadHex]);
  assert.equal(P.decodeChunk(Buffer.from("4d4c0102", "hex")), null, "короткий");
  assert.equal(P.decodeChunk(Buffer.concat([Buffer.from([0]), frame.subarray(1)])), null, "чужая подпись");
  const cf = P.decode(JSON.stringify(v.frames.clipImage));
  assert.deepEqual([cf.type, cf.size, cf.width, cf.height], ["clip-image", 1234, 1920, 1080]);
  assert.deepEqual(P.CAPS, ["lock", "clip-image", "files", "clip-text", "open-url", "session", "load", "wol", "power-ctl", "files-drop", "files-out"]);
});

test("§6.6: status с полями сервера и без них — оба разбираются; поля — те, что шлёт Share; старые кадры их не имеют", () => {
  for (const name of ["statusServer", "statusServerAway"]) {
    const f = P.decode(JSON.stringify(v.frames[name]));
    assert.equal(f.type, "status");
    for (const key of P.SERVER_STATUS_FIELDS.filter((k) => k !== "wol")) assert.ok(f[key] && typeof f[key] === "object", `${name}.${key}`);
    assert.deepEqual(Object.keys(f.session), ["kind", "state", "client", "fromLinkedMac", "clipboardViaRdp", "idleSec"]);
    assert.deepEqual(Object.keys(f.load), ["cpu", "mem", "diskFreeGB", "uptime"]);
    assert.deepEqual(Object.keys(f.update), ["pending", "when"]);
  }
  for (const name of ["status", "statusPower"]) for (const key of P.SERVER_STATUS_FIELDS) assert.ok(!(key in v.frames[name]), `${name} без ${key}`);
  // §6.7: wol — только у ПК с «Разбудить».
  assert.deepEqual(P.decode(JSON.stringify(v.frames.statusWol)).wol, { mac: "0A:1B:2C:3D:4E:5F", ip: "192.168.1.20", prefix: 24 });
  for (const name of ["statusServer", "statusServerAway"]) assert.ok(!("wol" in v.frames[name]), `${name} без wol`);
  const R = require("../../server/rules");
  const s = { kind: "rdp", state: "active", client: "MACBOOKAIR", address: "100.64.0.7", rdpClipboard: true };
  assert.deepEqual(R.statusSession(s, R.decide(s, { peers: [{ name: "MacBook Air", address: "100.64.0.7" }] }), 4), v.frames.statusServer.session,
    "Share шлёт ровно то, что в векторе");
});
