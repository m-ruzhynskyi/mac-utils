import CryptoKit
import MULinkCrypto
import XCTest

/// Склейка v2: обе стороны сходятся, любая подмена — нет; записи не повторить, не переставить и не отразить.
final class HandshakeTests: XCTestCase {
    private let mac = Curve25519.Signing.PrivateKey(), pc = Curve25519.Signing.PrivateKey()
    private var macPub: Data { mac.publicKey.rawRepresentation }
    private var pcPub: Data { pc.publicKey.rawRepresentation }

    private func start(pcHelloSeenByMac: Data? = nil) throws -> (mac: LinkV2Handshake, pc: LinkV2Handshake) {
        let kxM = Curve25519.KeyAgreement.PrivateKey(), kxP = Curve25519.KeyAgreement.PrivateKey()
        // Как на проводе: `kx` — внутри `hello`, поэтому журналы двух каналов всегда разные.
        let h1 = Data("mac hello".utf8) + kxM.publicKey.rawRepresentation, h2 = Data("pc hello".utf8) + kxP.publicKey.rawRepresentation
        return (try LinkV2Handshake(ownKx: kxM, peerKx: kxP.publicKey.rawRepresentation, macPub: macPub, pcPub: pcPub, macHello: h1, pcHello: pcHelloSeenByMac ?? h2),
                try LinkV2Handshake(ownKx: kxP, peerKx: kxM.publicKey.rawRepresentation, macPub: macPub, pcPub: pcPub, macHello: h1, pcHello: h2))
    }

    private func pcAuth(_ s: inout (mac: LinkV2Handshake, pc: LinkV2Handshake)) throws {
        let sig = try pc.signature(for: s.pc.pcAuthInput), fin = s.pc.pcFin(sig: sig), m = Data("pc-auth".utf8)
        s.pc.addPCAuth(m)
        try s.mac.receivePCAuth(m, sig: sig, fin: fin)
    }

    private func macAuth(_ s: inout (mac: LinkV2Handshake, pc: LinkV2Handshake)) throws {
        let sig = try mac.signature(for: XCTUnwrap(s.mac.macAuthInput)), fin = try XCTUnwrap(s.mac.macFin(sig: sig)), m = Data("mac-auth".utf8)
        s.mac.addMacAuth(m)
        try s.pc.receiveMacAuth(m, sig: sig, fin: fin)
    }

    /// PAKE до `pake-b` включительно.
    private func pake(_ s: inout (mac: LinkV2Handshake, pc: LinkV2Handshake), macCode: String, pcCode: String) throws {
        let a = try XCTUnwrap(s.mac.pakeShare(code: macCode)), b = try XCTUnwrap(s.pc.pakeShare(code: pcCode)), ma = Data("pake-a".utf8), mb = Data("pake-b".utf8)
        s.mac.addPakeA(ma); s.pc.addPakeA(ma)
        try s.pc.derivePake(own: b, peer: a.point, ya: a.point, yb: b.point)
        try s.mac.derivePake(own: a, peer: b.point, ya: a.point, yb: b.point)
        s.mac.addPakeB(mb); s.pc.addPakeB(mb)
    }

    private func assertSame(_ a: LinkV2Keys?, _ b: LinkV2Keys?, line: UInt = #line) throws {
        let a = try XCTUnwrap(a, line: line), b = try XCTUnwrap(b, line: line)
        XCTAssertEqual(a.macToPC.key, b.macToPC.key, line: line); XCTAssertEqual(a.macToPC.iv, b.macToPC.iv, line: line)
        XCTAssertEqual(a.pcToMac.key, b.pcToMac.key, line: line); XCTAssertEqual(a.pcToMac.iv, b.pcToMac.iv, line: line)
        XCTAssertNotEqual(a.macToPC.key, a.pcToMac.key, line: line)
    }

    func testOrdinaryHandshake() throws {
        var s = try start()
        try assertSame(s.mac.handshakeKeys, s.pc.handshakeKeys)
        XCTAssertNil(s.mac.applicationKeys)
        try pcAuth(&s); try macAuth(&s)
        try assertSame(s.mac.applicationKeys, s.pc.applicationKeys)
        XCTAssertNotEqual(s.mac.applicationKeys?.macToPC.key, s.mac.handshakeKeys.macToPC.key)
    }

    func testPairingHandshake() throws {
        var s = try start()
        try pcAuth(&s); try pake(&s, macCode: "123456", pcCode: "123456")
        XCTAssertTrue(s.mac.checkPCTag(try XCTUnwrap(s.pc.pcTag)))
        XCTAssertTrue(s.pc.checkMacTag(try XCTUnwrap(s.mac.macTag)))
        XCTAssertNotEqual(s.mac.macTag, s.mac.pcTag)
        try macAuth(&s)
        try assertSame(s.mac.applicationKeys, s.pc.applicationKeys)
    }

    func testWrongCodeFailsBothTags() throws {
        var s = try start()
        try pcAuth(&s); try pake(&s, macCode: "123456", pcCode: "123457")
        XCTAssertFalse(s.mac.checkPCTag(try XCTUnwrap(s.pc.pcTag)))
        XCTAssertFalse(s.pc.checkMacTag(try XCTUnwrap(s.mac.macTag)))
    }

    /// Подмена любого байта hello (caps, version, kx): подпись и fin считаются над другим журналом.
    func testChangedHelloBreaksPCAuth() throws {
        var s = try start(pcHelloSeenByMac: Data("pc hellO".utf8))
        XCTAssertThrowsError(try pcAuth(&s)) { XCTAssertEqual($0 as? LinkV2.Failure, .badSignature) }
    }

    /// F2: у посредника свои одноразовые ключи к каждой стороне — подпись ПК из одного канала в другом не сходится.
    func testRelayedAuthenticationFails() throws {
        var toMac = try start(), toPC = try start()
        let sig = try pc.signature(for: toPC.pc.pcAuthInput)
        let m = Data("pc-auth".utf8)
        XCTAssertThrowsError(try toMac.mac.receivePCAuth(m, sig: sig, fin: toPC.pc.pcFin(sig: sig)))
        XCTAssertThrowsError(try toMac.mac.receivePCAuth(m, sig: sig, fin: toMac.pc.pcFin(sig: sig)), "fin верный, подпись чужая")
        toPC.pc.addPCAuth(m)
    }

    func testFinRequired() throws {
        var s = try start()
        let sig = try pc.signature(for: s.pc.pcAuthInput)
        XCTAssertThrowsError(try s.mac.receivePCAuth(Data(), sig: sig, fin: Data(count: 32)))
        XCTAssertThrowsError(try s.mac.receivePCAuth(Data(), sig: sig, fin: Data()))
    }

    func testReflectionAndSmallOrderRejected() throws {
        let kx = Curve25519.KeyAgreement.PrivateKey(), other = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        func make(_ peer: Data, _ a: Data, _ b: Data) throws { _ = try LinkV2Handshake(ownKx: kx, peerKx: peer, macPub: a, pcPub: b, macHello: Data(), pcHello: Data()) }
        XCTAssertNoThrow(try make(other, macPub, pcPub))
        var one = Data(count: 32); one[0] = 1
        let order8 = hex("e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800")
        for peer in [kx.publicKey.rawRepresentation, Data(count: 32), one, order8, Data(count: 31)] {
            XCTAssertThrowsError(try make(peer, macPub, pcPub)) { XCTAssertEqual($0 as? LinkV2.Failure, .badHandshake) }
        }
        XCTAssertThrowsError(try make(other, macPub, macPub)) { XCTAssertEqual($0 as? LinkV2.Failure, .badHandshake) }
    }

    func testInvalidPakePointAborts() throws {
        var s = try start()
        try pcAuth(&s)
        let a = try XCTUnwrap(s.mac.pakeShare(code: "123456"))
        s.mac.addPakeA(Data())
        for y in [Data(count: 32), Data(repeating: 0xFF, count: 32), Data(count: 5)] {
            XCTAssertThrowsError(try s.mac.derivePake(own: a, peer: y, ya: a.point, yb: y)) { XCTAssertEqual($0 as? LinkV2.Failure, .badHandshake) }
        }
    }

    func testSigningInputsAndMarker() {
        let th = Data(repeating: 7, count: 32)
        XCTAssertTrue(LinkV2.isMacAuthInput(LinkV2.authInput(LinkV2.macAuthLabel, th: th)))
        XCTAssertFalse(LinkV2.isMacAuthInput(LinkV2.authInput(LinkV2.macAuthLabel, th: th + [0])))
        XCTAssertFalse(LinkV2.isMacAuthInput(LinkV2.authInput(LinkV2.pcAuthLabel, th: th)))
        XCTAssertFalse(LinkV2.isMacAuthInput(LinkV2.keyUpdateInput(thM: th, oldPub: th, newPub: th)))
        XCTAssertTrue(LinkV2.hasDowngradeMarker(Data(count: 24) + Data("MUL2DNGR".utf8)))
        XCTAssertFalse(LinkV2.hasDowngradeMarker(Data(count: 32)))
        XCTAssertFalse(LinkV2.hasDowngradeMarker(Data("MUL2DNGR".utf8)))
    }

    // MARK: записи

    private func traffic() throws -> LinkV2Keys { try start().mac.handshakeKeys }

    func testRecordsInOrder() throws {
        let k = try traffic().macToPC
        var out = LinkV2Sealer(k), into = LinkV2Opener(k)
        for (i, kind) in [LinkV2Record.Kind.text, .chunk, .text].enumerated() {
            let plain = Data("запись \(i)".utf8), sealed = try XCTUnwrap(out.seal(kind, plain))
            XCTAssertEqual(sealed.count, plain.count + LinkV2Record.overhead)
            // Со срезом данных (startIndex ≠ 0) — так же.
            let got = try into.open((Data([9]) + sealed).dropFirst())
            XCTAssertEqual(got.kind, kind); XCTAssertEqual(got.plain, plain)
        }
        XCTAssertEqual(into.seq, 3)
    }

    /// Любая порча, повтор, пропуск, перестановка и отражение — `bad-record`, и дальше не открывается ничего.
    func testTamperedRecordsAreFatal() throws {
        let keys = try traffic(), k = keys.macToPC
        var out = LinkV2Sealer(k)
        let r0 = try XCTUnwrap(out.seal(.text, Data("a".utf8))), r1 = try XCTUnwrap(out.seal(.text, Data("b".utf8)))
        func flip(_ i: Int) -> Data { var d = r0; d[i] ^= 1; return d }
        var cases: [(String, [Data])] = (0..<r0.count).map { ("байт \($0)", [flip($0)]) }
        cases += [("повтор", [r0, r0]), ("пропуск", [r1]), ("перестановка", [r1, r0]), ("короткая", [r0.prefix(20)]), ("пустая", [Data()])]
        for (name, records) in cases {
            var into = LinkV2Opener(k)
            XCTAssertThrowsError(try records.forEach { _ = try into.open($0) }, name) { XCTAssertEqual($0 as? LinkV2.Failure, .badRecord) }
            XCTAssertThrowsError(try into.open(r0), "\(name): после ошибки")
        }
        var reflected = LinkV2Opener(keys.pcToMac)
        XCTAssertThrowsError(try reflected.open(r0))
    }

    func testRecordLimits() throws {
        let k = try traffic().macToPC
        var out = LinkV2Sealer(k), into = LinkV2Opener(k)
        XCTAssertNil(out.seal(.text, Data(count: LinkV2Record.maxText + 1)))
        XCTAssertNil(out.seal(.chunk, Data(count: LinkV2Record.maxChunk + 1)))
        XCTAssertEqual(out.seq, 0)
        XCTAssertNoThrow(try into.open(XCTUnwrap(out.seal(.text, Data(count: LinkV2Record.maxText)))))
        var last = LinkV2Sealer(k, seq: LinkV2Record.seqLimit - 1), lastIn = LinkV2Opener(k, seq: LinkV2Record.seqLimit - 1)
        XCTAssertNoThrow(try lastIn.open(XCTUnwrap(last.seal(.text, Data()))))
        XCTAssertTrue(last.isExhausted); XCTAssertNil(last.seal(.text, Data()))
    }
}
