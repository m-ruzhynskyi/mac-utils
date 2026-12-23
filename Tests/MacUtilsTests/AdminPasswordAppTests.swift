@testable import MacUtils
import Carbon.HIToolbox
import MUCore
import MURemoteConnections
import XCTest

private final class Node: AXNode {
    let role: String?, subrole: String? = nil, processID: Int32? = 70
    var label: String?
    init(_ role: String, _ label: String? = nil) { self.role = role; self.label = label }
    var children: [AXNode] { [] }
    var valueLength: Int? { nil }
    var isChecked: Bool? { nil }
    var defaultButton: AXNode? { nil }
    func isSame(as other: AXNode) -> Bool { self === other }
    func setSecretValue(_ secret: SecretBuffer) -> Bool { false }
    func clearValue() -> Bool { false }
    func focus() -> Bool { false }
    func press() -> Bool { false }
}

/// Выдуманный AnyDesk с одним окном сеанса: настоящие окна, процессы и клавиши не участвуют.
private final class FakeSystem: AXAccess, AppLauncher, SessionKeyboard {
    let window = Node("AXWindow", "123 456 789 - AnyDesk")
    var isTrusted = true
    var frontmostProcess: Int32? = 70
    var typed = ""
    var returns = 0
    var modifiersHeld = false
    var capsLockOn = false
    func windows(ofProcess pid: Int32) -> [AXNode] { [window] }
    func focusedElement(ofProcess pid: Int32) -> AXNode? { nil }
    func focusedWindow(ofProcess pid: Int32) -> AXNode? { window }
    func isInstalled(bundleID: String) -> Bool { true }
    func open(_ url: URL) -> Bool { false }
    func runningProcess(bundleID: String) -> Int32? { bundleID == RemoteProgram.anyDesk.bundleID ? 70 : nil }
    func bundleID(ofProcess pid: Int32) -> String? { pid == 70 ? RemoteProgram.anyDesk.bundleID : nil }
    func teamID(ofProcess pid: Int32) -> String? { RemoteProgram.anyDesk.teamID }
    func activate(process pid: Int32) { frontmostProcess = pid }
    func press(_ key: SessionKey, to pid: Int32) { typed.unicodeScalars.append(UnicodeScalar(UInt8(key.character))) }
    func pressReturn(to pid: Int32) { returns += 1 }
}

/// «Ввести пароль админа» в приложении: клавиша, выбор подключения, сообщения.
@MainActor
final class AdminPasswordAppTests: XCTestCase {
    private var suite = ""
    private var dir = URL(fileURLWithPath: "/")
    private var system = FakeSystem()
    private var huds: [RemoteHUDContent] = []
    private var picks: [(query: String, program: RemoteProgram, pick: (ConnectionRecord) -> Void)] = []

    override func setUp() async throws {
        suite = "mu-admin-\(UUID().uuidString)"
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        system = FakeSystem()
        huds = []
        picks = []
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    private func center(file: Bool = true) throws -> RemoteConnectionsCenter {
        let center = RemoteConnectionsCenter(defaults: UserDefaults(suiteName: suite)!)
        if file {
            let url = dir.appendingPathComponent("c.xml")
            try Data("""
                <connections><connection><name>Север</name><id>123456789</id><password>ad</password><accountPassword>Win-1</accountPassword></connection>
                <connection><name>Склад</name><id>987654321</id></connection></connections>
                """.utf8).write(to: url)
            center.setFile(url)
        }
        center.adminTyper = AdminPasswordTyper(ax: system, launcher: system, keyboard: system)
        center.showHUD = { [unowned self] in huds.append($0) }
        center.pickAdminRecord = { [unowned self] in picks.append(($0, $1, $2)) }
        return center
    }

    private func press(_ center: RemoteConnectionsCenter, _ record: ConnectionRecord? = nil) async {
        center.typeAdminPassword(for: record)
        await center.adminTask?.value
    }

    func testNamedSessionIsTypedWithoutQuestions() async throws {
        let center = try center()
        await press(center)
        XCTAssertEqual(system.typed, "Win-1")
        XCTAssertEqual(system.returns, 1)
        XCTAssertTrue(picks.isEmpty)
        XCTAssertEqual(huds.map(\.title), ["Пароль админа введён"])
        XCTAssertFalse("\(huds)".contains("Win-1"))
        center.setFile(nil)
    }

    /// Окно не названо: выбрать запись, затем подтвердить, видя её название и заголовок окна.
    func testUnnamedSessionAsksAndTypesOnlyAfterConfirmation() async throws {
        system.window.label = "Касса — AnyDesk"
        let center = try center()
        await press(center)
        XCTAssertEqual(picks.map(\.program), [.anyDesk])
        picks[0].pick(center.snapshot.records[0])
        await center.adminTask?.value
        XCTAssertEqual(system.typed, "", "до подтверждения — ничего")
        XCTAssertEqual(huds.map(\.title), ["Ввести пароль админа от «Север»?"])
        XCTAssertEqual(huds[0].detail?.contains("«Касса — AnyDesk»"), true)
        XCTAssertEqual(huds[0].actions, [.typeAdminPassword, .close])
        center.handle(.typeAdminPassword)
        await center.adminTask?.value
        XCTAssertEqual(system.typed, "Win-1")
        XCTAssertEqual(system.returns, 1)
        center.handle(.typeAdminPassword)
        await center.adminTask?.value
        XCTAssertEqual(system.returns, 1, "подтверждение — на один раз")
        center.setFile(nil)
    }

    /// Пока вопрос на экране, открыли другой сеанс.
    func testConfirmationIsForThatWindowOnly() async throws {
        system.window.label = "Касса — AnyDesk"
        let center = try center()
        await press(center)
        picks[0].pick(center.snapshot.records[0])
        await center.adminTask?.value
        system.window.label = "987 654 321 - AnyDesk"
        center.handle(.typeAdminPassword)
        await center.adminTask?.value
        XCTAssertEqual(huds.last?.title, "Ввод прерван")
        XCTAssertEqual(system.typed, "")
        center.setFile(nil)
    }

    func testMainWindowIsRefusedBeforeChoice() async throws {
        system.window.label = "AnyDesk"
        let center = try center()
        await press(center)
        XCTAssertEqual(huds.map(\.title), ["Впереди главное окно AnyDesk"])
        XCTAssertTrue(picks.isEmpty)
        XCTAssertEqual(system.typed, "")
        center.setFile(nil)
    }

    /// Выбор для TeamViewer видит и строки без программы, хотя по умолчанию они — AnyDesk; действие названо честно.
    func testPickListForTeamViewerAndItsActionTitle() async throws {
        let center = try center()
        await press(center)
        let model = RemoteListModel(center: center)
        model.filter = .program(.teamViewer)
        XCTAssertTrue(model.listing.isEmpty)
        XCTAssertEqual(model.primaryActionTitle, "Подключиться")
        model.pickProgram = .teamViewer
        model.onPick = { _ in }
        XCTAssertEqual(model.listing.rows.map(\.record.name), ["Север", "Склад"])
        XCTAssertEqual(model.primaryActionTitle, "Ввести пароль админа")
        center.setFile(nil)
    }

    /// Требование к подписи разбирается системой, чужой процесс его не проходит.
    func testSignatureRequirement() {
        for program in RemoteProgram.allCases {
            XCTAssertNotNil(WorkspaceLauncher.requirement(program), program.title)
            XCTAssertTrue(program.signatureRequirement.contains(program.bundleID))
            XCTAssertTrue(program.signatureRequirement.contains(program.teamID))
        }
        XCTAssertNil(WorkspaceLauncher().teamID(ofProcess: getpid()))
    }

    func testMissingPasswordUnknownIDAndNoFile() async throws {
        let center = try center()
        system.window.label = "987 654 321"
        await press(center)
        system.window.label = "555 666 777"
        await press(center)
        system.frontmostProcess = 1
        await press(center)
        center.setFile(nil)
        await press(center)
        XCTAssertEqual(huds.map(\.title), ["Пароля админа нет в файле", "Этого подключения нет в файле", "Нет открытого сеанса",
                                           "Файл подключений не выбран"])
        XCTAssertEqual(system.typed, "")
        XCTAssertEqual(system.returns, 0)
    }

    /// Кнопка у записи «Склад», а открыт «Север».
    func testRecordButtonRefusesOtherSession() async throws {
        let center = try center()
        await press(center, ConnectionRecord(sourceRow: 3, name: "Склад", id: "987654321", hasAccountPassword: true))
        XCTAssertEqual(huds.map(\.title), ["Открыт другой сеанс"])
        XCTAssertEqual(system.typed, "")
        center.setFile(nil)
    }

    func testPaletteInPickModeDoesNotConnect() async throws {
        let center = try center()
        await press(center) // список прочитан
        let model = RemoteListModel(center: center)
        var picked: [String] = []
        model.onPick = { picked.append($0.name) }
        model.query = "север"
        XCTAssertTrue(model.connectSelected())
        XCTAssertTrue(model.connectSelected(withPassword: false))
        XCTAssertEqual(picked, ["Север"])
        XCTAssertFalse(center.isConnecting)
        center.setFile(nil)
    }

    func testShortcutIsFreeAndSpelledOut() {
        let combo = HotKeyAction.adminPassword.defaultCombo
        XCTAssertNil(HotKeyConflicts.system(combo))
        XCTAssertEqual(HotKeyConflicts.duplicates(of: combo, excluding: .action(.adminPassword),
                                                  in: HotKeyRegistry.entries(defaults: UserDefaults(suiteName: suite)!, windowSnap: .current)), [])
        XCTAssertEqual(combo.spelled, "Control + Option + Command + U")
        XCTAssertEqual(LayoutHotKey(keyCode: kVK_ANSI_1, modifiers: controlKey | optionKey).spelled, "Control + Option + 1")
        XCTAssertEqual(AppAction(hotKey: .adminPassword), .adminPassword)
    }

    func testMenuItemOnlyWithFile() {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: RemotePref.filePath)
        defer { defaults.set(saved, forKey: RemotePref.filePath) }
        func titles() -> [String] {
            StatusMenu.entries.filter { $0.feature == "remote" }.flatMap { $0.make() }.map(\.title)
        }
        defaults.removeObject(forKey: RemotePref.filePath)
        XCTAssertEqual(titles(), ["Удалённые подключения"])
        defaults.set("/tmp/mu-no-such-file.xml", forKey: RemotePref.filePath)
        XCTAssertEqual(titles(), ["Удалённые подключения", "Ввести пароль админа"])
    }
}
