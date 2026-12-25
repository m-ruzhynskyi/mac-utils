@testable import MURemoteConnections
import XCTest

/// Нажатия в «сеанс»: ничего не отправляет, только записывает.
private final class FakeSessionKeyboard: SessionKeyboard {
    var modifiersHeld = false
    var capsLockOn = false
    var typed: [SessionKey] = []
    var pids: Set<Int32> = []
    var returns: [Int32] = []
    var afterKey: ((Int) -> Void)?
    var text: String { String(decoding: typed.map(\.character), as: UTF16.self) }

    func press(_ key: SessionKey, to pid: Int32) {
        typed.append(key)
        pids.insert(pid)
        afterKey?(typed.count)
    }

    func pressReturn(to pid: Int32) { returns.append(pid) }
}

/// «Ввести пароль админа»: пароль уходит только в окно своего подключения. Все данные выдуманы.
@MainActor
final class AdminPasswordTests: XCTestCase {
    private let password = "Qw7-!z X~"
    private let pid: Int32 = 70
    private var ax = FakeAX()
    private var launcher = FakeLauncher()
    private var keyboard = FakeSessionKeyboard()
    private var clock = FakeClock()
    private var logger = RecordingLogger()
    private var screen = FakeNode("AXGroup")
    private var window = FakeNode("AXWindow")
    private var secrets: [SecretBuffer] = []
    private var lookups = 0

    private let north = ConnectionRecord(sourceRow: 2, name: "Лаборатория Север", id: "123456789", hasAccountPassword: true)
    private let south = ConnectionRecord(sourceRow: 3, name: "Склад", id: "987654321", program: .anyDesk, hasAccountPassword: true)

    override func setUp() async throws {
        ax = FakeAX(); launcher = FakeLauncher(); keyboard = FakeSessionKeyboard(); clock = FakeClock(); logger = RecordingLogger()
        secrets = []; lookups = 0
        launcher.launch(.anyDesk, pid: pid)
        launcher.frontmostProcess = pid
        show("123 456 789 - AnyDesk")
    }

    /// Окно сеанса впереди, фокус — на удалённом экране.
    private func show(_ title: String, subrole: String = "AXStandardWindow") {
        screen = FakeNode("AXGroup")
        window = FakeNode("AXWindow", subrole: subrole, label: title, children: [screen])
        ax.show(window, pid: pid)
        ax.focusedWindows[pid] = window
        ax.focused[pid] = screen
    }

    private func typer() -> AdminPasswordTyper {
        AdminPasswordTyper(ax: ax, launcher: launcher, keyboard: keyboard, clock: clock, logger: logger)
    }

    private func found(_ text: String) -> PasswordLookup {
        lookups += 1
        let secret = SecretBuffer(text.utf8)
        secrets.append(secret)
        return .found(secret)
    }

    private func type(_ record: ConnectionRecord? = nil, _ text: String? = nil, confirmed: Bool = false) async -> AdminPasswordFailure? {
        let typer = typer()
        switch typer.frontSession() {
        case .failure(let error): return error.failure
        case .success(let session): return await typer.type(into: session, record: record ?? north, among: [north, south], confirmed: confirmed) { self.found(text ?? self.password) }
        }
    }

    private func assertNothingTyped(_ message: String = "", line: UInt = #line) {
        XCTAssertTrue(keyboard.typed.isEmpty, message, line: line)
        XCTAssertTrue(keyboard.returns.isEmpty, message, line: line)
        XCTAssertTrue(secrets.allSatisfy(\.isEmpty), "секрет затёрт", line: line)
    }

    // MARK: Ввод

    func testTypesPasswordThenReturnIntoTheSessionProcess() async {
        let failure = await type()
        XCTAssertNil(failure)
        XCTAssertEqual(keyboard.text, password)
        XCTAssertEqual(keyboard.pids, [pid])
        XCTAssertEqual(keyboard.returns, [pid])
        XCTAssertEqual(lookups, 1)
        XCTAssertTrue(secrets.allSatisfy(\.isEmpty), "секрет затёрт")
    }

    func testKeysMatchEnglishLayout() {
        XCTAssertEqual(SessionKey(UInt8(ascii: "a"))?.code, 0)
        XCTAssertEqual(SessionKey(UInt8(ascii: "A"))?.shift, true)
        XCTAssertEqual(SessionKey(UInt8(ascii: "A"))?.code, 0)
        XCTAssertEqual(SessionKey(UInt8(ascii: "!"))?.code, SessionKey(UInt8(ascii: "1"))?.code)
        XCTAssertEqual(SessionKey(UInt8(ascii: "?"))?.code, 44)
        XCTAssertEqual(SessionKey(UInt8(ascii: "~"))?.code, 50)
        XCTAssertEqual(SessionKey(UInt8(ascii: " "))?.code, 49)
        for byte in UInt8(32)...126 { XCTAssertEqual(SessionKey(byte)?.character, UInt16(byte), "\(byte)") }
        for byte in [UInt8(9), 10, 13, 127, 200] { XCTAssertNil(SessionKey(byte)) }
        let keys = (UInt8(32)...126).compactMap { SessionKey($0) }
        XCTAssertEqual(Set(keys.map { "\($0.code)\($0.shift)" }).count, 95, "у каждого символа своя клавиша")
    }

    func testForeignCharactersAreRefusedBeforeFirstKey() async {
        let failure = await type(nil, "Qw7секрет")
        XCTAssertEqual(failure, .unsupportedCharacters)
        assertNothingTyped()
    }

    // MARK: Куда

    func testOtherProgramInFrontMeansNoSession() async {
        launcher.frontmostProcess = 1
        let failure = await type()
        XCTAssertEqual(failure, .noSession)
        XCTAssertEqual(lookups, 0, "пароль даже не читался")
        assertNothingTyped()
    }

    func testForgedSignatureIsRefused() async {
        for team in ["EVILTEAM00", nil] {
            launcher.teams[pid] = team
            let failure = await type()
            XCTAssertEqual(failure, .untrustedProgram(.anyDesk))
        }
        XCTAssertEqual(lookups, 0)
        assertNothingTyped()
    }

    func testNoAccessibility() async {
        ax.isTrusted = false
        let failure = await type()
        XCTAssertEqual(failure, .noAccessibility)
        assertNothingTyped()
    }

    /// Чат, адресная строка и окно пароля самой программы — не удалённый экран.
    func testLocalFieldsAndDialogsAreRefused() async {
        for (role, subrole) in [("AXTextField", nil), ("AXTextArea", nil), ("AXTextField", "AXSecureTextField")] as [(String, String?)] {
            ax.focused[pid] = FakeNode(role, subrole: subrole, pid: pid)
            let failure = await type()
            XCTAssertEqual(failure, .notRemoteScreen(.anyDesk), role)
        }
        show("123 456 789", subrole: "AXDialog")
        let failure = await type()
        XCTAssertEqual(failure, .notRemoteScreen(.anyDesk))
        assertNothingTyped()
    }

    func testRecordOfAnotherSessionOrMethodIsRefused() async {
        let other = await type(south)
        XCTAssertEqual(other, .otherSession)
        let tv = await type(ConnectionRecord(sourceRow: 4, name: "Касса", id: "123456789", program: .teamViewer))
        XCTAssertEqual(tv, .otherSession)
        let rdp = await type(ConnectionRecord(sourceRow: 5, name: "RDP", id: "host", method: .rdp))
        XCTAssertEqual(rdp, .otherSession)
        XCTAssertEqual(lookups, 0)
        assertNothingTyped()
    }

    private let office = ConnectionRecord(sourceRow: 6, name: "Офис", id: "office@ad", hasAccountPassword: true)

    /// Точного ID или алиаса в заголовке нет — без подтверждения ничего не вводится, пароль даже не читается.
    func testUncertainTitleNeedsConfirmation() async {
        for (title, record) in [("Касса — AnyDesk", north), ("1 123 456 789", north), ("office@ad", north),
                                ("Касса — AnyDesk", office), ("555 666 777 - AnyDesk", office),
                                ("123 456 789 (555 666 777)", north)] {
            show(title)
            let asked = await type(record)
            XCTAssertEqual(asked, .needsConfirmation, title)
            XCTAssertTrue(keyboard.typed.isEmpty, title)
            XCTAssertEqual(lookups, 0, title)
        }
        assertNothingTyped()
        show("Касса — AnyDesk")
        let confirmed = await type(north, confirmed: true)
        XCTAssertNil(confirmed)
        XCTAssertEqual(keyboard.text, password)
    }

    /// Заголовок называет другое подключение — отказ, даже если человек подтвердил.
    func testTitleOfAnotherConnectionIsRefusedEvenConfirmed() async {
        for (title, record) in [("987 654 321 - AnyDesk", north), ("987-654-321", north), ("555 666 777", north),
                                ("backoffice@ad", office), ("987 654 321 - AnyDesk", office)] {
            show(title)
            let failure = await type(record, confirmed: true)
            XCTAssertEqual(failure, .otherSession, title)
        }
        XCTAssertEqual(lookups, 0)
        assertNothingTyped()
    }

    func testExactAliasIsTypedWithoutQuestions() async {
        show("office@ad - AnyDesk")
        let failure = await type(office)
        XCTAssertNil(failure)
        XCTAssertEqual(keyboard.text, password)
    }

    /// Главное окно: только название программы, поле адреса без ID в заголовке или известное поле ID.
    func testMainWindowIsRefused() async {
        for title in ["AnyDesk", "", "AnyDesk 9.8.0"] {
            show(title)
            let failure = await type(confirmed: true)
            XCTAssertEqual(failure, .mainWindow(.anyDesk), title)
        }
        show("Новое подключение")
        window.kids.append(FakeNode("AXTextField", pid: pid))
        let address = await type(confirmed: true)
        XCTAssertEqual(address, .mainWindow(.anyDesk))

        launcher.launch(.teamViewer, pid: 71)
        launcher.frontmostProcess = 71
        let field = FakeNode("AXTextField", pid: 71)
        field.placeholder = "Partner ID"
        let body = FakeNode("AXGroup", pid: 71)
        let main = FakeNode("AXWindow", label: "TeamViewer 123 456 789", pid: 71, children: [body, field])
        ax.show(main, pid: 71)
        ax.focusedWindows[71] = main
        ax.focused[71] = body
        let teamViewer = await type(confirmed: true)
        XCTAssertEqual(teamViewer, .mainWindow(.teamViewer), "ID в заголовке главного окна — не сеанс")
        XCTAssertEqual(lookups, 0)
        assertNothingTyped()
    }

    /// Чат открыт, а где курсор, программа не говорит — он может быть в чате.
    func testUnknownFocusWithOwnFieldIsRefused() async {
        window.kids.append(FakeNode("AXTextArea", pid: pid))
        let onScreen = await type()
        XCTAssertNil(onScreen, "фокус на удалённом экране — можно")
        keyboard.typed = []
        keyboard.returns = []
        ax.focused[pid] = nil
        let unknown = await type()
        XCTAssertEqual(unknown, .notRemoteScreen(.anyDesk))
        assertNothingTyped()
    }

    /// Окно пароля появилось внутри того же окна, пока читался файл.
    func testFieldAppearedWhileFileIsRead() async {
        let typer = typer()
        guard case .success(let session) = typer.frontSession() else { return XCTFail("нет сеанса") }
        let failure = await typer.type(into: session, record: north, among: [north]) {
            self.window.kids.append(FakeNode("AXTextField", subrole: "AXSecureTextField", pid: self.pid))
            return self.found(self.password)
        }
        XCTAssertEqual(failure, .notRemoteScreen(.anyDesk))
        assertNothingTyped()
    }

    // MARK: Прерывание

    func testAnyFocusChangeStopsBeforeReturn() async {
        let changes: [(String, () -> Void)] = [
            ("другая программа", { self.launcher.frontmostProcess = 1 }),
            ("другое окно", { self.ax.focusedWindows[self.pid] = FakeNode("AXWindow", label: "123 456 789 - AnyDesk", pid: self.pid) }),
            ("другая вкладка", { self.window.label = "987 654 321 - AnyDesk" }),
            ("чат", { self.ax.focused[self.pid] = FakeNode("AXTextField", pid: self.pid) }),
            ("фокус пропал", { self.ax.focused[self.pid] = nil }),
            ("человек нажал ⌘", { self.keyboard.modifiersHeld = true }),
        ]
        for (name, change) in changes {
            try? await setUp()
            keyboard.afterKey = { if $0 == 3 { change() } }
            let failure = await type()
            XCTAssertEqual(failure, .interrupted(partial: true), name)
            XCTAssertEqual(keyboard.typed.count, 3, name)
            XCTAssertTrue(keyboard.returns.isEmpty, name)
            XCTAssertTrue(secrets.allSatisfy(\.isEmpty), name)
        }
    }

    /// Фокус ушёл после последнего символа — Enter тоже не жмём.
    func testFocusLostAfterLastCharacter() async {
        keyboard.afterKey = { if $0 == self.password.utf8.count { self.launcher.frontmostProcess = 1 } }
        let failure = await type()
        XCTAssertEqual(failure, .interrupted(partial: true))
        XCTAssertTrue(keyboard.returns.isEmpty)
    }

    func testFocusLostWhileFileIsRead() async {
        let typer = typer()
        guard case .success(let session) = typer.frontSession() else { return XCTFail("нет сеанса") }
        let failure = await typer.type(into: session, record: north, among: [north, south]) {
            self.launcher.frontmostProcess = 1
            return self.found(self.password)
        }
        XCTAssertEqual(failure, .interrupted(partial: false))
        assertNothingTyped()
    }

    // MARK: Клавиши человека

    func testWaitsUntilShortcutIsReleased() async {
        keyboard.modifiersHeld = true
        clock.at(500) { self.keyboard.modifiersHeld = false }
        let released = await type()
        XCTAssertNil(released)
        XCTAssertEqual(keyboard.text, password)
    }

    func testHeldShortcutAndCapsLockAreRefused() async {
        keyboard.modifiersHeld = true
        let held = await type()
        XCTAssertEqual(held, .modifiersHeld)
        keyboard.modifiersHeld = false
        keyboard.capsLockOn = true
        let caps = await type()
        XCTAssertEqual(caps, .capsLock)
        XCTAssertEqual(lookups, 0)
        assertNothingTyped()
    }

    // MARK: Файл

    func testFileOutcomes() async {
        let typer = typer()
        guard case .success(let session) = typer.frontSession() else { return XCTFail("нет сеанса") }
        let none = await typer.type(into: session, record: north, among: [north, south]) { .noPassword }
        XCTAssertEqual(none, .noPassword)
        let gone = await typer.type(into: session, record: north, among: [north, south]) { .entryGone }
        XCTAssertEqual(gone, .entryGone)
        let locked = await typer.type(into: session, record: north, among: [north, south]) { throw ConnectionsError.locked }
        XCTAssertEqual(locked, .fileUnavailable(.locked))
        assertNothingTyped()
    }

    /// Берётся пароль учётной записи, а не пароль AnyDesk.
    func testTypesAccountPasswordFromFile() async throws {
        let data = Data("""
            <connections><connection><name>Лаборатория Север</name><id>123 456 789</id><password>anydesk-pw</password>\
            <account>Admin</account><accountPassword>Win-Pw1</accountPassword></connection></connections>
            """.utf8)
        let record = try XCTUnwrap(XMLSource().load(data).records.first)
        XCTAssertTrue(record.hasAccountPassword)
        let typer = typer()
        guard case .success(let session) = typer.frontSession() else { return XCTFail("нет сеанса") }
        let failure = await typer.type(into: session, record: record, among: [record]) {
            try XMLSource().lookupSecret(.accountPassword, for: record, in: data)
        }
        XCTAssertNil(failure)
        XCTAssertEqual(keyboard.text, "Win-Pw1")
    }

    func testLogHasOnlyCodes() async {
        _ = await type()
        _ = await type(south)
        let text = logger.events.map(\.message).joined(separator: "\n")
        XCTAssertTrue(text.contains("adminpassword result=typed"))
        XCTAssertTrue(text.contains("adminpassword result=othersession"))
        for secret in [password, "123456789", "123 456 789", "Север", "\(password.count)="] { XCTAssertFalse(text.contains(secret), secret) }
    }

    // MARK: Из панели Mac Utils

    func testRecordButtonBringsItsProgramForward() async {
        launcher.frontmostProcess = 1
        let typer = typer()
        guard case .success(let session) = await typer.session(of: .anyDesk) else { return XCTFail("нет сеанса") }
        XCTAssertEqual(launcher.frontmostProcess, pid)
        let failure = await typer.type(into: session, record: north, among: [north, south]) { self.found(self.password) }
        XCTAssertNil(failure)
        guard case .failure(let error) = await typer.session(of: .teamViewer) else { return XCTFail("TeamViewer не запущен") }
        XCTAssertEqual(error.failure, .noSession)
    }

    // MARK: Чьё окно

    func testTitleNamesConnectionOnlyExactly() {
        XCTAssertEqual(SessionTitle.relation(of: "AnyDesk — 123 456 789", to: north), .exact)
        XCTAssertEqual(SessionTitle.relation(of: "123456789", to: north), .exact)
        XCTAssertEqual(SessionTitle.relation(of: "1 123 456 789", to: north), .similar, "десятизначный ID — другой компьютер")
        XCTAssertEqual(SessionTitle.relation(of: "1123456789", to: north), .other)
        XCTAssertEqual(SessionTitle.relation(of: "987 654 321", to: north), .other)
        XCTAssertEqual(SessionTitle.relation(of: "AnyDesk", to: north), .unnamed)
        let alias = ConnectionRecord(sourceRow: 6, name: "Офис", id: "office@ad")
        XCTAssertEqual(SessionTitle.relation(of: "Office@AD - AnyDesk", to: alias), .exact)
        XCTAssertEqual(SessionTitle.relation(of: "backoffice@ad", to: alias), .other)
        XCTAssertEqual(SessionTitle.relation(of: "office@ad.example", to: alias), .other)
    }

    func testMatchAsksInsteadOfGuessing() {
        let all = [north, south]
        func match(_ title: String, _ records: [ConnectionRecord], _ program: RemoteProgram = .anyDesk) -> SessionTitle.Match {
            SessionTitle.match(title, program: program, records: records)
        }
        XCTAssertEqual(match("123 456 789 - AnyDesk", all), .one(north))
        XCTAssertEqual(match("AnyDesk", all), .ask(query: ""))
        XCTAssertEqual(match("AnyDesk", [north]), .ask(query: ""), "единственная запись — тоже не повод угадывать")
        XCTAssertEqual(match("Лаборатория Север", all), .ask(query: ""), "имя задаёт та сторона — ему не верим")
        XCTAssertEqual(match("555 666 777", all), .notInFile)
        XCTAssertEqual(match("1 123 456 789", all), .ask(query: ""))
        XCTAssertEqual(match("123 456 789 | 987 654 321", all), .ask(query: ""))
        let twin = ConnectionRecord(sourceRow: 9, name: "Дубль", id: "123456789")
        XCTAssertEqual(match("123 456 789", all + [twin]), .ask(query: "123456789"))
        XCTAssertEqual(match("987 654 321", all, .teamViewer), .notInFile, "запись AnyDesk к TeamViewer не относится")
        let alias = ConnectionRecord(sourceRow: 6, name: "Офис", id: "office@ad")
        XCTAssertEqual(match("555 666 777", all + [alias]), .ask(query: ""), "это может быть запись по алиасу")
        XCTAssertEqual(match("123 456 789", []), .ask(query: ""))
    }
}
