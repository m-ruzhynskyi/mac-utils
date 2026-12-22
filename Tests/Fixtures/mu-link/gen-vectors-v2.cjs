// Генератор общих векторов MU Link v2 (docs/mu-link-protocol.md, «Версия 2»). Самостоятельный: код windows/link не использует,
// поэтому сверка с ним — настоящая. Нужен @noble/curves (npm ci в windows/). Запуск из корня репозитория:
//   node Tests/Fixtures/mu-link/gen-vectors-v2.cjs > Tests/Fixtures/mu-link/vectors-v2.json
// Ключи, одноразовые значения и код — только для тестов.
const crypto = require("crypto");
const path = require("path");
const assert = require("assert/strict");
const find = (m) => require(require.resolve(m, { paths: [path.join(__dirname, "../../../windows"), process.cwd()] }));
const { ristretto255 } = find("@noble/curves/ed25519");
const Point = ristretto255.Point;

const hex = (b) => Buffer.from(b).toString("hex");
const un = (s) => Buffer.from(s.replace(/\s+/g, ""), "hex");
const b64u = (b) => Buffer.from(b).toString("base64url");
const A = (s) => Buffer.from(s, "ascii");
const cat = (...x) => Buffer.concat(x.map((y) => Buffer.from(y)));
const sha256 = (b) => crypto.createHash("sha256").update(b).digest();
const sha512 = (b) => crypto.createHash("sha512").update(b).digest();
const hmac = (k, b) => crypto.createHmac("sha256", k).update(b).digest();
const u32 = (n) => { const b = Buffer.alloc(4); b.writeUInt32BE(n); return b; };
const ZERO = Buffer.from([0]);

// ---------- примитивы ----------
const der = { ed: "302e020100300506032b657004220420", x: "302e020100300506032b656e04220420" };
const priv = (kind, seed) => crypto.createPrivateKey({ key: cat(un(der[kind]), seed), format: "der", type: "pkcs8" });
const pubOf = (key) => Buffer.from(crypto.createPublicKey(key).export({ format: "jwk" }).x, "base64url");
const edSign = (seed, m) => crypto.sign(null, m, priv("ed", seed));
const xpub = (seed) => pubOf(priv("x", seed));
const x25519 = (seed, pub) => crypto.diffieHellman({ privateKey: priv("x", seed),
  publicKey: crypto.createPublicKey({ key: { kty: "OKP", crv: "X25519", x: b64u(pub) }, format: "jwk" }) });
const hkdfExtract = (salt, ikm) => hmac(salt, ikm);
function hkdfExpand(prk, info, len) {
  let out = Buffer.alloc(0), t = Buffer.alloc(0);
  for (let i = 1; out.length < len; i++) { t = hmac(prk, cat(t, info, [i])); out = cat(out, t); }
  return out.subarray(0, len);
}
function aead(key, nonce, aad, plain) {
  const c = crypto.createCipheriv("chacha20-poly1305", key, nonce, { authTagLength: 16 });
  c.setAAD(aad, { plaintextLength: plain.length });
  return cat(c.update(plain), c.final(), c.getAuthTag());
}

// ---------- CPace, draft-irtf-cfrg-cpace-21 (ristretto255, SHA-512) ----------
function prependLen(d) {
  const n = []; let l = d.length;
  do { n.push(l < 128 ? l : (l & 0x7f) + 0x80); l >>= 7; } while (l);
  return cat(n, d);
}
const lvCat = (...x) => cat(...x.map(prependLen));
const DSI = A("CPaceRistretto255"), DSI_ISK = A("CPaceRistretto255_ISK");
function generatorString(prs, ci, sid) {
  const pad = Math.max(0, 128 - 1 - prependLen(prs).length - prependLen(DSI).length);
  return lvCat(DSI, prs, Buffer.alloc(pad), ci, sid);
}
// Point.hashToCurve(64 байта) у noble 1.9 — «байты → точка» RFC 9496 §4.3.4 (не hashToCurve из RFC 9380; ловит B.3.1).
const derive = (h) => Point.hashToCurve(h);
const scalar = (le) => BigInt("0x" + hex(Buffer.from(le).reverse()));
const mult = (s, p) => Buffer.from(p.multiply(Point.Fn.create(scalar(s))).toBytes());
/** null — неверное кодирование или нейтральный элемент: протокол обрывается. */
function multVfy(s, enc) {
  let p;
  try { p = Point.fromBytes(enc); } catch (_) { return null; }
  if (p.equals(Point.ZERO)) return null;
  return mult(s, p);
}
function cpace({ prs, ci, sid, ya, yb, ADa, ADb }) {
  const genStr = generatorString(prs, ci, sid), genHash = sha512(genStr), gen = derive(genHash);
  const Ya = mult(ya, gen), Yb = mult(yb, gen), K = multVfy(ya, Yb);
  assert.deepEqual(K, multVfy(yb, Ya));
  const transcript = cat(lvCat(Ya, ADa), lvCat(Yb, ADb));
  return { genStr, genHash, g: Buffer.from(gen.toBytes()), Ya, Yb, K, transcript, ISK: sha512(cat(lvCat(DSI_ISK, sid, K), transcript)) };
}

// ---------- 1. Библиотеки: значения из RFC, здесь только проверяются ----------
const rfc = {
  x25519: [
    { source: "RFC 7748 5.2", scalar: "a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4",
      u: "e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c", out: "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552" },
    { source: "RFC 7748 6.1", scalar: "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a",
      u: "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f", out: "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742" }],
  ed25519: [
    { source: "RFC 8032 7.1 TEST 1", seed: "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
      pub: "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", msg: "",
      sig: "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b" },
    { source: "RFC 8032 7.1 TEST 2", seed: "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
      pub: "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", msg: "72",
      sig: "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00" },
    { source: "RFC 8032 7.1 TEST 3", seed: "c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7",
      pub: "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025", msg: "af82",
      sig: "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a" }],
  hkdf: [{ source: "RFC 5869 A.1", ikm: "0b".repeat(22), salt: "000102030405060708090a0b0c", info: "f0f1f2f3f4f5f6f7f8f9", length: 42,
    prk: "077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5",
    okm: "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865" }],
  chacha20poly1305: [{ source: "RFC 8439 2.8.2", key: "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f",
    nonce: "070000004041424344454647", aad: "50515253c0c1c2c3c4c5c6c7",
    plaintext: hex(A("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.")),
    tag: "1ae10b594f09e26a7e902ecbd0600691" }],
  ristretto255: {
    source: "RFC 9496 A.1-A.3",
    multiples: ["00".repeat(32), "e2f2ae0a6abc4e71a884a961c500515f58e30b6aa582dd8db6a65945e08d2d76", "6a493210f7499cd17fecb510ae0cea23a110e8d5b901f8acadd3095c73a3b919",
      "94741f5d5d52755ece4f23f044ee27d5d1ea1e2bd196b462166b16152a9d0259"],
    invalid: ["00" + "ff".repeat(31), "ff".repeat(31) + "7f", "f3" + "ff".repeat(30) + "7f", "ed" + "ff".repeat(30) + "7f", "01" + "00".repeat(31),
      "ed57ffd8c914fb201471d1c3d245ce3c746fcbe63a3679d51b6a516ebebe0e20", "26948d35ca62e643e26a83177332e6b6afeb9d08e4268b650f1f5bbd8d81d371",
      "3eb858e78f5a7254d8c9731174a94f76755fd3941c0ac93735c07ba14579630e", "ec" + "ff".repeat(30) + "7f"],
    fromUniform: [
      { in: "5d1be09e3d0c82fc538112490e35701979d99e06ca3e2b5b54bffe8b4dc772c14d98b696a1bbfb5ca32c436cc61c16563790306c79eaca7705668b47dffe5bb6",
        out: "3066f82a1a747d45120d1740f14358531a8f04bbffe6a819f86dfe50f44a0a46" },
      { in: "f116b34b8f17ceb56e8732a60d913dd10cce47a6d53bee9204be8b44f6678b270102a56902e2488c46120e9276cfe54638286b9e4b3cdb470b542d46c2068d38",
        out: "f26e5b6f7d362d2d2a94c5d0e7602cb4773c95a2e5c31a64f133189fa76ed61b" }] },
};
for (const v of rfc.x25519) assert.equal(hex(x25519(un(v.scalar), un(v.u))), v.out);
for (const v of rfc.ed25519) { assert.equal(hex(pubOf(priv("ed", un(v.seed)))), v.pub); assert.equal(hex(edSign(un(v.seed), un(v.msg))), v.sig); }
for (const v of rfc.hkdf) { assert.equal(hex(hkdfExtract(un(v.salt), un(v.ikm))), v.prk); assert.equal(hex(hkdfExpand(un(v.prk), un(v.info), v.length)), v.okm); }
for (const v of rfc.chacha20poly1305) { const c = hex(aead(un(v.key), un(v.nonce), un(v.aad), un(v.plaintext))); assert.ok(c.endsWith(v.tag)); v.ciphertext = c.slice(0, -32); }
rfc.ristretto255.multiples.reduce((p, m) => { assert.equal(hex(p.toBytes()), m); return p.add(Point.BASE); }, Point.ZERO);
for (const bad of rfc.ristretto255.invalid) assert.throws(() => Point.fromBytes(un(bad)), bad);
for (const v of rfc.ristretto255.fromUniform) assert.equal(hex(derive(un(v.in)).toBytes()), v.out);

// ---------- 2. CPace: приложение B.3 черновика, значения — из текста черновика ----------
const b3 = {
  source: "draft-irtf-cfrg-cpace-21 B.3 (ristretto255, SHA-512)",
  PRS: hex(A("Password")), CI: "0b415f696e69746961746f720b425f726573706f6e646572", sid: "7e4b4791d6a8ef019b936c79fb7f2c57", ADa: hex(A("ADa")), ADb: hex(A("ADb")),
  generatorString: "11435061636552697374726574746f3235350850617373776f726464" + "00".repeat(100) + "180b415f696e69746961746f720b425f726573706f6e646572107e4b4791d6a8ef019b936c79fb7f2c57",
  generatorHash: "da6d3ddc8802fca9058755ffd3ebde08a9c2c74945901a258482a288b6663af06bf645c93cd1c51512307199c80e84908916d983b34af77205f90851a657ee27",
  g: "222b6b195fe84b1652badb6f6a3ae3d24341e7306967f0b8115b40d5698c7e56",
  ya: "da3d23700a9e5699258aef94dc060dfda5ebb61f02a5ea77fad53f4ff0976d08", Ya: "d6bac480f2c386c394efc7c47adb9925dcd2630b64f240c50f8d0eec482b9157",
  yb: "d2316b454718c35362d83d69df6320f38578ed5984651435e2949762d900b80d", Yb: "3ea7e0b19560d7c0b0f5734f63b955286dfa8232b5ebe63324e2d9e7433f7258",
  K: "80b69a8a76457ab6a4d7f887a4bf6b55a2f80ac19c333f917a05fc9887c8b40f",
  ISK_IR: "b69effbf61b51d56401c0f65601abe428de8206feaaf0e32198896dcae7b35cd2b38950a39dfd5d4a79164614c2984f7daa460b588c1e80c3fa2068af7900447",
  scalarMultVfy: {
    s: "7cd0e075fa7955ba52c02759a6c90dbbfc10e6d40aea8d283e407d88cf538a05", X: "2c3c6b8c4f3800e7aef6864025b4ed79bd599117e427c41bd47d93d654b4a51c",
    out: "7c13645fe790a468f62c39beb7388e541d8405d1ade69d1778c5fe3e7f6b600e",
    invalid: ["2b3c6b8c4f3800e7aef6864025b4ed79bd599117e427c41bd47d93d654b4a51c", "00".repeat(32)] },
};
{
  const r = cpace({ prs: un(b3.PRS), ci: un(b3.CI), sid: un(b3.sid), ya: un(b3.ya), yb: un(b3.yb), ADa: un(b3.ADa), ADb: un(b3.ADb) });
  for (const [k, v] of [["generatorString", r.genStr], ["generatorHash", r.genHash], ["g", r.g], ["Ya", r.Ya], ["Yb", r.Yb], ["K", r.K], ["ISK_IR", r.ISK]]) assert.equal(hex(v), b3[k], `B.3 ${k}`);
  assert.equal(hex(multVfy(un(b3.scalarMultVfy.s), un(b3.scalarMultVfy.X))), b3.scalarMultVfy.out);
  for (const y of b3.scalarMultVfy.invalid) assert.equal(multVfy(un(b3.scalarMultVfy.s), un(y)), null);
}

// ---------- 3. Наш протокол ----------
const seed = (label) => sha256(A(label));
const testScalar = (label) => { const s = seed(label); s[31] &= 0x0f; return s; };
const inp = {
  macSeed: seed("mu-link test mac"), pcSeed: seed("mu-link test pc"), newMacSeed: seed("mu-link/2 test new mac key"),
  macKx: seed("mu-link/2 test mac kx"), pcKx: seed("mu-link/2 test pc kx"), Nc: seed("mu-link/2 test client nonce"), Ns: seed("mu-link/2 test server nonce"),
  ya: testScalar("mu-link/2 test ya"), yb: testScalar("mu-link/2 test yb"), code: "042917",
};
const macPub = pubOf(priv("ed", inp.macSeed)), pcPub = pubOf(priv("ed", inp.pcSeed)), newMacPub = pubOf(priv("ed", inp.newMacSeed));
const Xm = xpub(inp.macKx), Xp = xpub(inp.pcKx);
const json = (type, id, fields) => JSON.stringify({ v: 2, type, id, ...fields });

function seal(key, iv, seq, kind, plain) {
  const head = Buffer.alloc(12);
  head.write("ML", 0, "ascii"); head[2] = 2; head[3] = kind; head.writeBigUInt64BE(BigInt(seq), 4);
  const nonce = Buffer.from(iv);
  for (let i = 0; i < 8; i++) nonce[4 + i] ^= head[4 + i];
  return cat(head, aead(key, nonce, head, Buffer.from(plain)));
}

function chunkV1() {
  const transfer = "3f2504e0-4f89-11d3-9a0c-0305e82c3301", offset = 262144, data = un("89504e47");
  const head = Buffer.alloc(28);
  head.write("ML", 0, "ascii"); head[2] = 1; head[3] = 2;
  un(transfer.replace(/-/g, "")).copy(head, 4); head.writeBigUInt64BE(BigInt(offset), 20);
  return cat(head, data);
}

function run(pairing) {
  let T = cat(A("mu-link/2 transcript"), ZERO);
  const th = {}, messages = [], out = {};
  const add = (m) => { T = cat(T, u32(Buffer.byteLength(m)), Buffer.from(m)); return sha256(T); };
  const seqs = {};
  const keys = {};
  const push = (from, type, phase, text) => {
    if (phase === "open") { messages.push({ from, type, phase, json: text }); return; }
    const dir = from === "mac" ? "m2p" : "p2m", k = `${phase} ${dir}`;
    const seq = seqs[k] = (seqs[k] ?? -1) + 1;
    messages.push({ from, type, phase, seq, json: text, record: hex(seal(keys[phase][dir].key, keys[phase][dir].iv, seq, 1, text)) });
  };
  const hm = json("hello", "a1", { role: "mac", app: "Mac Utils", version: "1.22.0", caps: ["files-in"], pub: b64u(macPub), nonce: b64u(inp.Nc), kx: b64u(Xm) });
  const hp = json("hello", "b1", { role: "pc", app: "MU Station", version: "1.7.0", caps: ["lock", "key-update"], pub: b64u(pcPub), nonce: b64u(inp.Ns), kx: b64u(Xp) });
  add(hm); th.h = add(hp);
  push("mac", "hello", "open", hm); push("pc", "hello", "open", hp);

  const dh = x25519(inp.macKx, Xp);
  assert.deepEqual(dh, x25519(inp.pcKx, Xm));
  const PRK = hkdfExtract(A("mu-link/2 hs"), dh);
  const E = (label, t, n) => hkdfExpand(PRK, cat(A(label), ZERO, t), n);
  const phaseKeys = (p, t) => ({ m2p: { key: E(`mu-link/2 ${p} key mac>pc`, t, 32), iv: E(`mu-link/2 ${p} iv mac>pc`, t, 12) },
    p2m: { key: E(`mu-link/2 ${p} key pc>mac`, t, 32), iv: E(`mu-link/2 ${p} iv pc>mac`, t, 12) } });
  keys.hs = phaseKeys("hs", th.h);
  const fkPc = E("mu-link/2 fin pc", th.h, 32), fkMac = E("mu-link/2 fin mac", th.h, 32);

  const sigPc = edSign(inp.pcSeed, cat(A("mu-link/2 pc-auth"), ZERO, th.h)), finPc = hmac(fkPc, cat(th.h, sigPc));
  const pcAuth = json("pc-auth", "b2", { sig: b64u(sigPc), fin: b64u(finPc) });
  th.pc = add(pcAuth); push("pc", "pc-auth", "hs", pcAuth);

  let TH = th.pc, tagMac = null;
  if (pairing) {
    const sid = th.pc, ci = lvCat(A("mu-link/2 pair"), macPub, pcPub);
    const c = cpace({ prs: A(inp.code), ci, sid, ya: inp.ya, yb: inp.yb, ADa: A("mac"), ADb: A("pc") });
    const pa = json("pake-a", "a2", { Y: b64u(c.Ya) });
    th.a = add(pa); push("mac", "pake-a", "hs", pa);
    const PRKp = hkdfExtract(A("mu-link/2 pake"), c.ISK);
    const ckPc = hkdfExpand(PRKp, cat(A("mu-link/2 pake pc"), ZERO, th.a), 32), ckMac = hkdfExpand(PRKp, cat(A("mu-link/2 pake mac"), ZERO, th.a), 32);
    const tagPc = hmac(ckPc, cat(th.a, c.Yb));
    const pb = json("pake-b", "b3", { Y: b64u(c.Yb), tag: b64u(tagPc), attemptsLeft: 4 });
    th.b = add(pb); push("pc", "pake-b", "hs", pb);
    tagMac = hmac(ckMac, th.b); TH = th.b;
    out.cpace = { PRS: hex(A(inp.code)), CI: hex(ci), sid: hex(sid), ADa: hex(A("mac")), ADb: hex(A("pc")), generatorString: hex(c.genStr), g: hex(c.g),
      Ya: hex(c.Ya), Yb: hex(c.Yb), K: hex(c.K), ISK: hex(c.ISK), prkPake: hex(PRKp), ckPc: hex(ckPc), ckMac: hex(ckMac), tagPc: hex(tagPc), tagMac: hex(tagMac) };
  }
  const sigMac = edSign(inp.macSeed, cat(A("mu-link/2 mac-auth"), ZERO, TH)), finMac = hmac(fkMac, cat(TH, sigMac));
  const macAuth = json("mac-auth", "a3", { sig: b64u(sigMac), fin: b64u(finMac), name: "Тестовый Mac", ...(tagMac ? { tag: b64u(tagMac) } : {}) });
  th.m = add(macAuth); push("mac", "mac-auth", "hs", macAuth);

  keys.ap = phaseKeys("ap", th.m);
  push("pc", "ready", "ap", json("ready", "b4", { name: "TEST-PC" }));
  push("mac", "ping", "ap", json("ping", "a4", { t: 7 }));
  push("mac", "clip-text", "ap", json("clip-text", "a5", { text: "Привет, MU Link" }));
  const dump = (k) => Object.fromEntries(["m2p", "p2m"].map((d) => [d, { key: hex(k[d].key), iv: hex(k[d].iv) }]));
  Object.assign(out, { messages, th: Object.fromEntries(Object.entries(th).map(([k, v]) => [k, hex(v)])), transcript: hex(T), dh: hex(dh), prk: hex(PRK),
    hs: dump(keys.hs), ap: dump(keys.ap), fkPc: hex(fkPc), fkMac: hex(fkMac), sigPc: hex(sigPc), finPc: hex(finPc), sigMac: hex(sigMac), finMac: hex(finMac) });
  return { out, keys, th };
}

const usual = run(false), pair = run(true);
const { keys, th } = usual;
const chunk = chunkV1();
usual.out.chunk = { from: "mac", phase: "ap", seq: 2, plaintext: hex(chunk), record: hex(seal(keys.ap.m2p.key, keys.ap.m2p.iv, 2, 2, chunk)) };

const kuMsg = cat(A("mu-link/2 key-update"), ZERO, th.m, macPub, newMacPub), kuSig = edSign(inp.newMacSeed, kuMsg);
const kuJson = json("key-update", "a6", { pub: b64u(newMacPub), sig: b64u(kuSig) });
const keyUpdate = { newPub: hex(newMacPub), signed: hex(kuMsg), sig: hex(kuSig), seq: 3, json: kuJson,
  record: hex(seal(keys.ap.m2p.key, keys.ap.m2p.iv, 3, 1, kuJson)) };

// hello v1 от нового ПК: метка MUL2DNGR в подписанном nonce.
const v1Nonce = cat(inp.Ns.subarray(0, 24), A("MUL2DNGR"));
const v1Msg = (n) => `mu-link/1\nserver\n${b64u(macPub)}\n${b64u(pcPub)}\n${b64u(inp.Nc)}\n${b64u(n)}`;
const v1Hello = (n) => JSON.stringify({ v: 1, type: "hello", id: "b1", role: "pc", app: "MU Station", version: "1.7.0", caps: ["lock"], pub: b64u(pcPub), nonce: b64u(n),
  sig: b64u(edSign(inp.pcSeed, Buffer.from(v1Msg(n)))) });
const downgrade = { marker: hex(A("MUL2DNGR")), clientNonce: b64u(inp.Nc), withMarker: { json: v1Hello(v1Nonce), message: v1Msg(v1Nonce) }, plain: { json: v1Hello(inp.Ns), message: v1Msg(inp.Ns) } };

// ---------- 4. Отрицательные ----------
const ping = usual.out.messages.find((m) => m.type === "ping"), ready = usual.out.messages.find((m) => m.type === "ready");
const rec = un(ping.record);
const flip = (b, i) => { const c = Buffer.from(b); c[i] ^= 1; return c; };
const m2p = keys.ap.m2p;
const record = (name, bytes, extra = {}) => ({ name, to: "pc", phase: "ap", expectSeq: 0, record: hex(bytes), error: "bad-record", close: 4400, ...extra });
const L = 2n ** 252n + 27742317777372353535851937790883648493n;
const le32 = (n) => Buffer.from(n.toString(16).padStart(64, "0"), "hex").reverse();
const highS = cat(un(usual.out.sigPc).subarray(0, 32), le32(scalar(un(usual.out.sigPc).subarray(32)) + L));
const negative = {
  records: [
    record("tag bit", flip(rec, rec.length - 1)), record("ciphertext bit", flip(rec, 12)), record("aad kind", flip(rec, 3)),
    record("seq + 1", seal(m2p.key, m2p.iv, 1, 1, ping.json)), record("replay of seq 0", rec, { expectSeq: 1 }),
    record("reflection: p2m as m2p", un(ready.record)), record("hs key in ap", un(usual.out.messages.find((m) => m.type === "mac-auth").record)),
    record("format 1", (() => { const c = Buffer.from(rec); c[2] = 1; return c; })()), record("sealed kind 3", seal(m2p.key, m2p.iv, 0, 3, ping.json)),
    record("shorter than header and tag", rec.subarray(0, 27)), record("empty", Buffer.alloc(0))],
  openFrameAfterHello: { json: json("lock", "a9", {}), error: "bad-record", close: 4400 },
  kx: ["00".repeat(32), "01" + "00".repeat(31), "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800", "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
    "ec" + "ff".repeat(30) + "7f", "ed" + "ff".repeat(30) + "7f", "ee" + "ff".repeat(30) + "7f"].map((kx) => ({ kx, error: "bad-handshake", close: 4401 })),
  Y: [{ name: "neutral", Y: "00".repeat(32) }, { name: "non-canonical", Y: "ed" + "ff".repeat(30) + "7f" }, { name: "B.3.11 Y_i1", Y: b3.scalarMultVfy.invalid[0] }],
  tagPc: { tag: hex(flip(un(pair.out.cpace.tagPc), 0)), error: "bad-code", close: 4403 },
  sigPcNonCanonicalS: { sig: hex(highS), error: "bad-signature", close: 4401 },
  v1Reply: [
    { name: "marker", proto: 1, hello: "withMarker", error: "downgrade", close: 4426 }, { name: "marker, proto 2", proto: 2, hello: "withMarker", error: "downgrade", close: 4426 },
    { name: "plain, proto 2", proto: 2, hello: "plain", error: "downgrade", close: 4426 }, { name: "plain, proto 1", proto: 1, hello: "plain", error: null, close: null }],
};
for (const k of negative.kx) assert.throws(() => x25519(inp.pcKx, un(k.kx)));
for (const y of negative.Y) assert.equal(multVfy(inp.yb, un(y.Y)), null);

process.stdout.write(JSON.stringify({
  comment: "MU Link v2: общие векторы Mac и ПК. Ключи только для тестов. Двоичное — hex, внутри json — base64url. Описание — docs/mu-link-protocol.md. Создаёт gen-vectors-v2.cjs.",
  rfc, cpaceDraft: b3,
  inputs: { ...Object.fromEntries(Object.entries(inp).map(([k, v]) => [k, typeof v === "string" ? v : hex(v)])), macPub: hex(macPub), pcPub: hex(pcPub), macKxPub: hex(Xm), pcKxPub: hex(Xp) },
  usual: usual.out, pairing: pair.out, keyUpdate, downgrade, negative,
}, null, 2) + "\n");
