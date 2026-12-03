import AppKit
import XCTest
import MUCore
@testable import MUWinter

/// Контроллер и панель без показа на экране: зима выключена по умолчанию, выключенная — ни окон, ни таймеров;
/// панель прозрачна для кликов, не берёт фокус и скрыта от захвата.
@MainActor
final class WinterControllerTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var sceneURL: URL!

    override func setUp() async throws {
        suite = "winter-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        sceneURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite!).json")
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: sceneURL)
    }

    private func controller() -> WinterController {
        WinterController(store: WinterSettingsStore(defaults: defaults), sceneStore: WinterSceneStore(url: sceneURL))
    }

    func testOffByDefaultCreatesNothing() {
        let c = controller()
        XCTAssertFalse(c.settings.enabled)
        c.sync()
        XCTAssertEqual(c.state, .off)
        XCTAssertTrue(c.windowNumbers.isEmpty)
        XCTAssertTrue(c.shareHiddenWindowNumbers.isEmpty)
        XCTAssertFalse(c.isOn)
        // sync зовут при каждой смене настроек приложения: выключенная зима не пишет файл сцены.
        c.sync(); c.sync()
        c.update { $0.density = 4 }
        XCTAssertFalse(FileManager.default.fileExists(atPath: sceneURL.path), "выключенная зима не пишет winter.json")
    }

    func testChangingSettingsWhileOffStaysOffAndPersists() {
        let c = controller()
        var changes = 0
        c.onChange.append { changes += 1 }
        c.update { $0.density = 5; $0.garlandMode = .twinkle }
        XCTAssertEqual(c.state, .off)
        XCTAssertTrue(c.windowNumbers.isEmpty)
        XCTAssertEqual(changes, 0, "состояние не менялось — уведомлений нет")
        XCTAssertEqual(WinterSettingsStore(defaults: defaults).load().density, 5)
        XCTAssertEqual(controller().settings.garlandMode, .twinkle)
    }

    func testClearAndResetWhileOffAreHarmless() {
        let c = controller()
        c.clearSnow()
        c.resetScene()
        c.shutdown()
        XCTAssertEqual(c.state, .off)
        XCTAssertTrue(c.windowNumbers.isEmpty)
    }

    func testPanelIsClickThroughAboveMenuBarAndHiddenFromCapture() {
        let p = WinterOverlayPanel(frame: NSRect(x: 0, y: 0, width: 320, height: 200), showInCapture: false)
        defer { p.close() }
        XCTAssertFalse(p.isVisible, "панель не показывается сама")
        XCTAssertTrue(p.ignoresMouseEvents)
        XCTAssertFalse(p.isOpaque)
        XCTAssertFalse(p.hasShadow)
        XCTAssertFalse(p.canBecomeKey)
        XCTAssertFalse(p.canBecomeMain)
        XCTAssertEqual(p.level.rawValue, NSWindow.Level.mainMenu.rawValue + 1)
        XCTAssertLessThan(p.level.rawValue, NSWindow.Level.popUpMenu.rawValue, "выпадающие меню выше зимы")
        XCTAssertTrue(p.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(p.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(p.collectionBehavior.contains(.ignoresCycle))
        XCTAssertEqual(p.sharingType, .none)
        XCTAssertNotEqual(p.title, RecordingWindow.title)

        XCTAssertFalse(p.isCaptureVisible)
        // macOS не возвращает окно из .none в .readOnly — контроллер в этом случае пересоздаёт панель.
        if !p.setCapture(visible: true) { XCTAssertFalse(p.isCaptureVisible) }

        let shown = WinterOverlayPanel(frame: NSRect(x: 0, y: 0, width: 320, height: 200), showInCapture: true)
        defer { shown.close() }
        XCTAssertTrue(shown.isCaptureVisible)
        XCTAssertEqual(shown.title, RecordingWindow.title)
        XCTAssertTrue(shown.setCapture(visible: false))
        XCTAssertEqual(shown.sharingType, .none)
    }

    func testDisplayKeyIsStable() {
        let id = CGMainDisplayID()
        XCTAssertEqual(WinterController.key(for: id), WinterController.key(for: id))
        XCTAssertFalse(WinterController.key(for: id).isEmpty)
    }

    // MARK: Этап 3: мышь только у декораций

    private final class NoWindows: WinterWindowSource { func windows() -> [WinterWindow] { [] } }
    private final class NoDock: WinterDockSource { func dock() -> WinterDockInfo { WinterDockInfo(frame: nil) } }

    /// Зима включена в процессе тестов: панели создаются, но ScreenOutput не выводит их на экран.
    /// Тесты, которые включают зиму на настоящих экранах (оверлей поверх экрана разработчика), — только по
    /// `MU_WINTER_LIVE_TESTS=1`, как тесты снимков. По умолчанию пропускаются.
    static func requireLiveScreens() throws {
        guard ProcessInfo.processInfo.environment["MU_WINTER_LIVE_TESTS"] == "1" else {
            throw XCTSkip("включает зиму на настоящих экранах — только с MU_WINTER_LIVE_TESTS=1")
        }
    }

    func testDecorationsGetSmallHitPanelsAndMouseRollsBall() throws {
        try Self.requireLiveScreens()
        _ = NSApplication.shared
        let c = controller()
        c.windowSource = NoWindows()
        c.dockSource = NoDock()
        c.update { $0.pauseApps = [] } // на машине может быть впереди Moonlight
        c.setEnabled(true)
        defer { c.setEnabled(false) }
        guard c.state.isRunning else { throw XCTSkip("зима на паузе по условиям машины: \(c.state)") }
        XCTAssertTrue(c.hitPanels.isEmpty, "без декораций мышь не перехватывается нигде")
        XCTAssertTrue(c.canAddSnowman)
        c.addSnowman()
        c.refreshHits()
        let panel = try XCTUnwrap(c.hitPanels.first)
        XCTAssertEqual(c.hitPanels.count, 1)
        XCTAssertFalse(panel.isVisible, "под тестами панель не показана")
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertEqual(panel.level, WinterOverlayPanel.level)
        XCTAssertEqual(panel.sharingType, .none)
        XCTAssertLessThan(panel.frame.width, 80, "панель — по размеру кома, не на экран")
        XCTAssertTrue(c.windowNumbers.contains(panel.windowNumber), "панели мыши тоже скрываются из трансляции")

        // Катим ком мышью вправо на 150 pt.
        let r0 = try XCTUnwrap(c.scenes.first?.decor.items.first?.tiers.first)
        var p = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        c.hitBegan(panel: panel, at: p, clickCount: 1)
        for _ in 0..<50 {
            p.x += 3
            c.hitDragged(panel: panel, to: p)
        }
        c.hitEnded(panel: panel)
        let grown = try XCTUnwrap(c.scenes.first?.decor.items.first?.tiers.first)
        XCTAssertGreaterThan(grown, r0 + 5, "ком вырос")

        // Двойной клик — разрушить; панели больше нет.
        c.refreshHits()
        let again = try XCTUnwrap(c.hitPanels.first)
        c.hitBegan(panel: again, at: NSPoint(x: again.frame.midX, y: again.frame.midY), clickCount: 2)
        c.hitEnded(panel: again)
        c.refreshHits()
        XCTAssertTrue(c.scenes.allSatisfy { $0.decor.items.isEmpty })
        XCTAssertTrue(c.hitPanels.isEmpty)

        c.togglePause()
        c.addTree()
        c.refreshHits()
        XCTAssertTrue(c.hitPanels.isEmpty, "на паузе ни декораций из меню, ни панелей мыши")
    }

    /// Этап 5: «Сияющие звери › Позвать…» — зверь приходит на экран, второй туда не придёт; мышь зверь не ловит.
    func testSummonGlowOnePerScreen() throws {
        try Self.requireLiveScreens()
        _ = NSApplication.shared
        let c = controller()
        c.windowSource = NoWindows()
        c.dockSource = NoDock()
        c.update { $0.pauseApps = []; $0.glowAuto = false }
        c.setEnabled(true)
        defer { c.setEnabled(false) }
        guard c.state.isRunning else { throw XCTSkip("зима на паузе по условиям машины: \(c.state)") }
        XCTAssertTrue(c.canSummonGlow)
        c.summonGlow(.deer)
        XCTAssertEqual(c.scenes.filter { $0.glow.beast != nil }.count, 1)
        XCTAssertFalse(c.canSummonGlow, "не больше одного зверя на экран")
        c.refreshHits()
        XCTAssertTrue(c.hitPanels.isEmpty, "зверь мышь не перехватывает")
        c.removeDecorations()
        XCTAssertTrue(c.scenes.allSatisfy { $0.glow.beast == nil })
    }
}
