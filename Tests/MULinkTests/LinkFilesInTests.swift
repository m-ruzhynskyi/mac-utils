import XCTest
@testable import MULink

/// pc-files: §7.2 «папка под курсором», §7.3 файлы ПК → Mac, §7.4 «Беречь стрим». Двойник ПК на Swift, общие векторы.
final class LinkFilesInTests: XCTestCase {
    private static let frames: [String: Any] = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/mu-link/vectors.json")
        let data = (try? Data(contentsOf: url)) ?? Data("{}".utf8)
        let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return all["frames"] as? [String: Any] ?? [:]
    }()

    private func frame(_ key: String) throws -> String {
        let o = try XCTUnwrap(Self.frames[key], key)
        return String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self)
    }

    private func decode(_ key: String) throws -> LinkFrame { try LinkCodec.decode(try frame(key)) }

    /// Кадр после encode — тот же объект, что в векторах (поля и значения, без учёта порядка).
    private func assertSameAsVector(_ key: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let f = try decode(key)
        let again = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(LinkCodec.encode(f).utf8)) as? NSDictionary)
        XCTAssertEqual(again, Self.frames[key] as? NSDictionary, key, file: file, line: line)
    }

    // MARK: - Векторы

    func testVectorsDecodeAndEncodeTheSame() throws {
        let file = "6ba7b812-9dad-11d1-80b4-00c04fd430c8", batch = "6ba7b813-9dad-11d1-80b4-00c04fd430c8"
        let drag = "6ba7b814-9dad-11d1-80b4-00c04fd430c8"
        XCTAssertEqual(try decode("fileTarget").message, .fileTarget(batch: nil, drag: drag, target: nil))
        XCTAssertEqual(try decode("fileTargetBatch").message, .fileTarget(batch: batch, drag: drag, target: nil))
        guard case let .fileCancel(_, reason, sha, size) = try decode("fileCancelOnMac").message else { return XCTFail() }
        XCTAssertEqual(reason, "cancelled")
        XCTAssertEqual(sha?.count, 64)
        XCTAssertEqual(size, 18)
        XCTAssertEqual(try decode("fileTargetReply").message, .fileTarget(batch: nil, target: LinkDropTarget(kind: .folder, folder: "Отчёты")))
        XCTAssertEqual(try decode("fileTargetReply").id, "t2")
        XCTAssertEqual(try decode("fileAcceptFolder").message,
                       .fileAccept(file: "6ba7b810-9dad-11d1-80b4-00c04fd430c8", offset: 0, name: "март.xlsx",
                                   target: LinkDropTarget(kind: .folder, folder: "Отчёты")))
        guard case let .fileOffer(f, name, size, _, _, b, batchSize) = try decode("fileOfferToMac").message else { return XCTFail() }
        XCTAssertEqual([f, name, b ?? ""], [file, "Смета/v3.pdf", batch])
        XCTAssertEqual([size, batchSize ?? 0], [18, 18])
        XCTAssertEqual(try decode("fileAcceptOnMac").message, .fileAccept(file: file, offset: 0, name: "Смета/v3.pdf"))
        XCTAssertEqual(try decode("fileCancelDisabled").message, .fileCancel(file: file, reason: "disabled"))
        guard case .hello(let mac) = try decode("helloMacFiles").message else { return XCTFail() }
        XCTAssertEqual(mac.caps, [LinkWire.Cap.filesIn])
        guard case .hello(let pc) = try decode("helloPcFiles2").message else { return XCTFail() }
        XCTAssertTrue(pc.caps.contains(LinkWire.Cap.filesDrop) && pc.caps.contains(LinkWire.Cap.filesOut))
        for key in ["fileTarget", "fileTargetBatch", "fileTargetReply", "fileAcceptFolder", "fileOfferToMac", "fileAcceptOnMac",
                    "fileCancelDisabled", "fileCancelOnMac", "helloMacFiles"] {
            try assertSameAsVector(key)
        }
        // Прежние кадры — байт в байт: `file-accept` без `kind`/`folder` их не получает.
        XCTAssertFalse(LinkCodec.encode(try decode("fileAccept")).contains("kind"))
    }

    func testDropTargetFieldsAreSanitized() throws {
        let odd = try LinkCodec.decode(#"{"v":1,"type":"file-target","id":"x","kind":"weird","folder":"Отчёты"}"#)
        XCTAssertEqual(odd.message, .fileTarget(batch: nil, target: .fallback), "незнакомый kind — «С Mac», без имени папки")
        let long = try LinkCodec.decode(#"{"v":1,"type":"file-target","id":"x","kind":"folder","folder":"a\u0001b"}"#)
        XCTAssertEqual(long.message, .fileTarget(batch: nil, target: LinkDropTarget(kind: .folder, folder: "ab")))
        XCTAssertNil(LinkDropTarget(kind: .desktop, folder: "x").folder)
    }

    // MARK: - Имена

    func testIncomingNames() {
        XCTAssertEqual(LinkIncomingName.segments("Отчёты/март.xlsx"), ["Отчёты", "март.xlsx"])
        XCTAssertEqual(LinkIncomingName.segments("a:b/c\u{1}.txt"), ["a_b", "c_.txt"])
        for bad in ["", "/etc/passwd", "a/../b", "./a", "a//b", "C:/x", "\\\\srv\\x", ".."] {
            XCTAssertNil(LinkIncomingName.segments(bad), bad)
        }
        // Невидимые и направляющие (Cf) → «_» (ревью 1, Н8).
        XCTAssertEqual(LinkIncomingName.segments("звіт\u{202E}fdp.app"), ["звіт_fdp.app"])
        XCTAssertEqual(LinkIncomingName.segments("a\u{200B}b.txt"), ["a_b.txt"])
        // Разложенное «й» с Windows не приходит, но NFC всё равно.
        XCTAssertEqual(LinkIncomingName.segments("и\u{306}.txt"), ["й.txt"])
        let long = String(repeating: "ж", count: 200) + ".pdf"
        let cut = LinkIncomingName.cleanSegment(long)!
        XCTAssertLessThanOrEqual(cut.utf8.count, 255)
        XCTAssertTrue(cut.hasSuffix(".pdf"))
        let part = LinkIncomingName.part(for: URL(fileURLWithPath: "/tmp/" + cut))
        XCTAssertLessThanOrEqual(part.lastPathComponent.utf8.count, 255)
        XCTAssertTrue(part.lastPathComponent.hasSuffix(".mu-part"))
        let base = URL(fileURLWithPath: "/tmp/inbox")
        XCTAssertEqual(LinkIncomingName.inside(base, ["a", "b.txt"])?.path, "/tmp/inbox/a/b.txt")
        var taken: Set<String> = ["/tmp/inbox/отчёт.xlsx", "/tmp/inbox/отчёт (2).xlsx", "/tmp/inbox/README"]
        XCTAssertEqual(LinkIncomingName.free(URL(fileURLWithPath: "/tmp/inbox/отчёт.xlsx")) { taken.contains($0.path) }.lastPathComponent,
                       "отчёт (3).xlsx")
        XCTAssertEqual(LinkIncomingName.free(URL(fileURLWithPath: "/tmp/inbox/README")) { taken.contains($0.path) }.lastPathComponent,
                       "README (2)")
        taken = []
        XCTAssertEqual(LinkIncomingName.free(URL(fileURLWithPath: "/tmp/inbox/new.txt")) { taken.contains($0.path) }.lastPathComponent, "new.txt")
    }

    // MARK: - «Беречь стрим»

    func testPacerHalvesOnBadStreamAndRecovers() {
        var p = LinkFilePacer()
        // Без стрима — без предела, даже при плохой задержке.
        for r in [10, 12, 11] { p.observe(rttMs: r, now: 0) }
        p.observe(rttMs: 200, now: 1)
        XCTAssertNil(p.rate)
        XCTAssertEqual(p.delay(bytes: 1 << 20, now: 1), 0)
        // Замер скорости без предела: 64 МиБ за 1 с.
        for i in 0...8 { _ = p.delay(bytes: 8 << 20, now: 1 + Double(i) * 0.125) }
        _ = p.delay(bytes: 1, now: 2.1)
        XCTAssertNotNil(p.unlimited)
        p.setGuarding(true)
        p.observe(rttMs: 12, now: 3)
        XCTAssertNil(p.rate, "стриму хорошо — предела нет")
        p.observe(rttMs: 10 + LinkFilePacer.rttMargin + 5, now: 4)
        let first = try? XCTUnwrap(p.rate)
        XCTAssertNotNil(first)
        p.observe(rttMs: nil, lossPercent: 3, now: 5)
        XCTAssertEqual(p.rate, first.map { max(LinkFilePacer.minRate, $0 / 2) }, "потери — ещё вдвое")
        // Ведро: при пределе крупный кусок ждёт.
        XCTAssertGreaterThan(p.delay(bytes: 64 << 20, now: 6), 0)
        // Хорошо 5 с — на четверть быстрее.
        let low = p.rate!
        p.observe(rttMs: 11, now: 10)
        p.observe(rttMs: 11, now: 15.1)
        XCTAssertEqual(p.rate!, low * 1.25, accuracy: 1)
        // Не ниже 1 МиБ/с.
        for t in 0..<40 { p.observe(rttMs: 500, now: 20 + Double(t)) }
        XCTAssertEqual(p.rate, LinkFilePacer.minRate)
        // Стрим закончился — предела нет.
        p.setGuarding(false)
        XCTAssertNil(p.rate)
    }

    func testPacerLiftsLimitWhenGrownBackToUnlimitedSpeed() {
        var p = LinkFilePacer()
        for i in 0...10 { _ = p.delay(bytes: 1 << 20, now: Double(i) * 0.25) }  // ~4 МиБ/с без предела
        p.setGuarding(true)
        p.observe(rttMs: 10, now: 3)
        p.observe(rttMs: 100, now: 4)
        XCTAssertNotNil(p.rate)
        var t = 10.0
        while p.rate != nil, t < 400 { p.observe(rttMs: 10, now: t); t += 5.1 }
        XCTAssertNil(p.rate, "доросла до скорости без предела — предел снят")
    }

    /// Ревью 1, В7: задержка выросла навсегда (ретранслятор) и держится 2 мин без потерь — новая норма, предел растёт и
    /// снимается. Потери сбрасывают окно.
    func testPacerRecoversFromRttPlateau() {
        var p = LinkFilePacer()
        for i in 0...8 { _ = p.delay(bytes: 8 << 20, now: Double(i) * 0.125) }
        _ = p.delay(bytes: 1, now: 1.1)
        p.setGuarding(true)
        for t in 0..<12 { p.observe(rttMs: 20, now: 2 + Double(t)) }
        XCTAssertNil(p.rate)
        // Плато 80 мс: сначала — теснота, предел вниз до 1 МиБ/с.
        var t = 20.0
        while t < 20 + 60 { p.observe(rttMs: 80, now: t); t += 2 }
        XCTAssertEqual(p.rate, LinkFilePacer.minRate)
        // Потеря посреди плато — окно заново.
        p.observe(rttMs: nil, lossPercent: 5, now: t)
        let lossAt = t
        // Одни замеры потерь без потерь (stats MU Stream раз в секунду) окно не сбрасывают.
        while t < lossAt + LinkFilePacer.rebaseAfter - 2 { p.observe(rttMs: 80, now: t); p.observe(rttMs: nil, lossPercent: 0, now: t + 1); t += 2 }
        XCTAssertEqual(p.rate, LinkFilePacer.minRate, "ещё не 2 мин после потери")
        while t < lossAt + LinkFilePacer.rebaseAfter + 4 { p.observe(rttMs: 80, now: t); t += 2 }
        // Новая норма: дальше 80 мс — «хорошо», предел растёт каждые 5 с и в итоге снимается.
        let before = p.rate ?? 0
        while t < lossAt + 400, p.rate != nil { p.observe(rttMs: 81, now: t); t += 5.1 }
        XCTAssertGreaterThan(t, lossAt + LinkFilePacer.rebaseAfter)
        XCTAssertNil(p.rate, "предел снят, не залип на 1 МиБ/с (было \(before))")
    }

    // MARK: - Связь с двойником

    private func makeTwin(caps: [String] = LinkPCCore.defaultCaps) throws -> LinkTwinServer {
        let core = LinkPCCore(key: LinkKey(), name: "Рабочий ПК", version: "1.6.0")
        core.caps = caps
        let twin = LinkTwinServer(core: core)
        try twin.start()
        addTeardownBlock { twin.stop() }
        return twin
    }

    @MainActor
    private func wait(_ seconds: TimeInterval = 5, _ what: String, _ condition: @MainActor () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), what)
    }

    @MainActor
    private func pairedClient(_ twin: LinkTwinServer) async -> LinkClient {
        let client = LinkClient(signer: LinkKey(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Тестовый Mac",
                                port: twin.port, retryDelays: [0.1, 0.2], pingInterval: 0.2, silenceTimeout: 1, handshakeTimeout: 2,
                                commandTimeout: 0.5, pairingNetwork: nil, log: { _ in })
        addTeardownBlock { client.stop() }
        client.start()
        _ = twin.core.openPairing(code: "777777")
        _ = await client.pair(host: "127.0.0.1", code: "777777")
        await wait(3, "на связи") { if case .online = client.state { return true }; return false }
        return client
    }

    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [T] = []
        func add(_ e: T) { lock.withLock { list.append(e) } }
        var all: [T] { lock.withLock { list } }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool
        init(_ v: Bool) { value = v }
        var on: Bool { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
    }

    private final class Space: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int64?
        var bytes: Int64? { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
    }

    /// Папка приёма во временной папке; приём включён.
    private func receive(_ client: LinkClient, enabled: Flag = Flag(true), space: Space = Space()) throws -> (URL, Box<LinkFileReceiver.Event>) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mu-link-in-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appendingPathComponent("С ПК")
        let events = Box<LinkFileReceiver.Event>()
        client.incoming.configure(.init(folder: { inbox }, enabled: { enabled.on }, stateURL: root.appendingPathComponent("state.json"),
                                        freeSpace: { url in space.bytes ?? LinkFileReceiver.volumeFree(url) })) { events.add($0) }
        return (inbox, events)
    }

    private func blob(_ size: Int, tag: UInt8) -> Data {
        var bytes = [UInt8](repeating: 0, count: size)
        for i in stride(from: 0, to: size, by: 4096) { bytes[i] = UInt8(truncatingIfNeeded: i / 4096) &+ tag }
        return Data(bytes)
    }

    private func replies(_ twin: LinkTwinServer) -> [String] { twin.core.macFileReplies.map(\.type) }

    private func finished(_ events: Box<LinkFileReceiver.Event>) -> [URL]? {
        for case let .finished(_, urls) in events.all { return urls }
        return nil
    }

    @MainActor
    func testMacAnnouncesFilesInAndReceivesFileWithQuarantineAndFreeName() async throws {
        let twin = try makeTwin(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.filesOut])
        let client = await pairedClient(twin)
        XCTAssertEqual(twin.core.macCaps, [LinkWire.Cap.filesIn])
        let (inbox, events) = try receive(client)
        let data = blob(5_300_000, tag: 3)  // больше 4 МиБ — промежуточный `file-ack`
        twin.pushFile(name: "Смета/v3.pdf", data: data)
        await wait(10, "файл на Mac") { self.finished(events) != nil }
        let url = try XCTUnwrap(finished(events)?.first)
        XCTAssertEqual(url.path, inbox.appendingPathComponent("Смета/v3.pdf").path)
        XCTAssertEqual(try Data(contentsOf: url), data)
        XCTAssertGreaterThan(getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0), 0, "карантин")
        XCTAssertEqual(replies(twin).first, "file-accept")
        XCTAssertEqual(replies(twin).last, "file-done")
        XCTAssertTrue(twin.core.macFileReplies.contains { if case .fileAck(_, 4 << 20) = $0 { return true }; return false }, "ack каждые 4 МиБ")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + ".mu-part"))
        // Тот же файл ещё раз — «v3 (2).pdf», прежний не тронут.
        twin.pushFile(name: "Смета/v3.pdf", data: Data("ещё".utf8))
        await wait(10, "второй") { events.all.filter { if case .finished = $0 { return true }; return false }.count == 2 }
        // Новый пакет с папкой — в новую верхнюю папку «Смета (2)», в прежнюю «Смета» не пишет (§7.3).
        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("Смета (2)/v3.pdf")), Data("ещё".utf8))
        XCTAssertEqual(try Data(contentsOf: url), data)
        guard case let .fileDone(_, name)? = twin.core.macFileReplies.last else { return XCTFail() }
        XCTAssertEqual(name, "Смета (2)/v3.pdf")
        // Карантин и на созданных папках пакета.
        XCTAssertGreaterThan(getxattr(inbox.appendingPathComponent("Смета").path, "com.apple.quarantine", nil, 0, 0, 0), 0, "карантин папки")
        // Плоский файл с тем же именем — «(2)» у файла.
        twin.pushFile(name: "v3.pdf", data: Data("1".utf8))
        await wait(10, "третий") { events.all.filter { if case .finished = $0 { return true }; return false }.count == 3 }
        twin.pushFile(name: "v3.pdf", data: Data("2".utf8))
        await wait(10, "четвёртый") { events.all.filter { if case .finished = $0 { return true }; return false }.count == 4 }
        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("v3 (2).pdf")), Data("2".utf8))
    }

    @MainActor
    func testDisabledBadNameNoSpaceAndBadHash() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        let enabled = Flag(false), space = Space()
        let (inbox, _) = try receive(client, enabled: enabled, space: space)
        func lastCancel() -> String? { if case let .fileCancel(_, reason, _, _)? = twin.core.macFileReplies.last { return reason }; return nil }
        twin.pushFile(name: "a.txt", data: Data("x".utf8))
        await wait(3, "disabled") { lastCancel() == "disabled" }
        enabled.on = true
        twin.pushFile(name: "../a.txt", data: Data("x".utf8))
        await wait(3, "bad-name") { lastCancel() == "bad-name" }
        space.bytes = 10
        twin.pushFile(name: "a.txt", data: Data("x".utf8))
        await wait(3, "no-space") { lastCancel() == "no-space" }
        // `batchSize` меньше `size` запас не уменьшает (ревью 1, В4): 400 МБ при 300 МБ свободных — `no-space`.
        space.bytes = 300_000_000
        twin.pushFile(name: "big.bin", data: Data(count: 1000), batchSize: 0, fakeSize: 400_000_000)
        func count(_ reason: String) -> Int {
            twin.core.macFileReplies.filter { if case let .fileCancel(_, r, _, _) = $0 { return r == reason }; return false }.count
        }
        await wait(3, "no-space по size") { count("no-space") == 2 }
        XCTAssertFalse(twin.core.macFileReplies.contains { $0.type == "file-accept" }, "400 МБ не приняты")
        space.bytes = nil
        twin.pushFile(name: "a.txt", data: Data("x".utf8), sha256: String(repeating: "0", count: 64))
        await wait(3, "bad-hash") { lastCancel() == "bad-hash" }
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appendingPathComponent("a.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appendingPathComponent("a.txt.mu-part").path))
    }

    @MainActor
    func testResumeAfterBreakAndCancelByKey() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        let (inbox, events) = try receive(client)
        let data = blob(1_500_000, tag: 9)
        let file = UUID()
        twin.core.stopOutgoingAt = 600_000
        twin.pushFile(name: "big.bin", data: data, file: file)
        let part = inbox.appendingPathComponent("big.bin.mu-part")
        await wait(5, "часть записана") { ((try? FileManager.default.attributesOfItem(atPath: part.path))?[.size] as? Int) == 600_000 }
        twin.dropConnections()
        await wait(3, "ждём ПК") { events.all.contains { if case .waiting = $0 { return true }; return false } }
        await wait(5, "снова на связи") { if case .online = client.state { return true }; return false }
        twin.core.stopOutgoingAt = nil
        twin.pushFile(name: "big.bin", data: data, file: file)
        await wait(10, "докачан") { self.finished(events) != nil }
        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("big.bin")), data)
        XCTAssertTrue(twin.core.macFileReplies.contains { if case .fileAccept(_, 600_000, _, _) = $0 { return true }; return false }, "докачка с места обрыва")

        // Отмена ПК по ключу — недокачанное убрано, даже если файл в этом подключении не шёл.
        let other = blob(900_000, tag: 2)
        twin.core.stopOutgoingAt = 300_000
        twin.pushFile(name: "other.bin", data: other)
        let otherPart = inbox.appendingPathComponent("other.bin.mu-part")
        await wait(5, "часть второго") { FileManager.default.fileExists(atPath: otherPart.path) }
        twin.dropConnections()
        // Сначала Mac замечает обрыв (второе «жду ПК»), потом снова на связи: иначе отмена ушла бы в старое подключение.
        await wait(3, "ждём ПК снова") { events.all.filter { if case .waiting = $0 { return true }; return false }.count >= 2 }
        await wait(5, "снова на связи") { if case .online = client.state { return true }; return false }
        twin.pushCancel(file: UUID(), sha256: LinkClipImage.sha256Hex(other), size: other.count)
        await wait(3, "недокачанное убрано") { !FileManager.default.fileExists(atPath: otherPart.path) }
    }

    /// Ревью 1, В5: «Отменить» на Mac — `file-cancel` `cancelled` с ключом, недокачанное прочь; остальные файлы пакета —
    /// тот же отказ. Выключили приём посреди файла — `disabled`. Пришло больше, чем объявлено, — `io`.
    @MainActor
    func testCancelOnMacDisableMidFileAndOversize() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        let enabled = Flag(true)
        let (inbox, events) = try receive(client, enabled: enabled)
        func cancels() -> [(String, String?, Int?)] {
            twin.core.macFileReplies.compactMap { if case let .fileCancel(_, r, sha, size) = $0 { return (r, sha, size) }; return nil }
        }
        let batch = UUID().uuidString.lowercased()
        let data = blob(900_000, tag: 4)
        twin.core.stopOutgoingAt = 300_000
        twin.pushFile(name: "a.bin", data: data, batch: batch, batchSize: 2_000_000)
        let part = inbox.appendingPathComponent("a.bin.mu-part")
        await wait(5, "часть") { ((try? FileManager.default.attributesOfItem(atPath: part.path))?[.size] as? Int) == 300_000 }
        client.incoming.cancelIncoming()
        await wait(3, "отмена ушла") { cancels().contains { $0.0 == "cancelled" } }
        let c = try XCTUnwrap(cancels().first { $0.0 == "cancelled" })
        XCTAssertEqual(c.1, LinkClipImage.sha256Hex(data))
        XCTAssertEqual(c.2, data.count)
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path), "недокачанное убрано")
        XCTAssertTrue(events.all.contains(.failed(batch: batch, reason: "cancelled")))
        // Следующий файл того же пакета — тот же отказ.
        twin.pushFile(name: "b.bin", data: Data("b".utf8), batch: batch, batchSize: 1)
        await wait(3, "пакет отклонён") { cancels().filter { $0.0 == "cancelled" }.count == 2 }

        // Выключили приём посреди файла.
        twin.core.stopOutgoingAt = 300_000
        twin.pushFile(name: "c.bin", data: data)
        let cPart = inbox.appendingPathComponent("c.bin.mu-part")
        await wait(5, "часть c") { ((try? FileManager.default.attributesOfItem(atPath: cPart.path))?[.size] as? Int) == 300_000 }
        enabled.on = false
        twin.core.stopOutgoingAt = nil
        twin.pumpOutgoing()
        await wait(3, "disabled посреди файла") { cancels().contains { $0.0 == "disabled" } }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cPart.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appendingPathComponent("c.bin").path))
        enabled.on = true

        // Объявил 1000 байт, шлёт больше — обрыв `io`.
        twin.pushFile(name: "d.bin", data: blob(5000, tag: 5), sha256: String(repeating: "a", count: 64), fakeSize: 1000)
        await wait(3, "больше объявленного") { cancels().contains { $0.0 == "io" } }
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appendingPathComponent("d.bin.mu-part").path))
    }

    /// Ревью 1, Н2: два разных недокачанных с одним именем — у каждого свой `.mu-part`.
    @MainActor
    func testTwoPartialsWithTheSameNameKeepOwnParts() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        let (inbox, events) = try receive(client)
        twin.core.stopOutgoingAt = 100_000
        twin.pushFile(name: "звіт.xlsx", data: blob(500_000, tag: 6))
        let first = inbox.appendingPathComponent("звіт.xlsx.mu-part")
        await wait(5, "первая часть") { ((try? FileManager.default.attributesOfItem(atPath: first.path))?[.size] as? Int) == 100_000 }
        twin.dropConnections()
        await wait(3, "ждём ПК") { events.all.contains { if case .waiting = $0 { return true }; return false } }
        await wait(5, "снова на связи") { if case .online = client.state { return true }; return false }
        await wait(3, "ПК видит Mac") { twin.connectionCount == 1 }
        twin.pushFile(name: "звіт.xlsx", data: blob(400_000, tag: 7))
        let second = inbox.appendingPathComponent("звіт.xlsx (2).mu-part")
        await wait(5, "вторая часть рядом") { ((try? FileManager.default.attributesOfItem(atPath: second.path))?[.size] as? Int) == 100_000 }
        XCTAssertEqual((try? FileManager.default.attributesOfItem(atPath: first.path))?[.size] as? Int, 100_000, "первая не обрезана")
    }

    @MainActor
    func testDropTargetProbeAndBatchTarget() async throws {
        let twin = try makeTwin(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.filesDrop])
        let client = await pairedClient(twin)
        XCTAssertTrue(client.canDropToCursor)
        let probe = Box<LinkDropTarget?>()
        client.probeDropTarget(drag: "drag-1") { probe.add($0) }
        await wait(3, "проба") { !probe.all.isEmpty }
        XCTAssertEqual(probe.all.first, LinkDropTarget(kind: .folder, folder: "Отчёты"))
        XCTAssertEqual(twin.core.targetRequests, [nil], "проба без batch")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mu-drop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("март.xlsx")
        try Data("таблица".utf8).write(to: url)
        let events = Box<LinkFileSender.Event>()
        XCTAssertTrue(client.files.send([.init(url: url, name: "март.xlsx", size: 14)], drag: "drag-1") { events.add($0) })
        await wait(5, "готово") { events.all.contains { if case .finished = $0 { return true }; return false } }
        XCTAssertEqual(twin.core.targetRequests.count, 2)
        XCTAssertNotNil(twin.core.targetRequests.last ?? nil, "file-target с batch — до file-offer")
        XCTAssertTrue(events.all.contains(.target(LinkDropTarget(kind: .folder, folder: "Отчёты"))))

        // ПК молчит — проба отвечает nil через 1 с, а без `files-drop` проба не уходит вовсе.
        twin.core.ignoresTarget = true
        let silent = Box<LinkDropTarget?>()
        client.probeDropTarget(drag: "drag-1") { silent.add($0) }
        await wait(3, "без ответа") { !silent.all.isEmpty }
        XCTAssertEqual(silent.all.first, .some(nil))
    }

    /// Н1 / Р2-8: пакет привязан к папке под курсором сразу после броска (`bindDropTarget`), а файлы уходят позже с тем же
    /// номером пакета — `file-target` второй раз не идёт, ПК кладёт их в привязанную папку.
    @MainActor
    func testPresetBatchBoundBeforeSend() async throws {
        let twin = try makeTwin(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.filesDrop])
        let client = await pairedClient(twin)
        let bound = Box<LinkDropTarget?>()
        client.bindDropTarget(batch: "b-preset", drag: "drag-1") { bound.add($0) }
        await wait(3, "привязка") { !bound.all.isEmpty }
        XCTAssertEqual(bound.all.first, LinkDropTarget(kind: .folder, folder: "Отчёты"))
        XCTAssertEqual(twin.core.targetRequests, ["b-preset"])

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mu-drop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("март.xlsx")
        try Data("таблица".utf8).write(to: url)
        let events = Box<LinkFileSender.Event>()
        XCTAssertTrue(client.files.send([.init(url: url, name: "март.xlsx", size: 14)], batch: "b-preset") { events.add($0) })
        await wait(5, "готово") { events.all.contains { if case .finished = $0 { return true }; return false } }
        XCTAssertEqual(twin.core.targetRequests, ["b-preset"], "второго file-target нет")
        XCTAssertTrue(events.all.contains(.target(LinkDropTarget(kind: .folder, folder: "Отчёты"))), "file-accept того же пакета")
    }

    @MainActor
    func testOldPCWithoutFilesDropGetsNoTarget() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        XCTAssertFalse(client.canDropToCursor)
        let probe = Box<LinkDropTarget?>()
        client.probeDropTarget(drag: "drag-1") { probe.add($0) }
        await wait(2, "сразу nil") { !probe.all.isEmpty }
        XCTAssertEqual(probe.all.first, .some(nil))
        XCTAssertEqual(twin.core.targetRequests, [])
    }
}
