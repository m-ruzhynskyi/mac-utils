import CryptoKit
import MULinkCrypto
import XCTest

/// Общий файл `vectors-v2.json` (создаёт Node в ветке Windows). Swift считает всё сам из входов и сравнивает байт в байт;
/// подписи — проверкой (CryptoKit подписывает недетерминированно), дальше в журнал идут байты подписи из файла.
final class VectorTests: XCTestCase {
    private typealias J = [String: Any]
    private var v: J = [:]
    private var inputs: [String: Data] = [:]

    override func setUpWithError() throws {
        v = try fixture("vectors-v2.json")
        inputs = try XCTUnwrap(v["inputs"] as? [String: String]).filter { $0.key != "code" }.mapValues(hex)
    }

    private func dict(_ any: Any?, line: UInt = #line) throws -> J { try XCTUnwrap(any as? J, line: line) }
    private func bytes(_ any: Any?, line: UInt = #line) throws -> Data { hex(try XCTUnwrap(any as? String, line: line)) }
    private func raw(_ k: SymmetricKey) -> Data { k.withUnsafeBytes { Data($0) } }
    private func b64(_ s: Any?) throws -> Data {
        var t = try XCTUnwrap(s as? String).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return try XCTUnwrap(Data(base64Encoded: t))
    }

    private struct Message { let from: String, type: String, phase: String; let seq: UInt64?; let text: Data; let fields: J; let record: Data? }
    private func messages(_ section: J) throws -> [Message] {
        try XCTUnwrap(section["messages"] as? [J]).map { m in
            let text = Data(try XCTUnwrap(m["json"] as? String).utf8)
            return Message(from: m["from"] as! String, type: m["type"] as! String, phase: m["phase"] as! String, seq: (m["seq"] as? NSNumber)?.uint64Value,
                           text: text, fields: try dict(JSONSerialization.jsonObject(with: text)), record: (m["record"] as? String).map(hex))
        }
    }

    private func assertKeys(_ keys: LinkV2Keys, _ expected: Any?) throws {
        let e = try dict(expected)
        for (k, name) in [(keys.macToPC, "m2p"), (keys.pcToMac, "p2m")] {
            let x = try dict(e[name])
            XCTAssertEqual(raw(k.key), try bytes(x["key"]), name); XCTAssertEqual(k.iv, try bytes(x["iv"]), name)
        }
    }

    func testInputsAgree() throws {
        for (seed, pub) in [("macSeed", "macPub"), ("pcSeed", "pcPub")] {
            XCTAssertEqual(try Curve25519.Signing.PrivateKey(rawRepresentation: inputs[seed]!).publicKey.rawRepresentation, inputs[pub])
        }
        for (key, pub) in [("macKx", "macKxPub"), ("pcKx", "pcKxPub")] {
            XCTAssertEqual(try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: inputs[key]!).publicKey.rawRepresentation, inputs[pub])
        }
    }

    /// Обе стороны (Mac и ПК) проходят рукопожатие по байтам из файла. Возвращает журнал Mac после `mac-auth`.
    @discardableResult
    private func run(_ name: String) throws -> LinkV2Handshake {
        let s = try dict(v[name]), m = try messages(s), th = try dict(s["th"])
        let pairing = name == "pairing"
        let hello = (mac: m[0], pc: m[1])
        XCTAssertEqual(try b64(hello.mac.fields["pub"]), inputs["macPub"]); XCTAssertEqual(try b64(hello.mac.fields["kx"]), inputs["macKxPub"])
        XCTAssertEqual(try b64(hello.pc.fields["pub"]), inputs["pcPub"]); XCTAssertEqual(try b64(hello.pc.fields["kx"]), inputs["pcKxPub"])
        XCTAssertEqual(try b64(hello.mac.fields["nonce"]), inputs["Nc"]); XCTAssertEqual(try b64(hello.pc.fields["nonce"]), inputs["Ns"])
        func side(_ own: String, _ peer: String) throws -> LinkV2Handshake {
            try LinkV2Handshake(ownKx: .init(rawRepresentation: inputs[own]!), peerKx: inputs[peer]!, macPub: inputs["macPub"]!, pcPub: inputs["pcPub"]!,
                                macHello: hello.mac.text, pcHello: hello.pc.text)
        }
        var mac = try side("macKx", "pcKxPub"), pc = try side("pcKx", "macKxPub")
        XCTAssertEqual(mac.thHello, try bytes(th["h"]))
        try assertKeys(mac.handshakeKeys, s["hs"]); try assertKeys(pc.handshakeKeys, s["hs"])

        // pc-auth
        let pa = m[2], sigPC = try b64(pa.fields["sig"]), finPC = try b64(pa.fields["fin"])
        XCTAssertEqual(sigPC, try bytes(s["sigPc"])); XCTAssertEqual(pc.pcFin(sig: sigPC), try bytes(s["finPc"])); XCTAssertEqual(finPC, try bytes(s["finPc"]))
        try mac.receivePCAuth(pa.text, sig: sigPC, fin: finPC); pc.addPCAuth(pa.text)
        XCTAssertEqual(mac.thPC, try bytes(th["pc"]))

        if pairing {
            let c = try dict(s["cpace"]), code = try XCTUnwrap(try dict(v["inputs"])["code"] as? String)
            XCTAssertEqual(CPace.lvCat(Data("mu-link/2 pair".utf8), inputs["macPub"]!, inputs["pcPub"]!), try bytes(c["CI"]))
            XCTAssertEqual(CPace.generatorString(prs: Data(code.utf8), ci: try bytes(c["CI"]), sid: try XCTUnwrap(mac.thPC)), try bytes(c["generatorString"]))
            XCTAssertEqual(CPace.calculateGenerator(prs: Data(code.utf8), ci: try bytes(c["CI"]), sid: try XCTUnwrap(mac.thPC)), try bytes(c["g"]))
            let a = try XCTUnwrap(mac.pakeShare(code: code, scalar: inputs["ya"])), b = try XCTUnwrap(pc.pakeShare(code: code, scalar: inputs["yb"]))
            XCTAssertEqual(a.point, try bytes(c["Ya"])); XCTAssertEqual(b.point, try bytes(c["Yb"]))
            XCTAssertEqual(try b64(m[3].fields["Y"]), a.point); XCTAssertEqual(try b64(m[4].fields["Y"]), b.point)
            XCTAssertEqual(a.secret(with: b.point), try bytes(c["K"]))
            XCTAssertEqual(CPace.isk(sid: try XCTUnwrap(mac.thPC), k: try bytes(c["K"]), ya: a.point, ada: try bytes(c["ADa"]), yb: b.point, adb: try bytes(c["ADb"])),
                           try bytes(c["ISK"]))
            mac.addPakeA(m[3].text); pc.addPakeA(m[3].text)
            XCTAssertEqual(mac.thA, try bytes(th["a"]))
            try mac.derivePake(own: a, peer: b.point, ya: a.point, yb: b.point)
            try pc.derivePake(own: b, peer: a.point, ya: a.point, yb: b.point)
            XCTAssertEqual(pc.pcTag, try bytes(c["tagPc"])); XCTAssertEqual(try b64(m[4].fields["tag"]), pc.pcTag)
            XCTAssertTrue(mac.checkPCTag(try b64(m[4].fields["tag"])))
            // Отрицательные: чужой tag и негодные точки.
            let negative = try dict(v["negative"])
            XCTAssertFalse(mac.checkPCTag(try bytes(try dict(negative["tagPc"])["tag"])))
            for y in try XCTUnwrap(negative["Y"] as? [J]) {
                var copy = mac
                XCTAssertThrowsError(try copy.derivePake(own: a, peer: bytes(y["Y"]), ya: a.point, yb: bytes(y["Y"])), "\(y["name"] ?? "")") {
                    XCTAssertEqual($0 as? LinkV2.Failure, .badHandshake)
                }
            }
            mac.addPakeB(m[4].text); pc.addPakeB(m[4].text)
            XCTAssertEqual(mac.thB, try bytes(th["b"]))
            XCTAssertEqual(mac.macTag, try bytes(c["tagMac"]))
            XCTAssertTrue(pc.checkMacTag(try b64(m[5].fields["tag"])))
        }

        let ma = m[pairing ? 5 : 3], sigMac = try b64(ma.fields["sig"])
        XCTAssertEqual(ma.type, "mac-auth"); XCTAssertEqual(sigMac, try bytes(s["sigMac"]))
        XCTAssertEqual(mac.macFin(sig: sigMac), try bytes(s["finMac"]))
        try pc.receiveMacAuth(ma.text, sig: sigMac, fin: b64(ma.fields["fin"])); mac.addMacAuth(ma.text)
        XCTAssertEqual(mac.thM, try bytes(th["m"]))
        let ap = try XCTUnwrap(mac.applicationKeys)
        try assertKeys(ap, s["ap"]); try assertKeys(XCTUnwrap(pc.applicationKeys), s["ap"])

        // Все записи: запечатать самим — те же байты; открыть — тот же текст.
        var sealers: [String: LinkV2Sealer] = [:], openers: [String: LinkV2Opener] = [:]
        for x in m where x.phase != "open" {
            let k = x.phase == "hs" ? mac.handshakeKeys : ap, dir = x.from == "mac" ? k.macToPC : k.pcToMac, slot = x.phase + x.from
            var out = sealers[slot] ?? LinkV2Sealer(dir), into = openers[slot] ?? LinkV2Opener(dir)
            XCTAssertEqual(out.seq, x.seq, x.type)
            XCTAssertEqual(out.seal(.text, x.text), x.record, x.type)
            XCTAssertEqual(try into.open(XCTUnwrap(x.record)).plain, x.text, x.type)
            sealers[slot] = out; openers[slot] = into
        }
        return mac
    }

    func testOrdinary() throws {
        let mac = try run("usual")
        let chunk = try dict(try dict(v["usual"])["chunk"]), seq = try XCTUnwrap(chunk["seq"] as? NSNumber).uint64Value
        var out = LinkV2Sealer(try XCTUnwrap(mac.applicationKeys).macToPC, seq: seq)
        XCTAssertEqual(out.seal(.chunk, try bytes(chunk["plaintext"])), try bytes(chunk["record"]))
    }

    func testPairing() throws { try run("pairing") }

    func testKeyUpdate() throws {
        let mac = try run("usual"), k = try dict(v["keyUpdate"])
        let new = try Curve25519.Signing.PrivateKey(rawRepresentation: inputs["newMacSeed"]!).publicKey.rawRepresentation
        XCTAssertEqual(new, try bytes(k["newPub"]))
        let signed = LinkV2.keyUpdateInput(thM: try XCTUnwrap(mac.thM), oldPub: inputs["macPub"]!, newPub: new)
        XCTAssertEqual(signed, try bytes(k["signed"]))
        XCTAssertTrue(LinkV2.verify(pub: new, sig: try bytes(k["sig"]), message: signed))
        XCTAssertFalse(LinkV2.verify(pub: inputs["macPub"]!, sig: try bytes(k["sig"]), message: signed))
        var out = LinkV2Sealer(try XCTUnwrap(mac.applicationKeys).macToPC, seq: try XCTUnwrap(k["seq"] as? NSNumber).uint64Value)
        XCTAssertEqual(out.seal(.text, Data(try XCTUnwrap(k["json"] as? String).utf8)), try bytes(k["record"]))
    }

    func testNegativeRecords() throws {
        let mac = try run("usual"), records = try XCTUnwrap(try dict(v["negative"])["records"] as? [J])
        XCTAssertGreaterThanOrEqual(records.count, 11)
        for r in records {
            let keys = r["phase"] as? String == "hs" ? mac.handshakeKeys : try XCTUnwrap(mac.applicationKeys)
            var into = LinkV2Opener(r["to"] as? String == "pc" ? keys.macToPC : keys.pcToMac, seq: try XCTUnwrap(r["expectSeq"] as? NSNumber).uint64Value)
            XCTAssertThrowsError(try into.open(bytes(r["record"])), "\(r["name"] ?? "")") { XCTAssertEqual($0 as? LinkV2.Failure, .badRecord) }
        }
    }

    func testNegativeHandshake() throws {
        let n = try dict(v["negative"]), m = try messages(try dict(v["usual"]))
        func side(_ kx: Data) throws -> LinkV2Handshake {
            try LinkV2Handshake(ownKx: .init(rawRepresentation: inputs["macKx"]!), peerKx: kx, macPub: inputs["macPub"]!, pcPub: inputs["pcPub"]!,
                                macHello: m[0].text, pcHello: m[1].text)
        }
        for k in try XCTUnwrap(n["kx"] as? [J]) {
            XCTAssertThrowsError(try side(bytes(k["kx"])), "\(k["kx"] ?? "")") { XCTAssertEqual($0 as? LinkV2.Failure, .badHandshake) }
        }
        // S ≥ L (вторая «верная» форма той же подписи): fin верный, подпись — нет.
        let sig = try bytes(try dict(n["sigPcNonCanonicalS"])["sig"])
        var mac = try side(inputs["pcKxPub"]!)
        XCTAssertThrowsError(try mac.receivePCAuth(m[2].text, sig: sig, fin: mac.pcFin(sig: sig))) { XCTAssertEqual($0 as? LinkV2.Failure, .badSignature) }
    }

    func testRFCVectorsInSharedFile() throws {
        let rfc = try dict(v["rfc"])
        for x in try XCTUnwrap(rfc["x25519"] as? [J]) {
            guard let scalar = x["scalar"] as? String, let u = x["u"] as? String else { continue }
            let s = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: hex(scalar)).sharedSecretFromKeyAgreement(with: .init(rawRepresentation: hex(u)))
            XCTAssertEqual(s.withUnsafeBytes { Data($0) }, try bytes(x["out"]))
        }
        for x in try XCTUnwrap(rfc["ed25519"] as? [J]) {
            XCTAssertTrue(LinkV2.verify(pub: try bytes(x["pub"]), sig: try bytes(x["sig"]), message: try bytes(x["msg"])))
        }
        for x in try XCTUnwrap(rfc["chacha20poly1305"] as? [J]) {
            let box = try ChaChaPoly.seal(bytes(x["plaintext"]), using: SymmetricKey(data: bytes(x["key"])), nonce: .init(data: bytes(x["nonce"])), authenticating: bytes(x["aad"]))
            XCTAssertEqual(box.ciphertext, try bytes(x["ciphertext"])); XCTAssertEqual(box.tag, try bytes(x["tag"]))
        }
    }

    func testDowngradeMarker() throws {
        let d = try dict(v["downgrade"])
        XCTAssertEqual(LinkV2.downgradeMarker, try bytes(d["marker"]))
        for (name, marked) in [("withMarker", true), ("plain", false)] {
            let x = try dict(d[name]), h = try dict(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(x["json"] as? String).utf8)))
            XCTAssertEqual(LinkV2.hasDowngradeMarker(try b64(h["nonce"])), marked)
            XCTAssertTrue(LinkV2.verify(pub: try b64(h["pub"]), sig: try b64(h["sig"]), message: Data(try XCTUnwrap(x["message"] as? String).utf8)))
        }
    }
}
