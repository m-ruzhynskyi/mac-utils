@testable import MacUtils
import AppKit
import MUCore
import MURemoteConnections
import XCTest

private final class OfferNode: AXNode {
    let role: String?, subrole: String? = nil, processID: Int32? = 70
    var label: String?
    var number: CGWindowID? = 2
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

/// Выдуманный AnyDesk: настоящие окна, процессы и клавиши не участвуют.
private final class OfferSystem: AXAccess, AppLauncher, SessionKeyboard {
    var window = OfferNode("AXWindow", "123 456 789 - AnyDesk")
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
    func runningProcess(bundleID: String) -> Int32? { 70 }
    func bundleID(ofProcess pid: Int32) -> String? { pid == 70 ? RemoteProgram.anyDesk.bundleID : nil }
    func teamID(ofProcess pid: Int32) -> String? { RemoteProgram.anyDesk.teamID }
    func activate(process pid: Int32) { frontmostProcess = pid }
    func press(_ key: SessionKey, to pid: Int32) { typed.unicodeScalars.append(UnicodeScalar(UInt8(key.character))) }
    func pressReturn(to pid: Int32) { returns += 1 }
}

@MainActor
private final class FakeCamera: SessionCamera {
    var closely = false
    var isRunning = false
    var starts = 0
    var works = true
    var onFrame: ((CGImage) -> Void)?
    var fresh: CGImage?
    func start(_ window: AXNode, onFrame: @escaping @MainActor (CGImage) -> Void) async -> Bool {
        starts += 1
        isRunning = works
        self.onFrame = onFrame
        return works
    }
    func stop() { isRunning = false }
    func snapshot() async -> CGImage? { fresh }
}

/// Подсказка «Ввести пароль»: когда появляется и что без щелчка не вводится ничего.
@MainActor
final class AdminOfferTests: XCTestCase {
    private var suite = ""
    private var dir = URL(fileURLWithPath: "/")
    private var system = OfferSystem()
    private var camera = FakeCamera()
    private var time: TimeInterval = 1000
    private var lines: [ScreenLine] = []
    private var center: RemoteConnectionsCenter!
    private var offer: AdminOffer!
    private let blank = RemoteScreenDrawing.draw(64, 36) {}

    override func setUp() async throws {
        suite = "mu-offer-\(UUID().uuidString)"
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("c.xml")
        try Data("""
            <connections><connection><name>Север</name><id>123456789</id><account>Admin</account><accountPassword>Win-1</accountPassword></connection>
            <connection><name>Склад</name><id>987654321</id></connection></connections>
            """.utf8).write(to: url)
        center = RemoteConnectionsCenter(defaults: UserDefaults(suiteName: suite)!)
        center.setFile(url)
        for _ in 0..<200 where center.snapshot.records.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(center.snapshot.records.count, 2)
        center.adminTyper = AdminPasswordTyper(ax: system, launcher: system, keyboard: system)
        center.showHUD = { _ in }
        offer = AdminOffer(center: center)
        offer.camera = camera
        offer.recognize = { [unowned self] _ in await MainActor.run { self.lines } }
        offer.canCapture = { true }
        offer.now = { [unowned self] in time }
        offer.frameOf = { _ in nil }
        offer.numberOf = { ($0 as? OfferNode)?.number }
        offer.openWindows = { _ in [1] }
        offer.show = { _, _ in }
        offer.prepare = {}
    }

    override func tearDown() async throws {
        center.offersAdminPassword = false
        offer.sync()
        center.setFile(nil)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    private func signIn(_ name: String = "Admin") -> [ScreenLine] {
        [ScreenLine(name, CGRect(x: 0.47, y: 0.5, width: 0.06, height: 0.035)), ScreenLine("Пароль", CGRect(x: 0.43, y: 0.572, width: 0.03, height: 0.015)),
         ScreenLine("Параметры входа", CGRect(x: 0.46, y: 0.63, width: 0.08, height: 0.015))]
    }

    private func start() async {
        offer.sync()
        await offer.work?.value
    }

    /// Новый кадр с такими строками.
    private func frame(_ new: [ScreenLine]) async {
        lines = new
        time += 3
        camera.fresh = blank
        camera.onFrame?(blank)
        await offer.work?.value
    }

    private var card: AdminOfferContent? {
        if case .offer(let c) = offer.phase { return c }
        return nil
    }

    func testSignInIsOfferedButNotTypedUntilClick() async {
        await start()
        XCTAssertTrue(camera.isRunning)
        XCTAssertEqual(offer.phase, .hidden)
        await frame(signIn())
        XCTAssertEqual(card?.title, "Войти в Windows?")
        XCTAssertEqual(card?.canType, true)
        time += 100
        offer.tick()
        XCTAssertEqual(system.typed, "", "без щелчка — ничего")
        offer.accept()
        await offer.work?.value
        XCTAssertEqual(system.typed, "Win-1")
        XCTAssertEqual(system.returns, 1)
        XCTAssertFalse("\(offer.phase)".contains("Win-1"))
        await frame(signIn())
        XCTAssertNil(card, "один запрос — одна попытка")
        offer.accept()
        XCTAssertEqual(system.returns, 1)
    }

    func testPromptGoneBeforeTyping() async {
        await start()
        await frame(signIn())
        lines = []
        offer.accept()
        await offer.work?.value
        XCTAssertEqual(system.typed, "")
        guard case .result(let c) = offer.phase else { return XCTFail("нет сообщения") }
        XCTAssertEqual(c.title, "Запроса пароля уже нет")
    }

    func testAnotherUserOnScreenBeforeTyping() async {
        await start()
        await frame(signIn())
        lines = signIn("Kassa")
        offer.accept()
        await offer.work?.value
        XCTAssertEqual(system.typed, "", "на экране уже другой пользователь")
    }

    func testDifferentAndEmptyUser() async {
        await start()
        await frame(signIn("Kassa"))
        XCTAssertEqual(card?.title, "Другой пользователь")
        XCTAssertEqual(card?.detail, "На экране «Kassa», в подключении — «Admin».")
        await frame(signIn("Другой пользователь"))
        XCTAssertEqual(card?.title, "Сначала введите имя")
        XCTAssertEqual(card?.canType, false)
        offer.accept()
        XCTAssertEqual(system.typed, "")
    }

    func testClosedOfferStaysClosedUntilNextPrompt() async {
        await start()
        await frame(signIn())
        offer.dismiss()
        await frame(signIn())
        XCTAssertNil(card)
        await frame([])
        await frame(signIn())
        XCTAssertNotNil(card)
    }

    func testLeavingSessionStopsCapture() async {
        await start()
        await frame(signIn())
        system.frontmostProcess = 1
        offer.tick()
        XCTAssertFalse(camera.isRunning)
        XCTAssertEqual(offer.phase, .hidden)
    }

    /// Не наше окно, запись без пароля, главное окно — экран не снимается вовсе.
    func testNothingIsCapturedWithoutPasswordToOffer() async {
        for title in ["987 654 321 - AnyDesk", "555 666 777 - AnyDesk", "AnyDesk", "Касса — AnyDesk"] {
            system.window = OfferNode("AXWindow", title)
            await start()
            offer.tick()
            await offer.work?.value
            XCTAssertEqual(camera.starts, 0, title)
            XCTAssertEqual(offer.phase, .hidden, title)
        }
    }

    /// Заголовок без ID: только окно, которое открыл сам Mac Utils, и только с вопросом.
    func testUnnamedWindowAfterOwnConnection() async {
        system.window = OfferNode("AXWindow", "Касса — AnyDesk")
        await start()
        offer.connecting(.anyDesk)
        offer.connected(center.snapshot.records[0], .anyDesk)
        await offer.work?.value
        await frame(signIn())
        XCTAssertEqual(card?.title, "Пароль от «Север»?")
        XCTAssertEqual(card?.detail.contains("«Касса — AnyDesk»"), true)
        offer.accept()
        await offer.work?.value
        XCTAssertEqual(system.typed, "Win-1")
        system.window = OfferNode("AXWindow", "Другая — AnyDesk")
        time += 100
        offer.tick()
        XCTAssertFalse(camera.isRunning, "второе окно — уже неизвестно чьё")
    }

    /// Впереди старый сеанс другого компьютера: пароль нового подключения к нему не привязывается.
    func testWindowOpenBeforeConnectionIsNotOurs() async {
        for old in [1, nil] as [CGWindowID?] {
            system.window = OfferNode("AXWindow", "Касса — AnyDesk")
            system.window.number = old
            await start()
            offer.connecting(.anyDesk)
            offer.connected(center.snapshot.records[0], .anyDesk)
            await offer.work?.value
            await frame(signIn())
            XCTAssertEqual(camera.starts, 0)
            XCTAssertNil(card)
        }
        // Новое окно вышло вперёд — оно и есть наше.
        system.window = OfferNode("AXWindow", "Касса 2 — AnyDesk")
        offer.tick()
        await offer.work?.value
        await frame(signIn())
        XCTAssertEqual(card?.title, "Пароль от «Север»?")
        // Через минуту в том же окне другой заголовок — может быть другая вкладка.
        time += 100
        offer.tick()
        XCTAssertNotNil(card)
        system.window.label = "Офис — AnyDesk"
        offer.tick()
        XCTAssertNil(card)
        XCTAssertFalse(camera.isRunning)
    }

    /// Список открытых окон до подключения неизвестен — не привязывать ни к чему.
    func testUnknownOpenWindowsBindNothing() async {
        system.window = OfferNode("AXWindow", "Касса — AnyDesk")
        await start()
        offer.connected(center.snapshot.records[0], .anyDesk)
        XCTAssertEqual(camera.starts, 0)
        offer.openWindows = { _ in nil }
        offer.connecting(.anyDesk)
        offer.connected(center.snapshot.records[0], .anyDesk)
        await offer.work?.value
        XCTAssertEqual(camera.starts, 0)
        XCTAssertEqual(offer.phase, .hidden)
    }

    /// Запрос прав, имени не видно: поле может быть пустым, и курсор — в нём.
    func testElevationWithoutVisibleNameHasNoButton() async {
        let prompt = [ScreenLine("User Account Control", CGRect(x: 0.4, y: 0.2, width: 0.1, height: 0.015)),
                      ScreenLine("Password", CGRect(x: 0.405, y: 0.53, width: 0.03, height: 0.015)),
                      ScreenLine("No", CGRect(x: 0.55, y: 0.65, width: 0.02, height: 0.015))]
        await start()
        await frame(prompt)
        XCTAssertEqual(card?.title, "Не видно имени пользователя")
        XCTAssertEqual(card?.canType, false)
        offer.accept()
        await offer.work?.value
        XCTAssertEqual(system.typed, "")
        await frame(prompt + [ScreenLine("Admin", CGRect(x: 0.405, y: 0.5, width: 0.03, height: 0.015))])
        XCTAssertEqual(card?.canType, true)
    }

    /// Б: без «Записи экрана» — один раз после подключения, потом ключик.
    func testFallbackWithoutScreenRecording() async {
        offer.canCapture = { false }
        await start()
        XCTAssertEqual(camera.starts, 0)
        XCTAssertEqual(card?.title, "Понадобится пароль админа?")
        XCTAssertEqual(system.typed, "")
        time += 11
        offer.tick()
        XCTAssertEqual(offer.phase, .pill)
        offer.accept()
        XCTAssertEqual(system.typed, "", "ключик сам ничего не вводит")
        offer.unfold()
        offer.accept()
        await offer.work?.value
        XCTAssertEqual(system.typed, "Win-1")
    }

    func testFailedCaptureFallsBack() async {
        camera.works = false
        await start()
        XCTAssertEqual(card?.title, "Понадобится пароль админа?")
    }

    func testSettingTurnsItOff() async {
        XCTAssertTrue(center.offersAdminPassword)
        await start()
        await frame(signIn())
        center.offersAdminPassword = false
        offer.sync()
        XCTAssertFalse(camera.isRunning)
        XCTAssertEqual(offer.phase, .hidden)
    }

    func testPanelIsHiddenFromViewersAndStaysOnScreen() {
        let panel = AdminOfferPanel()
        panel.prepare()
        XCTAssertEqual(panel.sharingType, NSWindow.SharingType.none)
        XCTAssertEqual(panel.windowNumbers.count, 1)
        let visible = NSRect(x: 0, y: 80, width: 1440, height: 800), size = NSSize(width: 356, height: 110)
        XCTAssertEqual(AdminOfferPanel.origin(window: NSRect(x: 100, y: 300, width: 900, height: 500), size: size, visible: visible),
                       NSPoint(x: 644, y: 182))
        for window in [NSRect(x: 0, y: 0, width: 1440, height: 900), NSRect(x: 1200, y: 100, width: 900, height: 500), NSRect(x: -700, y: -300, width: 800, height: 500)] {
            XCTAssertTrue(visible.contains(NSRect(origin: AdminOfferPanel.origin(window: window, size: size, visible: visible), size: size)), "\(window)")
        }
    }

    func testFrameChange() {
        var change = FrameChange()
        let sign = RemoteScreenDrawing.signIn(.ru, user: "Admin")
        XCTAssertTrue(change.isNoticeable(sign))
        XCTAssertFalse(change.isNoticeable(sign))
        XCTAssertTrue(change.isNoticeable(RemoteScreenDrawing.elevation(.ru, user: "Admin")))
    }
}

/// Настоящее распознавание (Vision) на нарисованных экранах.
final class AdminOfferRecognitionTests: XCTestCase {
    private typealias Draw = RemoteScreenDrawing

    private func find(_ image: CGImage) -> PasswordPrompt? {
        PasswordPromptDetector.find(in: TextRecognizer.lines(image).map { ScreenLine($0.text, $0.box) })
    }

    override func setUpWithError() throws {
        let probe = Draw.draw(600, 200) { Draw.text("Password", 100, 80, 40) }
        try XCTSkipIf(TextRecognizer.lines(probe).isEmpty, "распознавание текста на этой машине не работает")
    }

    func testSignInScreens() {
        for lang in Draw.Lang.allCases {
            let admin = PasswordPrompt(kind: .signIn, user: .shown("Admin"))
            XCTAssertEqual(find(Draw.signIn(lang, user: "Admin"))?.isSame(as: admin), true, "\(lang)")
            XCTAssertEqual(find(Draw.signIn(lang, user: "Admin", options: false))?.isSame(as: admin), true, "\(lang), без параметров входа")
            XCTAssertEqual(find(Draw.windows7(lang, user: "Admin", locked: true))?.isSame(as: admin), true, "\(lang), Windows 7")
            XCTAssertEqual(find(Draw.signIn(lang, user: nil))?.user, .empty, "\(lang), другой пользователь")
            XCTAssertNil(find(Draw.signIn(lang, user: "Admin", pin: true)), "\(lang), ПИН-код")
        }
    }

    func testElevation() {
        for lang in Draw.Lang.allCases {
            XCTAssertEqual(find(Draw.elevation(lang, user: "Admin"))?.isSame(as: PasswordPrompt(kind: .elevation, user: .shown("Admin"))), true, "\(lang)")
            XCTAssertNil(find(Draw.elevation(lang, user: nil, password: false)), "\(lang), без пароля")
        }
    }

    func testLookalikesAreNotPrompts() {
        let images = [("сайт", Draw.webForm(fullScreen: false)), ("сайт на весь экран", Draw.webForm(fullScreen: true)),
                      ("сайт без кнопки", Draw.webForm(fullScreen: true, button: false)),
                      ("окно программы", Draw.appDialog()), ("шторка блокировки", Draw.lockCurtain()),
                      ("рабочий стол", Draw.desktopOnly()), ("статья", Draw.article())]
        for (name, image) in images { XCTAssertNil(find(image), name) }
    }
}
