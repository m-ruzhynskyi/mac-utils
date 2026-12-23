import XCTest
@testable import MacUtils
@testable import MULink
@testable import MUPCFiles

/// MOON-4 в приложении: события MU Link → события окна прогресса, папка под курсором (§7.2) и приём ПК → Mac (§7.3).
/// Ничего не отправляется.
@MainActor
final class PCFilesCenterTests: XCTestCase {
    func testLinkEventsMapToTransferEvents() {
        XCTAssertEqual(LinkFilesTransport.map(.preparing(index: 2)), .preparing(index: 2))
        XCTAssertEqual(LinkFilesTransport.map(.progress(bytes: 5, total: 9, index: 1)), .progress(bytes: 5, total: 9, index: 1))
        XCTAssertEqual(LinkFilesTransport.map(.waiting), .waiting)
        XCTAssertEqual(LinkFilesTransport.map(.finished(.done(names: ["a"], skipped: ["b"]))), .done(names: ["a"], skipped: ["b"]))
        XCTAssertEqual(LinkFilesTransport.map(.finished(.cancelled)), .cancelled)
        XCTAssertEqual(LinkFilesTransport.map(.finished(.unsupported)), .unsupported)
        XCTAssertEqual(LinkFilesTransport.map(.finished(.failed("no-space"))), .failed("no-space"))
        XCTAssertFalse(PCFilesCenter.transport.canSend, "под тестами связи с ПК нет — бросать некуда")
        XCTAssertFalse(PCFilesCenter.available)
    }

    func testDropTargetMapsToPlace() {
        XCTAssertEqual(LinkFilesTransport.place(LinkDropTarget(kind: .folder, folder: "Отчёты")), .folder("Отчёты"))
        XCTAssertEqual(LinkFilesTransport.place(LinkDropTarget(kind: .folder)), .standard, "папка без имени — как «С Mac»")
        XCTAssertEqual(LinkFilesTransport.place(LinkDropTarget(kind: .desktop)), .desktop)
        XCTAssertEqual(LinkFilesTransport.place(.fallback), .standard)
        XCTAssertEqual(LinkFilesTransport.map(.target(LinkDropTarget(kind: .desktop))), .place(.desktop))
    }

    func testIncomingEventsMap() {
        let url = URL(fileURLWithPath: "/d/С ПК/a.txt")
        XCTAssertEqual(PCFilesCenter.map(.progress(batch: "b", name: "a.txt", bytes: 1, total: 2)),
                       .progress(batch: "b", name: "a.txt", bytes: 1, total: 2))
        XCTAssertEqual(PCFilesCenter.map(.fileDone(batch: "b", url: url)), .fileDone(batch: "b", url: url))
        XCTAssertEqual(PCFilesCenter.map(.finished(batch: "b", urls: [url])), .finished(batch: "b", urls: [url]))
        XCTAssertEqual(PCFilesCenter.map(.waiting(batch: "b")), .waiting(batch: "b"))
        XCTAssertEqual(PCFilesCenter.map(.failed(batch: "b", reason: "io")), .failed(batch: "b", reason: "io"))
    }

    /// Р2-8, настоящий транспорт приложения против двойника ПК: бросок с `drag` привязывает пакет к папке под курсором
    /// (`file-target` с `batch`, один раз), и файл уходит с тем же номером — ложится в «Отчёты», а не в «С Mac».
    /// Двойники `PCFileTransport` этого не ловили: `bind` приложения не был написан, и всё шло в «С Mac».
    func testRealTransportBindsDropToFolderUnderCursor() async throws {
        let core = LinkPCCore(key: LinkKey(), name: "Рабочий ПК", version: "1.6.0")
        core.caps = LinkPCCore.defaultCaps + [LinkWire.Cap.filesDrop]
        let twin = LinkTwinServer(core: core)
        try twin.start()
        let client = LinkClient(signer: LinkKey(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Тестовый Mac",
                                port: twin.port, retryDelays: [0.1, 0.2], pingInterval: 0.2, silenceTimeout: 1, handshakeTimeout: 2,
                                commandTimeout: 0.5, pairingNetwork: nil, log: { _ in })
        defer { client.stop(); twin.stop() }
        client.start()
        _ = core.openPairing(code: "777777")
        _ = await client.pair(host: "127.0.0.1", code: "777777")
        try await wait { client.canDropToCursor }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pc-files-glue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("март.xlsx")
        try Data("таблица".utf8).write(to: url)

        let transport = LinkFilesTransport(client: client)
        let transfer = PCFileTransfer(transport: transport)
        transfer.start([url], drag: "drag-1")
        try await wait { if case .done = transfer.phase { return true }; return false }
        XCTAssertEqual(core.targetRequests.count, 1, "привязка одна, до отправки")
        XCTAssertNotNil(core.targetRequests.first ?? nil, "file-target — с batch")
        XCTAssertEqual(transfer.place, .folder("Отчёты"))
        XCTAssertEqual(core.receivedFiles["март.xlsx"], Data("таблица".utf8))

        // Полка — без привязки, в «С Mac».
        transfer.start([url])
        try await wait { if case .done = transfer.phase { return true }; return false }
        XCTAssertEqual(core.targetRequests.count, 1)
        XCTAssertEqual(transfer.place, .standard)
    }

    private func wait(_ seconds: Double = 10, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { return XCTFail("не дождались") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
