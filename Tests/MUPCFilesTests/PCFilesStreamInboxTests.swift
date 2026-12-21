import XCTest
import MUCore
@testable import MUPCFiles

/// pc-files: бросок в окно MU Stream (контракт plan.md §6), строка над стримом, приём ПК → Mac (§7.3) и настройки.
@MainActor
final class PCFilesStreamInboxTests: XCTestCase {
    // MARK: - Бросок в окно MU Stream

    func testDropDecision() {
        let paths = ["/Users/u/Desktop/Отчёт.xlsx", "/Users/u/Desktop/Фото"]
        XCTAssertEqual(PCStreamDrop.decide(session: 7, current: 7, paths: paths, pointInside: true, truncated: false, drag: "d1", blocker: nil),
                       .send(paths.map { URL(fileURLWithPath: $0) }, drag: "d1"))
        // Бросили на чёрную полосу — без папки под курсором («С Mac»).
        XCTAssertEqual(PCStreamDrop.decide(session: 7, current: 7, paths: paths, pointInside: false, truncated: false, drag: "d1", blocker: nil),
                       .send(paths.map { URL(fileURLWithPath: $0) }, drag: nil))
        // Чужой или прошлый сеанс, событие без номера — мимо.
        XCTAssertEqual(PCStreamDrop.decide(session: 6, current: 7, paths: paths, pointInside: true, truncated: false, drag: "d1", blocker: nil), .ignore)
        XCTAssertEqual(PCStreamDrop.decide(session: nil, current: 7, paths: paths, pointInside: true, truncated: false, drag: "d1", blocker: nil), .ignore)
        XCTAssertEqual(PCStreamDrop.decide(session: 7, current: nil, paths: paths, pointInside: true, truncated: false, drag: "d1", blocker: nil), .ignore)
        // Не влезло в строку — ничего не шлём, просим папкой.
        XCTAssertEqual(PCStreamDrop.decide(session: 7, current: 7, paths: paths, pointInside: true, truncated: true, drag: "d1", blocker: nil),
                       .refuse("Слишком много файлов за раз — перетащите их папкой"))
        // Относительные пути не принимаем; пусто — мимо.
        XCTAssertEqual(PCStreamDrop.decide(session: 7, current: 7, paths: ["a.txt"], pointInside: true, truncated: false, drag: "d1", blocker: nil), .ignore)
        XCTAssertEqual(PCStreamDrop.decide(session: 7, current: 7, paths: paths, pointInside: true, truncated: false, drag: "d1", blocker: .busy),
                       .refuse("Идёт передача — дождитесь или отмените"))
    }

    func testHintTexts() {
        PCAppName.reset()
        let first = PCStreamDrop.hint(count: 3, pcName: "Рабочий ПК", place: nil, blocker: nil)
        XCTAssertTrue(first.on)
        XCTAssertEqual(first.text, "Отпустите: 3 файла на «Рабочий ПК»")
        XCTAssertEqual(PCStreamDrop.hint(count: 3, pcName: "Рабочий ПК", place: .folder("Отчёты"), blocker: nil).text,
                       "Отпустите: 3 файла в «Отчёты» на «Рабочий ПК»")
        XCTAssertEqual(PCStreamDrop.hint(count: 1, pcName: "Рабочий ПК", place: .desktop, blocker: nil).text,
                       "Отпустите: 1 файл на рабочий стол на «Рабочий ПК»")
        let off = PCStreamDrop.hint(count: 1, pcName: "Рабочий ПК", place: nil, blocker: .noLink)
        XCTAssertFalse(off.on)
        XCTAssertEqual(off.text, "Файлы сейчас недоступны: нет связи с MU Station")
        XCTAssertEqual(PCDropPlace.standard.phrase, "в «С Mac»")
    }

    // MARK: - Строка над стримом

    private final class FakeTransport: PCFileTransport {
        var canSend = true
        /// Пакеты по порядку: номер привязанного к папке под курсором или nil (в «С Mac»).
        var sends: [String?] = []
        var binds: [(batch: String, drag: String)] = []
        var onPlace: (@MainActor (PCDropPlace?) -> Void)?
        var onEvent: (@MainActor (PCFileEvent) -> Void)?
        func send(_ items: [PCFileItem], drag: String?, onEvent: @escaping @MainActor (PCFileEvent) -> Void) -> Bool {
            XCTAssertNil(drag, "папку под курсором привязывает bind, а не send")
            self.sends.append(nil); self.onEvent = onEvent; return true
        }
        func send(_ items: [PCFileItem], batch: String, onEvent: @escaping @MainActor (PCFileEvent) -> Void) -> Bool {
            self.sends.append(batch); self.onEvent = onEvent; return true
        }
        func bind(batch: String, drag: String, onPlace: @escaping @MainActor (PCDropPlace?) -> Void) {
            binds.append((batch, drag)); self.onPlace = onPlace
        }
        func cancel() { onEvent?(.cancelled) }
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pc-files-in-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testStreamLineAndPlace() throws {
        let dir = try tempDir()
        let a = dir.appendingPathComponent("Отчёт.xlsx"), b = dir.appendingPathComponent("Фото.zip")
        try Data(count: 1_000_000).write(to: a)
        try Data(count: 3_000_000).write(to: b)
        let transport = FakeTransport()
        var now: TimeInterval = 0
        let transfer = PCFileTransfer(transport: transport, clock: { now })
        XCTAssertNil(transfer.streamLine)
        transfer.start([a, b], drag: "d1")
        XCTAssertEqual(transport.binds.map(\.drag), ["d1"])
        XCTAssertEqual(transport.sends, [transport.binds.first?.batch], "тот же пакет, что привязан")
        XCTAssertEqual(transfer.streamLine?.cancellable, true)
        transport.onEvent?(.place(.folder("Отчёты")))
        XCTAssertEqual(transfer.place, .folder("Отчёты"))
        transport.onEvent?(.progress(bytes: 0, total: 4_000_000, index: 0))
        now = 1
        transport.onEvent?(.progress(bytes: 2_000_000, total: 4_000_000, index: 1))
        let line = try XCTUnwrap(transfer.streamLine)
        XCTAssertEqual(line.text, "Фото.zip → «Отчёты» · 2 из 2 · 2 МБ/с · ещё 1 с")
        XCTAssertEqual(line.fraction ?? 0, 0.5, accuracy: 0.001)
        transport.onEvent?(.waiting)
        XCTAssertEqual(transfer.streamLine, PCFileStreamLine(text: "Жду ПК — докачаю с места обрыва", fraction: nil, cancellable: true))
        transport.onEvent?(.done(names: ["Отчёт.xlsx", "Фото.zip"], skipped: []))
        XCTAssertEqual(transfer.streamLine, PCFileStreamLine(text: "Готово: 2 файла в «Отчёты»", fraction: 1, cancellable: false))
        XCTAssertEqual(transfer.detail, "На ПК в «Отчёты»")
        transfer.dismiss()
        XCTAssertNil(transfer.streamLine)
        // Обычный бросок (полка) — без папки под курсором; место по старинке.
        transfer.start([a])
        XCTAssertEqual(transport.sends.last, .some(nil))
        XCTAssertEqual(transport.binds.count, 1, "полка ничего не привязывает")
        XCTAssertNil(transfer.place, "место прошлого пакета не переходит в новый")
        transport.onEvent?(.done(names: ["Отчёт.xlsx"], skipped: []))
        XCTAssertEqual(transfer.detail, "В «Рабочий стол\\С Mac»")
    }

    /// Н1 / Р2-8: пакет привязывается к папке под курсором сразу после броска — до вопроса «больше 2 ГБ»; ответ, пришедший
    /// после «Отправить», всё равно даёт место; поздний ответ прошлого пакета новый не трогает.
    func testBindBeforeConfirmAndLateAnswer() throws {
        let dir = try tempDir()
        let big = dir.appendingPathComponent("big.iso")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 2_100_000_000)
        try handle.close()
        let transport = FakeTransport()
        let transfer = PCFileTransfer(transport: transport)
        transfer.start([big], drag: "d1")
        XCTAssertEqual(transfer.phase, .confirm(count: 1, total: 2_100_000_000))
        XCTAssertEqual(transport.binds.map(\.drag), ["d1"], "привязка — до вопроса")
        XCTAssertTrue(transport.sends.isEmpty)
        // Человек думает дольше 5 с — папка уже привязана; ответ ПК приходит когда угодно.
        transfer.confirm()
        XCTAssertEqual(transport.sends, [transport.binds[0].batch])
        transport.onPlace?(.folder("Отчёты"))
        XCTAssertEqual(transfer.place, .folder("Отчёты"))
        transport.onEvent?(.done(names: ["big.iso"], skipped: []))
        // Прошлый ответ, пришедший во время нового пакета, — мимо.
        let late = transport.onPlace
        transfer.start([big])
        transfer.confirm()
        late?(.folder("Чужое"))
        XCTAssertNil(transfer.place)
    }

    // MARK: - Приём ПК → Mac

    func testInboxNoticesAndPhases() throws {
        let inbox = PCFileInbox(size: { $0.lastPathComponent == "Смета-v3.pdf" ? 2_600_000 : 140_000 })
        inbox.pcName = { "Рабочий ПК" }
        var notices: [PCInboxNotice] = []
        inbox.notify = { notices.append($0) }
        inbox.handle(.progress(batch: "b", name: "Смета-v3.pdf", bytes: 100, total: 2_740_000))
        XCTAssertEqual(inbox.phase, .receiving(name: "Смета-v3.pdf", bytes: 100, total: 2_740_000))
        inbox.handle(.waiting(batch: "b"))
        XCTAssertEqual(inbox.phase, .waiting)
        let urls = [URL(fileURLWithPath: "/d/С ПК/Смета-v3.pdf"), URL(fileURLWithPath: "/d/С ПК/График.xlsx")]
        inbox.handle(.finished(batch: "b", urls: urls))
        XCTAssertEqual(inbox.phase, .idle)
        XCTAssertEqual(notices, [PCInboxNotice(title: "Получено с «Рабочий ПК»", body: "Смета-v3.pdf и ещё 1 файл · 2,7 МБ", reveal: urls)])
        // Отмена на ПК — молча; иные отказы — с причиной и без кнопки Finder.
        inbox.handle(.failed(batch: "c", reason: "cancelled"))
        XCTAssertEqual(notices.count, 1)
        inbox.handle(.failed(batch: "d", reason: "no-space"))
        XCTAssertEqual(notices.last, PCInboxNotice(title: "Файлы с «Рабочий ПК» не получены", body: "На Mac мало места", reveal: []))
        XCTAssertEqual(PCFileInbox.received([URL(fileURLWithPath: "/x/a.txt")], from: "ПК", size: { _ in 950 }).body, "a.txt · 950 Б")

        // Строка приёма с «Отменить» (ревью 1, В5); отмена здесь и выключенный приём — без уведомления.
        var cancels = 0
        inbox.onCancel = { cancels += 1 }
        inbox.cancel()
        XCTAssertEqual(cancels, 0, "ничего не идёт — нечего отменять")
        XCTAssertNil(inbox.line)
        inbox.handle(.progress(batch: "e", name: "Смета-v3.pdf", bytes: 1_370_000, total: 2_740_000))
        XCTAssertEqual(inbox.line, PCFileStreamLine(text: "Смета-v3.pdf с «Рабочий ПК» · 50 %", fraction: 0.5, cancellable: true))
        inbox.cancel()
        XCTAssertEqual(cancels, 1)
        inbox.handle(.waiting(batch: "e"))
        XCTAssertEqual(inbox.line?.text, "Жду «Рабочий ПК» — докачаю с места обрыва")
        let before = notices.count
        inbox.handle(.failed(batch: "e", reason: "cancelled"))
        inbox.handle(.failed(batch: "f", reason: "disabled"))
        XCTAssertEqual(notices.count, before)
        XCTAssertNil(inbox.line)
    }

    func testReceiveFolderDefaultsOnceAndTitles() throws {
        let suite = "pc-files-in-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { d.removePersistentDomain(forName: suite) }
        let downloads = URL(fileURLWithPath: "/Users/u/Downloads", isDirectory: true)
        XCTAssertTrue(PCFilesPrefs.receives(in: d))
        XCTAssertTrue(PCFilesPrefs.guardsStream(in: d))
        let url = try XCTUnwrap(PCFilesPrefs.receiveFolderURL(in: d, downloads: downloads))
        XCTAssertEqual(url.path, "/Users/u/Downloads/С ПК")
        XCTAssertEqual(d.string(forKey: PCFilesPrefs.receiveFolder), "/Users/u/Downloads/С ПК", "путь запомнен — смена языка папку не меняет")
        XCTAssertEqual(PCFilesPrefs.folderTitle(url, downloads: downloads), "Загрузки › С ПК")
        d.set("/Volumes/Work/Inbox", forKey: PCFilesPrefs.receiveFolder)
        XCTAssertEqual(PCFilesPrefs.receiveFolderURL(in: d, downloads: downloads)?.path, "/Volumes/Work/Inbox")
        XCTAssertEqual(PCFilesPrefs.folderTitle(URL(fileURLWithPath: "/Volumes/Work/Inbox"), downloads: downloads), "Inbox")
    }
}
