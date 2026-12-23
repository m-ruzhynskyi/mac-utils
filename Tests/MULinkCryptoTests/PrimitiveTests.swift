import CryptoKit
import MULinkCrypto
import XCTest

func hex(_ s: String) -> Data {
    let c = Array(s.utf8.filter { $0 != 0x20 && $0 != 0x0A })
    return Data(stride(from: 0, to: c.count, by: 2).map { UInt8(String(decoding: c[$0..<$0 + 2], as: UTF8.self), radix: 16)! })
}

func fixture(_ name: String) throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/mu-link/\(name)")
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

/// Уровень 1 плана векторов: библиотеки вызываются правильно (RFC), и CPace сходится с черновиком (B.3).
final class PrimitiveTests: XCTestCase {
    func testX25519RFC7748() throws {
        let alice = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: hex("77076d0a7318a57d3c16c17251b26645" + "df4c2f87ebc0992ab177fba51db92c2a"))
        let bob = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: hex("de9edb7d7b7dc1b4d35b61c2ece43537" + "3f8343c85b78674dadfc7e146f882b4f"))
        let shared = try alice.sharedSecretFromKeyAgreement(with: bob).withUnsafeBytes { Data($0) }
        XCTAssertEqual(shared, hex("4a5d9d5ba4ce2de1728e3bf480350f25" + "e07e21c947d19e3376f09b3c1e161742"))
    }

    func testEd25519RFC8032VerifyOnly() {
        // Тест 1 (§7.1): пустое сообщение. CryptoKit подписывает недетерминированно, поэтому только проверка.
        let pub = hex("d75a980182b10ab7d54bfed3c964073a" + "0ee172f3daa62325af021a68f707511a")
        let sig = hex("e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
                      + "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
        XCTAssertTrue(LinkV2.verify(pub: pub, sig: sig, message: Data()))
        XCTAssertFalse(LinkV2.verify(pub: pub, sig: sig, message: Data([0])))
    }

    func testHKDFRFC5869() {
        let prk = HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: Data(repeating: 0x0B, count: 22)), salt: hex("000102030405060708090a0b0c"))
        XCTAssertEqual(Data(prk), hex("077709362c2e32df0ddc3f0dc47bba63" + "90b6c73bb50f9c3122ec844ad7c2b3e5"))
        let okm = HKDF<SHA256>.expand(pseudoRandomKey: prk, info: hex("f0f1f2f3f4f5f6f7f8f9"), outputByteCount: 42)
        XCTAssertEqual(okm.withUnsafeBytes { Data($0) },
                       hex("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"))
    }

    func testRistrettoRFC9496() throws {
        let f = try fixture("ristretto-cpace.json")
        let multiples = try XCTUnwrap(f["multiples"] as? [String]).map(hex)
        XCTAssertEqual(multiples.count, 16)
        for i in 1..<multiples.count {
            var scalar = Data(count: 32); scalar[0] = UInt8(i)
            XCTAssertEqual(Ristretto255.multiply(scalar, multiples[1]), multiples[i], "\(i)·B")
        }
        let invalid = try XCTUnwrap(f["invalidEncodings"] as? [String]).map(hex)
        XCTAssertGreaterThan(invalid.count, 25)
        var one = Data(count: 32); one[0] = 1
        for point in invalid {
            XCTAssertNil(Ristretto255.multiply(one, point))
            XCTAssertFalse(Ristretto255.isValid(point))
        }
        for v in try XCTUnwrap(f["fromHash"] as? [[String: String]]) {
            XCTAssertEqual(Ristretto255.point(fromHash: hex(v["in"]!)), hex(v["out"]!))
        }
    }

    func testCPaceStringHelpers() {
        XCTAssertEqual(CPace.prependLen(Data()), hex("00"))
        XCTAssertEqual(CPace.prependLen(Data(0..<127)).prefix(2), hex("7f00"))
        XCTAssertEqual(CPace.prependLen(Data(0..<128)).prefix(3), hex("800100"))
        XCTAssertEqual(CPace.lvCat(Data("1234".utf8), Data("5".utf8), Data(), Data("678".utf8)), hex("043132333401350003363738"))
        XCTAssertEqual(CPace.transcriptIR(Data("123".utf8), Data("PartyA".utf8), Data("234".utf8), Data("PartyB".utf8)),
                       hex("03313233065061727479410332333406506172747942"))
    }

    func testCPaceDraft21B3() throws {
        let f = try fixture("ristretto-cpace.json")
        let v = try XCTUnwrap(f["cpace"] as? [String: String]).mapValues(hex)
        let (prs, ci, sid) = (v["PRS"]!, v["CI"]!, v["sid"]!)
        XCTAssertEqual(CPace.generatorString(prs: prs, ci: ci, sid: sid), hex(try XCTUnwrap(f["generatorString"] as? String)))
        XCTAssertEqual(CPace.calculateGenerator(prs: prs, ci: ci, sid: sid), v["g"])
        let a = try XCTUnwrap(CPace.Share(prs: prs, ci: ci, sid: sid, scalar: v["ya"])), b = try XCTUnwrap(CPace.Share(prs: prs, ci: ci, sid: sid, scalar: v["yb"]))
        XCTAssertEqual(a.point, v["Ya"]); XCTAssertEqual(b.point, v["Yb"])
        XCTAssertEqual(a.secret(with: b.point), v["K"]); XCTAssertEqual(b.secret(with: a.point), v["K"])
        XCTAssertEqual(CPace.isk(sid: sid, k: v["K"]!, ya: v["Ya"]!, ada: v["ADa"]!, yb: v["Yb"]!, adb: v["ADb"]!), v["ISK_IR"])
        // B.3.10–B.3.11: верный вход и два, на которых протокол обязан прерваться.
        let m = try XCTUnwrap(f["scalarMult"] as? [String: Any])
        XCTAssertEqual(Ristretto255.multiply(hex(m["s"] as! String), hex(m["x"] as! String)), hex(m["out"] as! String))
        for y in try XCTUnwrap(m["invalid"] as? [String]) {
            XCTAssertNil(Ristretto255.multiply(hex(m["s"] as! String), hex(y)))
            XCTAssertNil(a.secret(with: hex(y)))
        }
    }

    func testRandomScalarsDiffer() throws {
        let a = try XCTUnwrap(Ristretto255.randomScalar()), b = try XCTUnwrap(Ristretto255.randomScalar())
        XCTAssertNotEqual(a, b); XCTAssertEqual(a.count, 32)
    }
}
