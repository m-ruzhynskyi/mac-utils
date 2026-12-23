@testable import MacUtils
import MURemoteConnections
import XCTest

/// Выдуманная система: ни окон, ни программ, ни нажатий. AnyDesk «установлен», но окон не показывает.
private final class QuietSystem: AXAccess, AppLauncher, KeyboardSender {
    var isTrusted = true
    var opened: [String] = []
    var frontmostProcess: Int32? { 1 }
    func windows(ofProcess pid: Int32) -> [AXNode] { [] }
    func focusedElement(ofProcess pid: Int32) -> AXNode? { nil }
    func focusedWindow(ofProcess pid: Int32) -> AXNode? { nil }
    func isInstalled(bundleID: String) -> Bool { true }
    func open(_ url: URL) -> Bool { opened.append(url.absoluteString); return true }
    func runningProcess(bundleID: String) -> Int32? { nil }
    func bundleID(ofProcess pid: Int32) -> String? { nil }
    func teamID(ofProcess pid: Int32) -> String? { nil }
    func activate(process pid: Int32) {}
    func type(_ units: UnsafeBufferPointer<UInt16>, to pid: Int32) {}
    func pressReturn(to pid: Int32) {}
}

private final class FakeOpener: RemoteDialer {
    var installed = true
    var opens = true
    var opened: [URL] = []
    func appURL(bundleID: String) -> URL? { installed ? URL(fileURLWithPath: "/Fake/App.app") : nil }
    func open(_ url: URL, withApplicationAt app: URL, completion: @escaping @MainActor (Bool) -> Void) {
        opened.append(url)
        let ok = opens
        MainActor.assumeIsolated { completion(ok) }
    }
}

/// Находки проверки «Подключений» в слое приложения. Данные выдуманные, на экране ничего не появляется.
@MainActor
final class ConnAuditAppTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var dir: URL!
    private var center: RemoteConnectionsCenter!
    private var huds: [RemoteHUDContent] = []
    private var copied: [String] = []

    override func setUp() async throws {
        suite = "mu-rc-audit-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        center = RemoteConnectionsCenter(defaults: defaults)
        huds = []
        copied = []
        center.showHUD = { [unowned self] in huds.append($0) }
        center.writePlain = { [unowned self] in copied.append($0) }
    }

    override func tearDown() async throws {
        center.setFile(nil)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(8)
        while !done(), Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    private func load(_ xml: String, count: Int) async throws {
        let url = dir.appendingPathComponent("c.xml")
        try Data(xml.utf8).write(to: url)
        center.setFile(url)
        try await wait("файл прочитан") { center.state == .ready && center.snapshot.records.count == count }
    }

    private let three = """
        <connections>
          <connection><name>Альфа</name><id>111111111</id><password>p1</password></connection>
          <connection><name>Бета</name><id>222222222</id><password>p2</password></connection>
          <connection><name>Гамма</name><id>333333333</id><password>p3</password></connection>
        </connections>

        """

    // MARK: Выбор в списке

    /// ⌘F добавляет запись в «Избранное» над списком: ↩ после этого — к тому же компьютеру, а не к соседнему.
    func testSelectionStaysOnSameComputerWhenFavoriteToggled() async throws {
        try await load(three, count: 3)
        let model = RemoteListModel(center: center)
        let name = { model.selectedRow(in: model.listing)?.record.name }
        model.move(1)
        model.move(1)
        XCTAssertEqual(name(), "Гамма")
        model.toggleFavoriteSelected()
        XCTAssertEqual(name(), "Гамма", "звезду поставили")
        model.toggleFavoriteSelected()
        XCTAssertEqual(name(), "Гамма", "звезду сняли")
        model.move(-1)
        XCTAssertEqual(name(), "Бета", "стрелка — от выбранной строки")
        model.query = "альфа"
        XCTAssertEqual(name(), "Альфа", "новый запрос — первая строка")
    }

    func testSelectionSurvivesFileReload() async throws {
        try await load(three, count: 3)
        let model = RemoteListModel(center: center)
        model.move(1)
        XCTAssertEqual(model.selectedRow(in: model.listing)?.record.name, "Бета")
        try await load(three.replacingOccurrences(of: "<connections>", with:
            "<connections>\n  <connection><name>Новая</name><id>444444444</id></connection>"), count: 4)
        XCTAssertEqual(model.selectedRow(in: model.listing)?.record.name, "Бета")
    }

    /// ↩ в палитре на записи VPN: палитра закрывается и отдаёт подробности — раньше не происходило ничего.
    func testPaletteOpensDetailsForVPN() async throws {
        try await load("<connections><connection><name>Только VPN</name><app>VPN</app></connection></connections>", count: 1)
        let model = RemoteListModel(center: center)
        var log: [String] = []
        model.beforeConnect = { log.append("закрыта") }
        model.openDetails = { log.append($0.name) }
        XCTAssertTrue(model.connectSelected())
        XCTAssertEqual(log, ["закрыта", "Только VPN"])
        model.openDetails = nil
        model.connectSelected()
        XCTAssertEqual(center.detailsRecord?.name, "Только VPN", "вкладка показывает у себя")
    }

    /// Выбор записи для пароля админа: ни подключения, ни подробностей — только сам выбор.
    func testPickModeNeverConnectsOrOpensDetails() async throws {
        try await load("<connections><connection><name>Только VPN</name><app>VPN</app></connection></connections>", count: 1)
        let model = RemoteListModel(center: center)
        var log: [String] = []
        model.beforeConnect = { log.append("закрыта") }
        model.openDetails = { log.append("подробности " + $0.name) }
        model.onPick = { log.append("выбрана " + $0.name) }
        model.connectSelected()
        XCTAssertEqual(log, ["выбрана Только VPN"])
        XCTAssertFalse(center.isConnecting)
    }

    // MARK: Подключение сразу после другого

    /// Второе подключение начали, не дождавшись первого: сообщение второго не пропадает, «Отмена» — без лишнего итога.
    func testSecondConnectionIsNotDisturbedByCancelledFirst() async throws {
        try await load(three, count: 3)
        let system = QuietSystem()
        center.connector = RemoteConnector(ax: system, launcher: system, keyboard: system)
        var shown: [String?] = []
        center.showProgress = { content, _, _ in shown.append(content?.detail) }
        center.connect(center.snapshot.records[0])
        try await wait("первое открыто") { system.opened == ["anydesk:111111111"] && shown.count >= 2 }
        shown = []
        center.connect(center.snapshot.records[1])
        try await wait("второе открыто") { system.opened == ["anydesk:111111111", "anydesk:222222222"] && shown.count >= 2 }
        XCTAssertFalse(shown.contains(nil), "отменённое первое не убирает сообщение второго")
        XCTAssertEqual(shown.first, "Бета · 222 222 222")
        XCTAssertTrue(center.isConnecting)
        shown = []
        let second = center.connection
        center.handle(.cancel)
        XCTAssertFalse(center.isConnecting)
        await second?.value
        XCTAssertEqual(shown, [nil], "только убрать сообщение")
        XCTAssertEqual(center.recents, [], "отменённые — не «Недавние»")
    }

    // MARK: Windows App

    func testRDPFailureIsSaidHonestly() {
        let record = ConnectionRecord(sourceRow: 2, name: "Терминал", id: "10.0.0.5", method: .rdp)
        let opener = FakeOpener()
        center.dialer = opener
        center.openRDP(record)
        XCTAssertEqual(huds.map(\.title), ["Открываю Windows App…"])
        XCTAssertEqual(center.recents, ["10.0.0.5"])
        XCTAssertEqual(copied, [])

        opener.opens = false
        huds = []
        center.openRDP(record)
        XCTAssertEqual(huds.last?.title, "Windows App не открылся — адрес скопирован")
        XCTAssertEqual(copied, ["10.0.0.5"])

        opener.installed = false
        center.openRDP(record)
        XCTAssertEqual(huds.last?.title, "Windows App не установлен — адрес скопирован")
        for url in opener.opened { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    func testOldRDPFilesAreRemoved() throws {
        let fm = FileManager.default
        for name in ["mu-rdp-old", "other"] {
            try fm.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        RemoteConnectionsCenter.removeOldRDPFiles(in: dir)
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("mu-rdp-old").path), "свежий ещё читает Windows App")
        RemoteConnectionsCenter.removeOldRDPFiles(in: dir, now: Date().addingTimeInterval(61))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("mu-rdp-old").path))
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("other").path), "чужое не трогаем")
    }

    // MARK: Правка

    func testFavoriteFollowsEditedIDAndPasswordSpaces() async throws {
        try await load(three, count: 3)
        let beta = center.snapshot.records[1]
        center.toggleFavorite(beta)
        var draft = ConnectionDraft(beta)
        draft.id = "555 555 555"
        XCTAssertNil(draft.withPassword("  ", remove: false).password, "одни пробелы — не меняли")
        XCTAssertEqual(draft.withPassword("x", remove: true).password, "")
        try center.save(draft.withPassword(" Новый-1 \n", remove: false), replacing: beta)
        try await wait("перечитан") { center.snapshot.records.contains { $0.id == "555555555" } }
        let saved = try XCTUnwrap(center.snapshot.records.first { $0.name == "Бета" })
        XCTAssertTrue(center.isFavorite(saved))
        XCTAssertNil(saved.program, "программу не выбирали — в файл не дописана")
        let secret = await center.readSecret(.password, of: saved)
        XCTAssertEqual(secret?.withBytes { String(decoding: $0, as: UTF8.self) }, "Новый-1")
        secret?.wipe()
    }

    func testEditSaysFileWasNotRead() async throws {
        try await load(three, count: 3)
        let record = center.snapshot.records[0]
        try FileManager.default.removeItem(at: dir.appendingPathComponent("c.xml"))
        XCTAssertThrowsError(try center.save(ConnectionDraft(record), replacing: record)) {
            XCTAssertEqual($0 as? XMLEditError, .readFailed)
        }
        XCTAssertEqual(RemoteEditSheet.message(.readFailed), "Не удалось прочитать файл")
    }

    func testCloudFileIsExplained() {
        let record = ConnectionRecord(sourceRow: 2, name: "Альфа", id: "111111111")
        let hud = RemoteHUDContent.make(.finished(.failed(.fileUnavailable(.cloud))), program: .anyDesk, record: record)
        XCTAssertEqual(hud.detail, "Файл ещё скачивается")
    }

    /// Запись удалили из файла, пока карточка открыта: так и сказать, а не «проверьте, что файл на месте».
    func testCopyingSecretOfRemovedRecordExplainsIt() async throws {
        try await load(three, count: 3)
        let gone = ConnectionRecord(sourceRow: 9, name: "Дельта", id: "999999999", hasPassword: true)
        let ok = await center.copySecretValue(.password, of: gone)
        XCTAssertFalse(ok)
        XCTAssertEqual(huds.map(\.title), ["Записи больше нет в файле"])
    }
}
