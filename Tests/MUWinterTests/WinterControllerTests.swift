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
}
