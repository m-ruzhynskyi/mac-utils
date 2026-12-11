import XCTest
@testable import MULink

/// Этап ③: поля `session` / `load` / `update` в `status` (§6.6) и список ПК (`LinkRoster`).
final class LinkStage3Tests: XCTestCase {
    private static let frames: [String: Any] = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/mu-link/vectors.json")
        let data = (try? Data(contentsOf: url)) ?? Data("{}".utf8)
        let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return all["frames"] as? [String: Any] ?? [:]
    }()

    private func status(_ key: String) throws -> LinkStatus {
        let o = try XCTUnwrap(Self.frames[key], "нет кадра \(key) в vectors.json")
        let text = String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self)
        guard case .status(let s) = try LinkCodec.decode(text).message else { XCTFail("не status"); throw CancellationError() }
        return s
    }

    // MARK: - status §6.6 (векторы общие с Windows)

    func testServerStatusFieldsDecode() throws {
        let s = try status("statusServer")
        XCTAssertEqual(s.session, LinkSession(kind: .rdp, state: .active, client: "MACBOOKAIR", fromLinkedMac: true,
                                              clipboardViaRdp: true, idleSec: 4))
        XCTAssertEqual(s.load, LinkLoad(cpu: 7, mem: 41, diskFreeGB: 212, uptime: 93784))
        XCTAssertEqual(s.update, LinkUpdate(pending: "1.3.40", when: "night"))

        let away = try status("statusServerAway")
        XCTAssertEqual(away.session?.state, .disconnected)
        XCTAssertEqual(away.session?.clipboardViaRdp, false)
        XCTAssertNil(away.session?.idleSec)
        XCTAssertNil(away.load?.cpu, "null — nil, не 0")
        XCTAssertNil(away.update?.pending)
    }

    func testOldStatusHasNoServerFields() throws {
        let s = try status("status")
        XCTAssertNil(s.session)
        XCTAssertNil(s.load)
        XCTAssertNil(s.update)
    }

    func testServerFieldsRoundTripAndOldFrameUnchanged() throws {
        let full = LinkStatus(name: "ПК", os: "Windows", uptime: 60, app: "MU Station", version: "1.0.0",
                              session: LinkSession(kind: .console, state: .locked), load: LinkLoad(cpu: 3, mem: nil),
                              update: LinkUpdate(pending: nil, when: "idle"))
        let text = LinkCodec.encode(LinkFrame(id: "x", message: .status(full)))
        XCTAssertEqual(try LinkCodec.decode(text).message, .status(full))

        let old = LinkStatus(name: "ПК", os: "Windows", uptime: 60, app: "Mac Utils Share", version: "1.3.0")
        let oldText = LinkCodec.encode(LinkFrame(id: "x", message: .status(old)))
        for field in ["session", "load", "update"] { XCTAssertFalse(oldText.contains("\"\(field)\""), "старый кадр без \(field)") }
    }

    func testUnknownSessionValuesAreUnknownNotErrors() throws {
        let text = #"{"v":1,"type":"status","id":"a","name":"","os":"","uptime":1,"app":"","version":"","power":{"source":"ac"},"#
            + #""session":{"kind":"wts-future","state":"sleeping","client":"\#(String(repeating: "x", count: 80))"},"load":{"cpu":"7"}}"#
        guard case .status(let s) = try LinkCodec.decode(text).message else { return XCTFail("не status") }
        XCTAssertEqual(s.session?.kind, .unknown)
        XCTAssertEqual(s.session?.state, .unknown)
        XCTAssertEqual(s.session?.client.count, 64)
        XCTAssertEqual(s.session?.clipboardViaRdp, false)
    }

    // MARK: - Список ПК

    private func tempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mu-roster-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Mac Utils до этапа ③: есть только `mu-link.json`. Связанный ПК — первый в списке, пара та же, сопрягать заново не нужно.
    func testExistingPairBecomesFirstPCWithoutRepairing() throws {
        let folder = try tempFolder()
        let old = FileLinkPairStorage(url: folder.appendingPathComponent("mu-link.json"))
        let pair = LinkPair(host: "100.64.0.7", pcKey: "pc-key", pcName: "Рабочий ПК", customName: "Мини-ПК",
                            pairedAt: Date(timeIntervalSince1970: 1_765_000_000)) // iso8601 без долей секунды
        try old.save(pair)

        let store = LinkRosterStore(folder: folder)
        let roster = store.load()
        XCTAssertEqual(roster.ids, [LinkRoster.mainID], "нет файла списка — один, прежний ПК")
        XCTAssertEqual(store.pairStorage(for: LinkRoster.mainID).load(), pair, "пара — из того же файла")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.listURL.path), "чтение списка ничего не пишет")
    }

    func testRosterAddRemoveSaveLoad() throws {
        let store = LinkRosterStore(folder: try tempFolder())
        var roster = store.load()
        let second = try XCTUnwrap(roster.add(id: "pc-2"))
        XCTAssertNil(roster.add(id: "pc-2"), "повтор не добавляется")
        XCTAssertNil(roster.add(id: "../evil"), "id идёт в имя файла — только латиница, цифры, дефис")
        try store.pairStorage(for: second).save(LinkPair(host: "192.168.1.20", pcKey: "k2", pcName: "Второй"))
        try store.save(roster)
        XCTAssertEqual(store.load().ids, [LinkRoster.mainID, "pc-2"])
        XCTAssertEqual(store.pairStorage(for: "pc-2").url.lastPathComponent, "mu-link-pc-2.json")

        roster.remove(LinkRoster.mainID)
        XCTAssertEqual(roster.ids.first, LinkRoster.mainID, "первый не убирается")
        roster.remove("pc-2")
        store.removePair(of: "pc-2")
        try store.save(roster)
        XCTAssertEqual(store.load().ids, [LinkRoster.mainID])
        XCTAssertNil(store.pairStorage(for: "pc-2").load(), "пара убранного ПК стёрта")
    }

    func testRosterIgnoresBrokenFileAndCapsCount() throws {
        let store = LinkRosterStore(folder: try tempFolder())
        try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
        try Data("{не json".utf8).write(to: store.listURL)
        XCTAssertEqual(store.load().ids, [LinkRoster.mainID])

        let many = LinkRoster(ids: ["a", "main", "a"] + (1...20).map { "pc\($0)" })
        XCTAssertEqual(many.ids.first, LinkRoster.mainID)
        XCTAssertEqual(many.ids.count, LinkRoster.maxCount)
        XCTAssertEqual(Set(many.ids).count, many.ids.count, "без повторов")
    }
}
