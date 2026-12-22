"use strict";
// Криптография MU Link v2 против общих векторов vectors-v2.json: всё считается из входов, значения из файла — только ответы.
// Этот же файл гоняет electron-crypto.test.cjs внутри Electron (там node:crypto — BoringSSL).
const test = require("node:test");
const assert = require("node:assert/strict");
const crypto = require("crypto");
const fs = require("fs");
const path = require("path");
const P = require("../../link/protocol");
const S2 = require("../../link/session2");
const cpace = require("../../link/cpace");
const aead = require("../../link/aead");
const { fromSeed } = require("../../link/identity");

const V = JSON.parse(fs.readFileSync(path.join(__dirname, "../../../Tests/Fixtures/mu-link/vectors-v2.json"), "utf8"));
const un = (h) => Buffer.from(h, "hex"), hex = (b) => (b ? Buffer.from(b).toString("hex") : null);
const I = V.inputs;

test("среда: Electron, если запущено из electron-crypto.test.cjs", () => {
  if (process.env.MU_EXPECT_ELECTRON) assert.ok(process.versions.electron, "тест идёт не в Electron");
});

test("RFC: X25519, Ed25519, ChaCha20-Poly1305", () => {
  for (const v of V.rfc.x25519) assert.equal(hex(S2.dh(S2.newKx(un(v.scalar)).privateKey, un(v.u))), v.out, v.source);
  for (const v of V.rfc.ed25519) {
    const key = P.privateKeyFromSeed(un(v.seed));
    assert.equal(hex(P.fromB64u(P.publicKeyOf(key))), v.pub);
    assert.equal(hex(crypto.sign(null, un(v.msg), key)), v.sig);
    assert.ok(P.verifyBytes(P.publicKeyOf(key), un(v.sig), un(v.msg)));
  }
  for (const v of V.rfc.chacha20poly1305) {
    const sealed = aead.seal(un(v.key), un(v.nonce), un(v.aad), un(v.plaintext));
    assert.equal(hex(sealed), v.ciphertext + v.tag);
    assert.equal(hex(aead.open(un(v.key), un(v.nonce), un(v.aad), sealed)), v.plaintext);
    sealed[3] ^= 1;
    assert.equal(aead.open(un(v.key), un(v.nonce), un(v.aad), sealed), null);
  }
});

test("CPace: черновик 21, приложение B.3, с недопустимыми точками; ristretto255 — RFC 9496", () => {
  const d = V.cpaceDraft, [prs, ci, sid] = [d.PRS, d.CI, d.sid].map(un);
  assert.equal(hex(cpace.generatorString(prs, ci, sid)), d.generatorString);
  const g = cpace.calculateGenerator(prs, ci, sid);
  assert.equal(hex(g.toBytes()), d.g);
  assert.equal(hex(cpace.scalarMult(un(d.ya), g)), d.Ya);
  assert.equal(hex(cpace.scalarMult(un(d.yb), g)), d.Yb);
  const K = cpace.scalarMultVfy(un(d.ya), un(d.Yb));
  assert.equal(hex(K), d.K);
  assert.equal(hex(cpace.scalarMultVfy(un(d.yb), un(d.Ya))), d.K);
  assert.equal(hex(cpace.isk(sid, K, un(d.Ya), un(d.ADa), un(d.Yb), un(d.ADb))), d.ISK_IR);
  const m = d.scalarMultVfy;
  assert.equal(hex(cpace.scalarMultVfy(un(m.s), un(m.X))), m.out);
  for (const bad of [...m.invalid, ...V.rfc.ristretto255.invalid]) assert.equal(cpace.scalarMultVfy(un(m.s), un(bad)), null, bad);
  for (let i = 0; i < 50; i++) { const s = cpace.sampleScalar(); assert.ok(s.length === 32 && s[31] < 16); }
});

for (const mode of ["usual", "pairing"]) {
  test(`рукопожатие «${mode}»: журнал, ключи, подписи, записи — байт в байт`, () => {
    const r = V[mode], msg = (t) => r.messages.find((m) => m.type === t);
    const hs = new S2.Handshake();
    const [hm, hp] = r.messages;
    hs.add(Buffer.from(hm.json)); hs.add(Buffer.from(hp.json));
    assert.equal(hex(hs.th), r.th.h);
    const kxM = S2.newKx(un(I.macKx)), kxP = S2.newKx(un(I.pcKx));
    assert.equal(hex(kxM.publicKey), I.macKxPub);
    const secret = S2.dh(kxM.privateKey, kxP.publicKey);
    assert.equal(hex(secret), r.dh);
    assert.deepEqual(S2.dh(kxP.privateKey, kxM.publicKey), secret);
    hs.begin(secret);
    assert.equal(hex(hs.prk), r.prk);
    assert.deepEqual([hex(hs.fin.pc), hex(hs.fin.mac)], [r.fkPc, r.fkMac]);
    const dump = (k) => Object.fromEntries(["m2p", "p2m"].map((d) => [d, { key: hex(k[d].key), iv: hex(k[d].iv) }]));
    assert.deepEqual(dump(hs.keys("hs")), r.hs);
    const mac = fromSeed(un(I.macSeed)), pc = fromSeed(un(I.pcSeed));
    let chan = { mac: hs.channel("hs", "mac"), pc: hs.channel("hs", "pc") };
    const pass = (m) => {
      const to = m.from === "mac" ? "pc" : "mac";
      const rec = chan[m.from].seal(S2.RECORD.text, Buffer.from(m.json));
      assert.equal(hex(rec), m.record, m.type);
      assert.equal(chan[to].open(rec).data.toString(), m.json);
    };
    const sigPc = pc.sign2(S2.LABEL.pc, hs.th);
    assert.equal(hex(sigPc), r.sigPc);
    assert.equal(hex(hs.finMac("pc", hs.th, sigPc)), r.finPc);
    assert.ok(P.verifyBytes(pc.publicKey, sigPc, S2.signed(S2.LABEL.pc, hs.th)));
    pass(msg("pc-auth"));
    assert.equal(hex(hs.add(Buffer.from(msg("pc-auth").json))), r.th.pc);
    if (mode === "pairing") {
      const c = r.cpace, sid = hs.th;
      const g = S2.pakeGenerator(I.code, un(I.macPub), un(I.pcPub), sid);
      assert.equal(hex(g.toBytes()), c.g);
      const Ya = cpace.scalarMult(un(I.ya), g), Yb = cpace.scalarMult(un(I.yb), g);
      assert.deepEqual([hex(Ya), hex(Yb)], [c.Ya, c.Yb]);
      pass(msg("pake-a"));
      const thA = hs.add(Buffer.from(msg("pake-a").json));
      const keys = S2.pakeKeys(sid, cpace.scalarMultVfy(un(I.yb), Ya), Ya, Yb, thA);
      assert.deepEqual([hex(keys.pc), hex(keys.mac)], [c.ckPc, c.ckMac]);
      assert.equal(hex(S2.tagPc(keys, thA, Yb)), c.tagPc);
      pass(msg("pake-b"));
      assert.equal(hex(S2.tagMac(keys, hs.add(Buffer.from(msg("pake-b").json)))), c.tagMac);
    }
    const sigMac = mac.sign2(S2.LABEL.mac, hs.th);
    assert.equal(hex(sigMac), r.sigMac);
    assert.equal(hex(hs.finMac("mac", hs.th, sigMac)), r.finMac);
    pass(msg("mac-auth"));
    assert.equal(hex(hs.add(Buffer.from(msg("mac-auth").json))), r.th.m);
    assert.deepEqual(dump(hs.keys("ap")), r.ap);
    chan = { mac: hs.channel("ap", "mac"), pc: hs.channel("ap", "pc") };
    for (const t of ["ready", "ping", "clip-text"]) pass(msg(t));
    if (r.chunk) {
      const rec = chan.mac.seal(S2.RECORD.chunk, un(r.chunk.plaintext));
      assert.equal(hex(rec), r.chunk.record);
      assert.equal(P.decodeChunk(chan.pc.open(rec).data).offset, 262144);
    }
  });
}

test("отрицательные: записи, kx малого порядка, негодные Y, подпись с S ≥ L", () => {
  const k = (d) => ({ key: un(V.usual.ap[d].key), iv: un(V.usual.ap[d].iv) });
  const channel = (seq) => { const c = new S2.Channel(k("p2m"), k("m2p")); c.recvSeq = seq; return c; };
  for (const n of V.negative.records) assert.equal(channel(n.expectSeq).open(un(n.record)), null, n.name);
  assert.ok(channel(0).open(un(V.usual.messages.find((m) => m.type === "ping").record)), "сам кадр — годный");
  const kx = S2.newKx(un(I.pcKx));
  for (const n of V.negative.kx) assert.equal(S2.dh(kx.privateKey, un(n.kx)), null, n.kx);
  for (const n of V.negative.Y) assert.equal(cpace.scalarMultVfy(un(I.yb), un(n.Y)), null, n.name);
  assert.equal(P.verifyBytes(P.b64u(un(I.pcPub)), un(V.negative.sigPcNonCanonicalS.sig), S2.signed(S2.LABEL.pc, un(V.usual.th.h))), false);
});

test("пределы записи: текст до 1 МиБ, кусок до 28 + 256 КиБ, счётчик до 2³²", () => {
  const k = { key: crypto.randomBytes(32), iv: crypto.randomBytes(12) };
  const a = new S2.Channel(k, k);
  assert.ok(a.open(a.seal(1, Buffer.alloc(1 << 20))));
  assert.equal(a.open(a.seal(1, Buffer.alloc((1 << 20) + 1))), null);
  const b = new S2.Channel(k, k);
  assert.ok(b.open(b.seal(2, Buffer.alloc(28 + 262144))));
  assert.equal(b.open(b.seal(2, Buffer.alloc(29 + 262144))), null);
  const c = new S2.Channel(k, k);
  c.sendSeq = c.recvSeq = 2 ** 32 - 1;
  assert.ok(c.open(c.seal(1, Buffer.from("{}"))), "последняя");
  assert.ok(c.exhausted);
  assert.throws(() => c.seal(1, Buffer.from("{}")));
});

test("смена ключа и метка отката — из векторов", () => {
  const u = V.keyUpdate, neu = P.b64u(un(u.newPub));
  const m = S2.keyUpdateMessage(un(V.usual.th.m), un(I.macPub), un(u.newPub));
  assert.equal(hex(m), u.signed);
  assert.ok(P.verifyBytes(neu, un(u.sig), m));
  const h = JSON.parse(V.downgrade.withMarker.json);
  assert.ok(P.verify(h.pub, h.sig, V.downgrade.withMarker.message));
  assert.ok(P.fromB64u(h.nonce).subarray(24).equals(P.DOWNGRADE_MARK));
  assert.ok(P.fromB64u(P.newMarkedNonce()).subarray(24).equals(P.DOWNGRADE_MARK));
});

test("ключ ПК подписывает только mu-link/1 и mu-link/2 с TH из 32 байт", () => {
  const id = fromSeed(crypto.randomBytes(32));
  assert.equal(id.sign("share/1\nx"), "");
  assert.equal(id.sign2("share/2", crypto.randomBytes(32)), null);
  assert.equal(id.sign2(S2.LABEL.pc, crypto.randomBytes(31)), null);
  assert.equal(id.sign2(`${S2.LABEL.pc}\0`, crypto.randomBytes(32)), null);
});
