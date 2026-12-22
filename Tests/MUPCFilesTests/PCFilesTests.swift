import XCTest
import MUCore
@testable import MUPCFiles

/// MOON-4: сбор пакета (папки со структурой, без скрытых и ссылок), тексты прогресса, скорость, ход передачи
/// с поддельным транспортом. Сети и MU Link нет.
@MainActor
final class PCFilesTests: XCTestCase {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pc-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testCollectKeepsFolderStructureSkipsHiddenAndLinks() throws {
        let dir = try tempDir()
        let folder = dir.appendingPathComponent("Отчёты")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Март"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: folder.appendingPathComponent("итог.xlsx"))
        try Data("bb".utf8).write(to: folder.appendingPathComponent("Март/1.pdf"))
        try Data("x".utf8).write(to: folder.appendingPathComponent(".DS_Store"))
        let single = dir.appendingPathComponent("заметки.txt")
        try Data("ccc".utf8).write(to: single)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("ссылка"), withDestinationURL: single)
        let batch = PCFileBatch.collect([folder, single, dir.appendingPathComponent("ссылка"), dir.appendingPathComponent("нет")])
        XCTAssertEqual(batch.items.map(\.name), ["Отчёты/итог.xlsx", "Отчёты/Март/1.pdf", "заметки.txt"].sorted { a, b in
            a.hasPrefix("Отчёты") && !b.hasPrefix("Отчёты") ? true : (b.hasPrefix("Отчёты") && !a.hasPrefix("Отчёты") ? false : a.localizedStandardCompare(b) == .orderedAscending)
        })
        XCTAssertEqual(batch.total, 6)
        XCTAssertFalse(batch.needsConfirm)
        XCTAssertFalse(batch.items.contains { $0.name.contains(".DS_Store") }, "скрытые — нет")
        XCTAssertEqual(PCFileBatch.relativePath(of: folder.appendingPathComponent("Март/1.pdf"), in: folder), "Март/1.pdf")
    }

    func testTexts() {
        XCTAssertEqual([1, 2, 5, 11, 21, 22, 25, 112].map(PCFileText.files),
                       ["1 файл", "2 файла", "5 файлов", "11 файлов", "21 файл", "22 файла", "25 файлов", "112 файлов"])
        XCTAssertEqual(PCFileText.bytes(950), "950 Б")
        XCTAssertEqual(PCFileText.bytes(18_400_000), "18,4 МБ")
        XCTAssertEqual(PCFileText.bytes(3_420_000_000), "3,42 ГБ")
        XCTAssertEqual(PCFileText.bytes(2_000_000_000), "2 ГБ")
        XCTAssertEqual(PCFileText.speed(7_100_000), "7,1 МБ/с")
        XCTAssertEqual(PCFileText.remaining(1.6), "ещё 2 с")
        XCTAssertEqual(PCFileText.remaining(185), "ещё 3 мин")
        XCTAssertEqual(PCFileText.remaining(3900), "ещё 1 ч 5 мин")
        var speed = PCFileSpeed()
        speed.add(bytes: 0, at: 0)
        XCTAssertNil(speed.bytesPerSecond, "мало данных")
        speed.add(bytes: 5_000_000, at: 1)
        speed.add(bytes: 10_000_000, at: 2)
        XCTAssertEqual(speed.bytesPerSecond, 5_000_000)
        speed.add(bytes: 11_000_000, at: 8)
        XCTAssertEqual(speed.bytesPerSecond, nil, "окно 5 с: старые отсчёты ушли")
    }

    private final class FakeTransport: PCFileTransport {
        var canSend = true
        var sent: [[PCFileItem]] = []
        var batches: [String?] = []
        var cancelled = 0
        var onEvent: (@MainActor (PCFileEvent) -> Void)?
        func bind(batch: String, drag: String, onPlace: @escaping @MainActor (PCDropPlace?) -> Void) { onPlace(nil) }
        func send(_ items: [PCFileItem], batch: String?, onEvent: @escaping @MainActor (PCFileEvent) -> Void) -> Bool {
            sent.append(items); batches.append(batch); self.onEvent = onEvent; return true
        }
        func cancel() { cancelled += 1; onEvent?(.cancelled) }
    }

    func testTransferPhasesTextsAndBigBatchConfirm() throws {
        let dir = try tempDir()
        let a = dir.appendingPathComponent("a.bin"), b = dir.appendingPathComponent("b.bin")
        try Data(count: 9_200_000).write(to: a)
        try Data(count: 9_200_000).write(to: b)
        let transport = FakeTransport()
        var now: TimeInterval = 0
        let transfer = PCFileTransfer(transport: transport, clock: { now })
        transfer.start([a, b])
        XCTAssertEqual(transfer.phase, .preparing(name: "a.bin"))
        XCTAssertEqual(transfer.title, "На ПК: 2 файла · 18,4 МБ")
        XCTAssertEqual(transport.sent.first?.map(\.name), ["a.bin", "b.bin"])
        transport.onEvent?(.progress(bytes: 0, total: 18_400_000, index: 0))
        now = 1
        transport.onEvent?(.progress(bytes: 7_100_000, total: 18_400_000, index: 0))
        XCTAssertEqual(transfer.detail, "7,1 МБ/с · ещё 2 с · пропадёт свет — докачаем, когда ПК вернётся")
        XCTAssertEqual(transfer.fraction ?? 0, 7_100_000.0 / 18_400_000, accuracy: 0.0001)
        transport.onEvent?(.waiting)
        XCTAssertEqual(transfer.phase, .waiting(bytes: 7_100_000, total: 18_400_000))
        XCTAssertEqual(transfer.detail, "Нет связи с ПК — докачаем с места обрыва, когда он вернётся")
        transport.onEvent?(.done(names: ["a.bin", "b.bin"], skipped: []))
        XCTAssertEqual(transfer.title, "На ПК: 2 файла · 18,4 МБ — готово")
        XCTAssertFalse(transfer.isActive)
        transfer.dismiss()
        XCTAssertEqual(transfer.phase, .idle)

        // Больше 2 ГБ — спросить до начала (файл разреженный, места на диске не занимает).
        let big = dir.appendingPathComponent("big.iso")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 2_100_000_000)
        try handle.close()
        transfer.start([big])
        XCTAssertEqual(transfer.phase, .confirm(count: 1, total: 2_100_000_000))
        XCTAssertEqual(transport.sent.count, 1, "до «Отправить» ничего не уходит")
        transfer.cancel()
        XCTAssertEqual(transfer.phase, .idle)
        transfer.start([big])
        transfer.confirm()
        XCTAssertEqual(transport.sent.count, 2)
        transfer.cancel()
        XCTAssertEqual(transport.cancelled, 1)
        XCTAssertEqual(transfer.phase, .idle)

        // Бросили во время передачи — не молча.
        var said: [String] = []
        transfer.busy = { said.append($0) }
        transfer.start([a])
        transport.onEvent?(.progress(bytes: 0, total: 9_200_000, index: 0))
        transfer.start([b])
        XCTAssertEqual(said, ["Идёт передача — дождитесь или отмените"])
        XCTAssertEqual(transport.sent.count, 3, "второй пакет не ушёл")
        transfer.cancel()
        // Место кончилось на 2-м файле — 1 уже на ПК.
        transfer.start([a, b])
        transport.onEvent?(.progress(bytes: 9_200_000, total: 18_400_000, index: 1))
        transport.onEvent?(.failed("no-space"))
        XCTAssertEqual(transfer.title, "На ПК кончилось место: отправлено 1 файл из 2")
        transfer.dismiss()
        XCTAssertEqual(PCFileTransfer.reasonText("stopped"), "Передача остановлена — отправьте файлы ещё раз")

        // Отказ ПК — понятный текст.
        transfer.start([a])
        transport.onEvent?(.failed("no-space"))
        XCTAssertEqual(transfer.title, "На ПК мало места — ничего не отправлено")
        transfer.dismiss()
        transfer.start([a])
        PCAppName.update("Mac Utils Share") // старый ПК назвал себя так в hello.app
        defer { PCAppName.reset() }
        transport.onEvent?(.unsupported)
        XCTAssertEqual(transfer.title, "Mac Utils Share на ПК не принимает файлы — обновите его")
        transfer.dismiss()
        transfer.start([dir.appendingPathComponent("пусто")])
        if case .failed = transfer.phase {} else { XCTFail("нечего отправлять") }
    }
}
