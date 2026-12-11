import XCTest
@testable import MULink

/// Этап ④: `wol` в `status` (§6.7) — «Разбудить ПК».
final class LinkWolTests: XCTestCase {
    private static let frames: [String: Any] = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/mu-link/vectors.json")
        let data = (try? Data(contentsOf: url)) ?? Data("{}".utf8)
        let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return all["frames"] as? [String: Any] ?? [:]
    }()

    private func decode(_ o: Any) throws -> LinkMessage {
        let text = String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self)
        return try LinkCodec.decode(text).message
    }

    func testVectorDecodesWolAndCaps() throws {
        guard case .status(let s) = try decode(try XCTUnwrap(Self.frames["statusWol"])) else { return XCTFail("не status") }
        XCTAssertEqual(s.wol, LinkWol(mac: "0A:1B:2C:3D:4E:5F", ip: "192.168.1.20", prefix: 24))
        XCTAssertEqual(s.wol?.macBytes, [0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F])
        let hello = try XCTUnwrap(Self.frames["helloPcWol"] as? [String: Any])
        XCTAssertTrue((hello["caps"] as? [String] ?? []).contains(LinkWire.Cap.wol))
        guard case .status(let old) = try decode(try XCTUnwrap(Self.frames["statusServer"])) else { return XCTFail("не status") }
        XCTAssertNil(old.wol, "ПК без «Разбудить» — поля нет")
    }

    func testBadWolIsDropped() throws {
        func wol(_ w: [String: Any]) throws -> LinkWol? {
            let o: [String: Any] = ["v": 1, "type": "status", "id": "s", "name": "ПК", "os": "Windows", "uptime": 1, "app": "MU Station",
                                    "version": "1.0", "power": ["source": "ac", "percent": NSNull(), "minutesLeft": NSNull()], "wol": w]
            guard case .status(let s) = try decode(o) else { XCTFail("не status"); return nil }
            return s.wol
        }
        XCTAssertEqual(try wol(["mac": "0a-1b-2c-3d-4e-5f", "ip": "10.0.0.5", "prefix": 16])?.mac, "0A:1B:2C:3D:4E:5F")
        XCTAssertNil(try wol(["mac": "00:00:00:00:00:00", "ip": "10.0.0.5", "prefix": 16]))
        XCTAssertNil(try wol(["mac": "0A:1B:2C:3D:4E", "ip": "10.0.0.5", "prefix": 16]))
        XCTAssertNil(try wol(["mac": "0A:1B:2C:3D:4E:5F", "ip": "pc.local", "prefix": 24]))
        XCTAssertNil(try wol(["mac": "0A:1B:2C:3D:4E:5F", "ip": "10.0.0.5", "prefix": 32]))
        XCTAssertNil(try wol(["mac": "0A:1B:2C:3D:4E:5F", "ip": "10.0.0.5"]))
    }

    func testRoundTripAndOldFrameUnchanged() throws {
        let s = LinkStatus(name: "ПК", os: "Windows", uptime: 1, app: "MU Station", version: "1.0",
                           wol: LinkWol(mac: "0A:1B:2C:3D:4E:5F", ip: "192.168.1.20", prefix: 24))
        XCTAssertEqual(try LinkCodec.decode(LinkCodec.encode(LinkFrame(id: "x", message: .status(s)))).message, .status(s))
        let old = LinkCodec.encode(LinkFrame(id: "x", message: .status(LinkStatus(name: "ПК", os: "W", uptime: 1, app: "A", version: "1"))))
        XCTAssertFalse(old.contains("\"wol\""))
    }
}
