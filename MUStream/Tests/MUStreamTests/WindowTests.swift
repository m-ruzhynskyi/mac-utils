import AppKit
import CFakeHost
import CoreMedia
import MUStreamCore
import XCTest
@testable import MUStream
@testable import MUStreamEngine

/// Вікна створюються, але на екран не виводяться.
@MainActor
final class WindowTests: XCTestCase {
    private var captureSuite = ""
    /// Сполучення macOS: що вимкнено зараз і всі виклики. Справжні не чіпаються.
    private final class HotKeys: @unchecked Sendable {
        var off: Set<Int> = [], calls: [String] = []
        var keys = InputSourceKeys.standard
    }
    private var hotKeys = HotKeys()
    /// Екран: поточний режим і всі перемикання. Справжній екран не перемикається.
    private final class Display: @unchecked Sendable {
        static let scaled = DisplayModes.Mode(id: 1, width: 1710, height: 1112, pixelWidth: 3420, pixelHeight: 2224, refresh: 60)
        static let native = DisplayModes.Mode(id: 2, width: 1280, height: 832, pixelWidth: 2560, pixelHeight: 1664, refresh: 60)
        var modes = [scaled, native, DisplayModes.Mode(id: 3, width: 1470, height: 956, pixelWidth: 2940, pixelHeight: 1912, refresh: 60)]
        var current = scaled, applied: [Int32] = []
        /// Екран зник (кришка закрита, монітор від’єднано): режим не ставиться.
        var failing = false, online = true
    }
    private var display = Display()

    /// «Захоплювати мишу» — у своєму наборі: налаштування програми тести не чіпають. Більшість тестів писано для
    /// увімкненого захоплення; тести вимкненого ставлять false самі.
    override func setUp() {
        super.setUp()
        captureSuite = "mustream-tests-capture-\(UUID().uuidString)"
        let store = UserDefaults(suiteName: captureSuite)!
        store.set(true, forKey: StreamWindow.captureKey)
        StreamWindow.captureDefaults = store
        let hotKeys = HotKeys()
        self.hotKeys = hotKeys
        let display = Display()
        self.display = display
        StreamWindow.displaySystem = .init(current: { _ in display.current }, modes: { _ in display.modes }, apply: { _, id in
            display.applied.append(id)
            guard !display.failing, let mode = display.modes.first(where: { $0.id == id }) else { return false }
            display.current = mode
            return true
        }, isOnline: { _ in display.online })
        StreamWindow.hotKeySystem = .init(read: { hotKeys.keys },
                                          take: { ids in
                                              hotKeys.calls.append("-" + ids.map(String.init).joined(separator: ","))
                                              hotKeys.off.formUnion(ids)
                                              return ids
                                          },
                                          give: { ids in
                                              hotKeys.calls.append("+" + ids.map(String.init).joined(separator: ","))
                                              hotKeys.off.subtract(ids)
                                          })
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: captureSuite)
        StreamWindow.captureDefaults = .standard
        StreamWindow.hotKeySystem = .init(read: { InputSourceKeys(shortcuts: []) }, take: { _ in [] }, give: { _ in })
        StreamWindow.displaySystem = .init(current: { _ in nil }, modes: { _ in [] }, apply: { _, _ in false })
        super.tearDown()
    }

    private func key(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeat again: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                         isARepeat: again, keyCode: code)!
    }

    func testKeysGoToThePCOnlyWhileStreaming() {
        let window = StreamWindow()
        XCTAssertFalse(window.handleKey(key(.keyDown, 12, .command)), "поки немає картинки, ⌘Q — звичайна клавіша Mac")
        window.show(.streaming, name: "ПК")
        XCTAssertTrue(window.handleKey(key(.keyDown, 12, .command)), "⌘Q не закриває програму")
        XCTAssertTrue(window.handleKey(key(.keyUp, 12, .command)))
        window.show(.ended(.host), name: "ПК")
        XCTAssertFalse(window.handleKey(key(.keyDown, 12, .command)))
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenPrimary))
    }

    func testExitChord() {
        let window = StreamWindow()
        var left = 0
        window.onDisconnect = { left += 1 }
        window.show(.streaming, name: "ПК")
        XCTAssertTrue(window.handleKey(key(.keyDown, 12, [.control, .option, .shift])))
        XCTAssertEqual(left, 1)
    }

    /// Вікно займає екран разом зі смугою вирізу, картинка — все вікно. Лише геометрія: на екран вікно не виводиться.
    func testFullScreenCoversTheNotch() throws {
        XCTAssertTrue(StreamWindow.needsCover(.space, safeTop: 37.5), "власний простір macOS під виріз не заходить")
        XCTAssertFalse(StreamWindow.needsCover(.space, safeTop: 0))
        XCTAssertTrue(StreamWindow.needsCover(.cover, safeTop: 0))
        guard let screen = NSScreen.main else { throw XCTSkip("немає екрана") }
        let window = StreamWindow(), scale = screen.backingScaleFactor
        window.fill(screen.frame)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.frame, screen.frame)
        XCTAssertEqual(window.constrainFrameRect(screen.frame, to: screen), screen.frame, "macOS не зсуває вікно під рядок меню")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView } as? VideoView)
        XCTAssertEqual(view.frame.size, screen.frame.size)
        view.streamSize = CGSize(width: screen.frame.width * scale, height: screen.frame.height * scale)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.clip.frame.minY, 0, accuracy: 0.5)
        XCTAssertEqual(view.clip.frame.height, screen.frame.height, accuracy: 0.5)
    }

    /// Вікно з вигаданими екранами: нічого не показує, Dock і рядок меню Mac не чіпає.
    private final class Offscreen: StreamWindow {
        static let notched = ScreenArea(frame: NSRect(x: 0, y: 0, width: 1710, height: 1112), visible: NSRect(x: 0, y: 0, width: 1710, height: 1073), safeTop: 37.5)
        /// Той самий екран у режимі 1:1 (1280×832 pt = 2560×1664 px): смуга вирізу в цих точках — 28 pt.
        static let native = ScreenArea(frame: NSRect(x: 0, y: 0, width: 1280, height: 832), visible: NSRect(x: 0, y: 0, width: 1280, height: 802), safeTop: 28)
        static let external = ScreenArea(frame: NSRect(x: 1710, y: 0, width: 2560, height: 1440), visible: NSRect(x: 1710, y: 0, width: 2560, height: 1415), safeTop: 0)
        var areas = [notched, external], at = 0
        var active = true, space = false, bars = false, shown = 0, spaceToggles = 0
        override var screenAreas: [ScreenArea] { areas }
        override var currentScreen: ScreenArea? { areas[min(at, areas.count - 1)] }
        override var isAppActive: Bool { active }
        override var inSpace: Bool { space }
        /// Вихід із простору триває, поки тест не викличе `windowDidExitFullScreen`.
        var slowExit = false
        override func toggleSpace() {
            spaceToggles += 1
            if space, slowExit { return }
            let note = Notification(name: Notification.Name("тест"))
            if space { windowWillExitFullScreen(note); space = false; windowDidExitFullScreen(note) } else { space = true; windowDidEnterFullScreen(note) }
        }
        override func coverSystemBars(_ on: Bool) { bars = on }
        override func bringToFront() { shown += 1 }
        var key = true, grabbed = false, grabs = 0
        override var isKey: Bool { key }
        override func grabCursor(_ on: Bool) { XCTAssertNotEqual(on, grabbed, "hide і unhide мають чергуватися"); grabbed = on; grabs += 1 }
        override func centerCursor() -> Bool { true }
        var moves: UInt32 = 0, overlays: Set<Int> = [], visibleSpace = true
        override func systemMoves() -> UInt32 { moves }
        override func systemOverlays(_ done: @escaping (Set<Int>) -> Void) { done(overlays) }
        override var isOnActiveSpace: Bool { visibleSpace }
        /// Клавіші, які фізично тримають; nil — `keyState` нічого не бачить (немає дозволу).
        var down: Set<UInt16>? = []
        override func keyIsDown(_ code: UInt16) -> Bool { down?.contains(code) ?? false }
        override func heldMods() -> MacMods { [] }
        /// Клавіші, які забрала система (⌘Tab, сполучення Mac Utils): вікно їх не бачить.
        var systemKeys: UInt64 = 0
        override func systemKeyDowns() -> UInt64 { systemKeys }
        override var displayID: CGDirectDisplayID? { CGDirectDisplayID(at + 1) }
        override func hideApp() { active = false }
        override func orderOut(_: Any?) {}
        /// Відкладені перевірки — лише за підставним годинником: справжній `asyncAfter` не переживе тест.
        /// `pass(_:)` просуває час і виконує те, чий час настав (і те, що воно саме запланувало).
        var clock = 100.0, later: [(at: Double, work: @MainActor @Sendable () -> Void)] = []
        override func schedule(_ delay: TimeInterval, _ work: @escaping @MainActor @Sendable () -> Void) { later.append((clock + delay, work)) }
        func useClock() { now = { [unowned self] in clock } }
        func pass(_ seconds: Double) {
            clock += seconds
            while let next = later.indices.filter({ later[$0].at <= clock }).min(by: { later[$0].at < later[$1].at }) {
                later.remove(at: next).work()
            }
        }
        /// Сховане системою (`isVisible`, `NSApp.isHidden`) і вікна над картинкою — як у житті: власник, рівень, межі.
        var hiddenBySystem = false, above: [MouseWatch.Window] = [], coverReads = 0
        override var pictureVisible: Bool { visibleSpace && !hiddenBySystem }
        /// Кадр картинки для покриття. Як у житті для `.cover` — можна взяти розмір поточного режиму екрана.
        var pictureFrame: (() -> CGRect)?
        override func readCover(_ done: @escaping (MouseWatch.Coverage) -> Void) {
            coverReads += 1
            done(MouseWatch.coverage(above, except: [1], over: pictureFrame?() ?? frame))
        }
        /// Браузер на весь екран картинки (звичайний рівень), оверлей скриншота Mac Utils (`.screenSaver`, непрозорий).
        var browser: MouseWatch.Window { MouseWatch.Window(number: 50, owner: 2, layer: 0, alpha: 1, bounds: frame.insetBy(dx: 0, dy: 20)) }
        var screenshotOverlay: MouseWatch.Window {
            MouseWatch.Window(number: 51, owner: 3, layer: Int(CGWindowLevelForKey(.screenSaverWindow)), alpha: 1, bounds: frame)
        }
    }

    private func settings(_ mode: StreamSettings.WindowMode) -> StreamSettings {
        var s = StreamSettings()
        s.window = mode
        return s
    }
    private func toggleChord() -> NSEvent { key(.keyDown, 3, [.control, .option, .shift]) }

    func testDisconnectedMonitorWhileCovering() {
        let window = Offscreen(), external = Offscreen.external, notched = Offscreen.notched
        window.at = 1
        window.begin(name: "ПК", settings: settings(.cover))
        _ = window.handleKey(toggleChord())
        let place = NSRect(x: 2000, y: 200, width: 1600, height: 928)
        window.setFrame(place, display: false)
        _ = window.handleKey(toggleChord())
        XCTAssertEqual(window.frame, external.frame)
        _ = window.handleKey(toggleChord())
        XCTAssertEqual(window.frame, place, "монітор на місці — вікно там, де було")
        _ = window.handleKey(toggleChord())
        (window.areas, window.at) = ([notched], 0)
        window.screensChanged()
        XCTAssertEqual(window.frame, notched.frame)
        _ = window.handleKey(toggleChord())
        XCTAssertTrue(notched.visible.contains(window.frame), "\(window.frame)")
        XCTAssertEqual(window.frame.midX, notched.visible.midX, accuracy: 1)
        XCTAssertFalse(window.bars)
    }

    func testReachablePlace() {
        let one = NSRect(x: 0, y: 0, width: 1000, height: 800)
        func place(_ r: NSRect) -> NSRect { StreamWindow.reachable(r, titleBar: 28, screens: [one], current: one) }
        let inside = NSRect(x: 100, y: 100, width: 500, height: 328), partly = NSRect(x: 850, y: -200, width: 500, height: 328)
        XCTAssertEqual(place(inside), inside)
        XCTAssertEqual(place(partly), partly, "заголовок видно — вікно можна перетягнути")
        for lost in [NSRect(x: 2000, y: 0, width: 500, height: 328), NSRect(x: 950, y: 0, width: 500, height: 328), NSRect(x: 100, y: 600, width: 500, height: 328),
                     NSRect(x: 5000, y: 0, width: 4000, height: 3028)] {
            let new = place(lost)
            XCTAssertTrue(one.contains(new), "\(lost) → \(new)")
            XCTAssertEqual(new.width / (new.height - 28), lost.width / (lost.height - 28), accuracy: 0.01, "пропорції ПК збережено")
        }
    }

    /// Екран із вирізом — поверх екрана, без вирізу — власний простір, і після зміни екранів теж.
    func testModeFollowsTheScreen() {
        let window = Offscreen()
        window.begin(name: "ПК", settings: settings(.space))
        XCTAssertEqual(window.mode, .cover)
        XCTAssertTrue(window.bars)
        window.at = 1
        window.screensChanged()
        XCTAssertEqual(window.mode, .space, "кришку закрили — лишився монітор без вирізу")
        XCTAssertFalse(window.bars)
        let toggles = window.spaceToggles
        window.screensChanged()
        XCTAssertEqual(window.spaceToggles, toggles, "повторне сповіщення нічого не робить")
        window.at = 0
        window.screensChanged()
        XCTAssertEqual(window.mode, .cover)
        XCTAssertEqual(window.frame, Offscreen.notched.frame)
        // Попереду інша програма: вікно не вискакує, спосіб зміниться після повернення.
        (window.at, window.active) = (1, false)
        let shown = window.shown
        window.screensChanged()
        XCTAssertEqual(window.mode, .cover)
        XCTAssertEqual(window.shown, shown)
        window.active = true
        window.appBecameActive()
        XCTAssertEqual(window.mode, .space)
    }

    func testCoverStaysCoverOnAnyScreen() {
        let window = Offscreen()
        window.begin(name: "ПК", settings: settings(.cover))
        window.at = 1
        window.screensChanged()
        XCTAssertEqual(window.mode, .cover)
        XCTAssertEqual(window.frame, Offscreen.external.frame)
        XCTAssertEqual(window.spaceToggles, 0)
    }

    func testGreenButtonKeepsTheChosenMode() {
        let window = Offscreen()
        window.at = 1
        window.begin(name: "ПК", settings: settings(.cover))
        window.show(.streaming, name: "ПК")
        _ = window.handleKey(toggleChord())
        XCTAssertEqual(window.mode, .window)
        window.toggleFullScreen(nil)
        XCTAssertEqual(window.mode, .space, "зелена кнопка — власний простір")
        window.toggleFullScreen(nil)
        XCTAssertEqual(window.mode, .window)
        _ = window.handleKey(toggleChord())
        XCTAssertEqual(window.mode, .cover, "⌃⌥⇧F — вибране в параметрах")
    }

    func testSessionEndsWhileHidden() {
        let window = Offscreen()
        window.begin(name: "ПК", settings: settings(.cover))
        window.show(.streaming, name: "ПК")
        XCTAssertTrue(window.handleKey(key(.keyDown, 4, .command)), "⌘H")
        XCTAssertFalse(window.active)
        window.show(.ended(.host), name: "ПК")
        XCTAssertFalse(window.bars, "Dock і рядок меню повернулися")
        XCTAssertEqual(window.mode, .window)
        XCTAssertTrue(window.isOpen)
        let shown = window.shown
        window.active = true
        window.appBecameActive()
        XCTAssertEqual(window.shown, shown + 1)
        XCTAssertFalse(window.bars)
        window.appBecameActive()
        XCTAssertEqual(window.shown, shown + 1, "«приховано» скинуто")
        window.close()
        XCTAssertFalse(window.isOpen)
    }

    /// macOS увімкнула власний простір сама (меню зеленої кнопки), а в параметрах — «Поверх усього екрана».
    func testSpaceEnteredByTheSystemStays() {
        let window = Offscreen()
        window.at = 1
        window.begin(name: "ПК", settings: settings(.cover))
        window.show(.streaming, name: "ПК")
        _ = window.handleKey(toggleChord())
        window.toggleSpace()
        XCTAssertEqual(window.mode, .space)
        window.appBecameActive()  // ⌘Tab назад
        window.screensChanged()
        XCTAssertEqual(window.mode, .space)
        XCTAssertEqual(window.spaceToggles, 1)
    }

    func testMinimizeWithoutASession() throws {
        let window = Offscreen()
        window.begin(name: "ПК", settings: settings(.cover))
        window.show(.ended(.host), name: "ПК")
        let item = try XCTUnwrap(AppDelegate.menu().items.last?.submenu?.items.first { $0.keyEquivalent == "m" })
        XCTAssertTrue(window.validateMenuItem(item))
        window.performMiniaturize(nil)
        XCTAssertFalse(window.active, "програму сховано")
        XCTAssertEqual(window.mode, .window)
        XCTAssertFalse(window.bars)
        let shown = window.shown
        window.active = true
        window.appBecameActive()
        XCTAssertEqual(window.shown, shown + 1)
    }

    private func mouseEvent(_ type: CGEventType, _ window: NSWindow, dx: Double = 0, dy: Double = 0) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left))
        event.setDoubleValueField(.mouseEventDeltaX, value: dx)
        event.setDoubleValueField(.mouseEventDeltaY, value: dy)
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }
    private func mouseChord() -> NSEvent { key(.keyDown, 46, [.control, .option, .shift]) }

    /// Камера в грі крутиться без краю: йдуть зсуви, а не місце курсора.
    func testCapturedMouseSendsDeltas() throws {
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal))
        window.begin(name: "ПК", settings: settings(.cover))
        window.show(.streaming, name: "ПК")
        XCTAssertTrue(window.grabbed, "на весь екран — одразу: кути, Dock і рядок меню Mac не реагують")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView })
        journal.entries = []
        for _ in 0..<50 { view.mouseMoved(with: try mouseEvent(.mouseMoved, window, dx: 100, dy: -3)) }
        XCTAssertEqual(journal.entries, Array(repeating: "зсув 100,-3", count: 50), "5000 точок в один бік — жодного краю")
        journal.entries = []
        window.windowDidResize(Notification(name: Notification.Name("тест")))
        view.mouseMoved(with: try mouseEvent(.mouseMoved, window, dx: 90, dy: 0))
        XCTAssertEqual(journal.entries, [])
        view.mouseDown(with: try mouseEvent(.leftMouseDown, window))
        view.mouseUp(with: try mouseEvent(.leftMouseUp, window))
        XCTAssertEqual(journal.entries, ["+left", "-left"])
        XCTAssertTrue(window.handleKey(mouseChord()))
        XCTAssertFalse(window.grabbed)
        view.layoutSubtreeIfNeeded()
        journal.entries = []
        view.mouseMoved(with: try mouseEvent(.mouseMoved, window, dx: 5, dy: 5))
        XCTAssertEqual(journal.entries, ["місце"], "⌃⌥⇧M — знову місце курсора")
    }

    /// ⌃Space і ⌃⌥Space (мова) та ⌥⌘D macOS віддає вікну, лише поки в ньому фокус і йде картинка; на ПК мова — Win+Space.
    func testLanguageShortcutGoesToThePC() {
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal))
        let note = Notification(name: Notification.Name("тест"))
        window.begin(name: "ПК", settings: settings(.window))
        XCTAssertEqual(hotKeys.calls, [], "без картинки сполучення лишаються Mac")
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(hotKeys.off, [60, 61, 52])
        journal.entries = []
        XCTAssertTrue(window.handleKey(key(.flagsChanged, 59, .control)))
        XCTAssertTrue(window.handleKey(key(.keyDown, 49, .control)))
        XCTAssertTrue(window.handleKey(key(.keyDown, 49, .control, repeat: true)), "повтор")
        XCTAssertTrue(window.handleKey(key(.keyUp, 49, .control)))
        XCTAssertTrue(window.handleKey(key(.flagsChanged, 59, [])))
        XCTAssertEqual(journal.entries, ["+162", "-162", "+91", "+32", "-32", "-91"], "Ctrl відпущено, тоді Win+Space один раз")
        XCTAssertTrue(window.handleKey(key(.keyDown, 2, [.command, .option])))
        XCTAssertEqual(Array(journal.entries.suffix(4)), ["+91", "+68", "-68", "-91"], "⌥⌘D — Win+D, а не Dock")

        // ⌘Tab, Mission Control, інше вікно: сполучення одразу повертаються Mac — і знову забираються, коли фокус тут.
        window.key = false
        window.windowDidResignKey(note)
        XCTAssertEqual(hotKeys.off, [])
        window.key = true
        window.windowDidBecomeKey(note)
        XCTAssertEqual(hotKeys.off, [60, 61, 52])
        window.active = false
        window.appResignedActive()
        XCTAssertEqual(hotKeys.off, [])
        window.active = true
        window.windowDidBecomeKey(note)
        window.show(.waitingForVideo, name: "ПК")
        XCTAssertEqual(hotKeys.off, [], "без картинки — Mac")
        window.show(.streaming, name: "ПК")
        window.restoreSystemKeys()
        XCTAssertEqual(hotKeys.off, [], "вихід із програми")
        window.windowDidBecomeKey(note)
        XCTAssertEqual(hotKeys.off, [60, 61, 52])
        window.windowWillClose(note)
        XCTAssertEqual(hotKeys.off, [], "вікно закрито")
        XCTAssertEqual(hotKeys.calls.filter { $0.hasPrefix("-") }.count, hotKeys.calls.filter { $0.hasPrefix("+") }.count, "\(hotKeys.calls)")
    }

    /// Сполучення мови користувач вимкнув — їх не забираємо; ⌃Space тоді звичайне Ctrl+Space. Без «клавіатури Mac» ⌥⌘D лишається Mac.
    func testDisabledLanguageShortcutIsLeftAlone() {
        hotKeys.keys = InputSourceKeys(shortcuts: [])
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal))
        var plain = settings(.window)
        plain.macKeys = false
        window.begin(name: "ПК", settings: plain)
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(hotKeys.calls, [])
        journal.entries = []
        _ = window.handleKey(key(.flagsChanged, 59, .control))
        _ = window.handleKey(key(.keyDown, 49, .control))
        XCTAssertEqual(journal.entries, ["+162", "+32"])
    }

    /// Подвійне клацання з вільним курсором: рука здригнулася на 1–2 точки (3 пікселі ПК) — Windows однаково має
    /// побачити обидва натискання в одному місці, інакше тека не відкриється.
    /// Клацання для фокуса (до вікна не дійшло) і подвійне в іншому місці: macOS рахує їх 2 і 3, але стара точка — не «перша».
    /// Так само після відфільтрованого клацання й після паузи: натискання йдуть туди, де миша, а не перетягуванням зі старої точки.
    func testDoubleClickElsewhereIsNotADrag() throws {
        StreamWindow.captureDefaults.set(false, forKey: StreamWindow.captureKey)
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal))
        window.begin(name: "ПК", settings: settings(.window))
        window.show(.streaming, name: "ПК")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView } as? VideoView)
        view.layoutSubtreeIfNeeded()
        func click(_ type: NSEvent.EventType, _ p: NSPoint, count: Int, at time: TimeInterval) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: time,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1))
        }
        let a = NSPoint(x: view.mapper.video.midX - 200, y: view.mapper.video.midY), b = NSPoint(x: view.mapper.video.midX + 150, y: view.mapper.video.midY + 80)
        // Учора: клацання в A.
        view.mouseDown(with: try click(.leftMouseDown, a, count: 1, at: 1000))
        view.mouseUp(with: try click(.leftMouseUp, a, count: 1, at: 1000.1))
        // Сьогодні: клацання для фокуса в B до нас не дійшло; одразу подвійне в B — для macOS це 2 і 3.
        journal.positions = []
        for (count, t) in [(2, 90000.3), (3, 90000.5)] {
            view.mouseDown(with: try click(.leftMouseDown, b, count: count, at: t))
            view.mouseUp(with: try click(.leftMouseUp, b, count: count, at: t + 0.05))
        }
        XCTAssertTrue(journal.positions.allSatisfy { $0 == journal.positions.first }, "усі натискання й відпускання — у B, без перетягування з A: \(journal.positions)")

        // Свіже, але далеко (клацання в A пішло на ПК, наступне — в B за мить, macOS рахує як друге): теж не переносимо.
        view.mouseDown(with: try click(.leftMouseDown, a, count: 1, at: 90001))
        view.mouseUp(with: try click(.leftMouseUp, a, count: 1, at: 90001.05))
        journal.positions = []
        view.mouseDown(with: try click(.leftMouseDown, b, count: 2, at: 90001.2))
        view.mouseUp(with: try click(.leftMouseUp, b, count: 2, at: 90001.25))
        XCTAssertTrue(journal.positions.allSatisfy { $0 == journal.positions.first }, "\(journal.positions)")

        // Відфільтроване натискання (чорна смуга) скидає точку.
        view.mouseDown(with: try click(.leftMouseDown, b, count: 1, at: 90002))
        view.mouseUp(with: try click(.leftMouseUp, b, count: 1, at: 90002.05))
        if view.mapper.video.minY > 2 {
            view.mouseDown(with: try click(.leftMouseDown, NSPoint(x: b.x, y: 1), count: 2, at: 90002.1))
            journal.positions = []
            let c = NSPoint(x: b.x + 1, y: b.y)
            view.mouseDown(with: try click(.leftMouseDown, c, count: 3, at: 90002.2))
            view.mouseUp(with: try click(.leftMouseUp, c, count: 3, at: 90002.25))
            XCTAssertTrue(journal.positions.allSatisfy { $0 == journal.positions.first })
        }
    }

    /// Етап 0: «Показати лише область…» — вікно бере пропорції області, клацання в кутах — рівно в її кутові пікселі ПК,
    /// кадр потоку зсунуто так, що область лягає на картинку. «Весь стіл» і закриття вікна повертають увесь стіл.
    func testCropArea() throws {
        StreamWindow.captureDefaults.set(false, forKey: StreamWindow.captureKey)
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal)), note = Notification(name: Notification.Name("тест"))
        var s = settings(.window)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView } as? VideoView)
        XCTAssertNotNil(window.showArea("привіт"))
        XCTAssertNil(window.crop)
        XCTAssertNil(window.showArea("MU-AREA x=640 y=120 w=1280 h=900 screen=2560x1664 monitor=1"))
        XCTAssertEqual(window.crop, CGRect(x: 640, y: 120, width: 1280, height: 900))
        XCTAssertEqual(window.contentAspectRatio, NSSize(width: 1280, height: 900))
        window.contentView?.layoutSubtreeIfNeeded()
        let content = try XCTUnwrap(window.contentView).bounds.size
        XCTAssertEqual(content.width / content.height, 1280.0 / 900, accuracy: 0.01, "вікно — пропорцій області")
        let v = view.mapper.video
        XCTAssertEqual(v.width / content.width, 1, accuracy: 0.01, "область — на все вікно, без смуг")
        // Шари: рамка — картинка у вікні, кадр потоку всередині зсунуто на початок області.
        XCTAssertEqual(view.clip.frame.size, v.size)
        XCTAssertTrue(view.clip.masksToBounds)
        let k = v.width / 1280
        XCTAssertEqual(view.video.frame.width, 2560 * k, accuracy: 0.01)
        XCTAssertEqual(view.video.frame.minX, -640 * k, accuracy: 0.01)
        let flipped = view.layer?.isGeometryFlipped ?? true
        XCTAssertEqual(flipped ? view.video.frame.minY : v.height - view.video.frame.maxY, -120 * (v.height / 900), accuracy: 0.01,
                       "верх області — угорі картинки (шар перевернутий: \(flipped))")
        // Де шар насправді — там же, де чекає миша. Вікно не показане, тож дерева шарів над в’ю ще може не бути; переворот
        // AppKit ставить самому шару в’ю одразу, і після показу він той самий.
        XCTAssertTrue(flipped, "AppKit перевертає шар перевернутої в’ю")
        var root = try XCTUnwrap(view.layer)
        while let up = root.superlayer { root = up }
        for (layer, expected) in [(view.video as CALayer, view.mapper.streamFrame), (view.clip, v)] {
            let shown = layer.convert(layer.bounds, to: root), inWindow = view.convert(expected, to: nil)
            let top = root.contentsAreFlipped() ? root.bounds.height - shown.minY : shown.maxY
            XCTAssertEqual(top, inWindow.maxY, accuracy: 0.6, "верх: root flipped \(root.contentsAreFlipped())")
            XCTAssertEqual(shown.minX, inWindow.minX, accuracy: 0.6)
            XCTAssertEqual(shown.height, inWindow.height, accuracy: 0.6)
        }
        func click(_ p: NSPoint) throws {
            let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            view.mouseDown(with: down)
        }
        journal.positions = []
        try click(NSPoint(x: v.minX + 0.01, y: v.minY + 0.01))
        try click(NSPoint(x: v.maxX - 0.01, y: v.maxY - 0.01))
        try click(NSPoint(x: v.midX, y: v.midY))
        XCTAssertEqual(journal.positions.map { [$0.x, $0.y, $0.width, $0.height] }, [[640, 120, 2560, 1664], [1919, 1019, 2560, 1664], [1280, 570, 2560, 1664]],
                       "кути області — її кутові пікселі на екрані ПК")
        // Перепідключення того ж потоку — область лишається; «Весь стіл» — увесь потік і його пропорції.
        window.begin(name: "ПК", settings: s)
        XCTAssertNotNil(window.crop, "область — на сеанс")
        window.showWholeDesk(nil)
        XCTAssertNil(window.crop)
        XCTAssertEqual(window.contentAspectRatio, NSSize(width: 2560, height: 1664))
        // Область задано на весь екран — це звичайне вікно; на весь екран — лише коли людина попросила знову.
        window.toggleFullScreen(nil)
        XCTAssertEqual(window.mode, .cover)
        XCTAssertNil(window.showArea("640,120,1280,900"))
        XCTAssertEqual(window.mode, .window)
        window.toggleFullScreen(nil)
        let full = window.frame
        XCTAssertNil(window.showArea("640,120,1280,800"))
        XCTAssertEqual(window.frame, full, "людина вибрала весь екран — нова область його не скасовує")
        XCTAssertNil(window.showArea("640,120,1280,900"))
        window.toggleFullScreen(nil)
        let back = try XCTUnwrap(window.contentView).bounds.size
        XCTAssertEqual(back.width / back.height, 1280.0 / 900, accuracy: 0.01, "повернулося — пропорцій області")
        (s.width, s.height) = (1920, 1080)
        window.begin(name: "ПК", settings: s)
        XCTAssertNil(window.crop, "інша роздільність — інший екран ПК")
        XCTAssertNil(window.showArea("640,120,640,480"))
        window.windowWillClose(note)
        XCTAssertNil(window.crop, "вікно закрито — область забуто")
    }

    /// Етап 0: область — звичайне вікно Mac, елементи програми — розміру, як у RDP: піксель ПК за 100 % Windows = точка.
    func testAreaWindowHasTheNaturalSize() throws {
        let window = Offscreen()
        var s = settings(.window)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        let desk = window.frame
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView } as? VideoView)
        func show(_ area: String) throws -> CGSize {
            XCTAssertNil(window.showArea(area))
            window.contentView?.layoutSubtreeIfNeeded()
            let size = try XCTUnwrap(window.contentView).bounds.size, video = view.mapper.video
            XCTAssertEqual(video.width, size.width, accuracy: 1, "без полів")
            XCTAssertEqual(video.height, size.height, accuracy: 1.5, "без полів")
            XCTAssertTrue(Offscreen.notched.visible.contains(window.frame), "усе вікно на екрані: \(window.frame)")
            return size
        }
        var size = try show("MU-AREA x=0 y=0 w=1200 h=800 screen=2560x1664 monitor=1 scale=100")
        XCTAssertEqual(size.width, 1200, accuracy: 1, "100 % — піксель ПК на точку Mac")
        XCTAssertEqual(size.height, 800, accuracy: 1)
        size = try show("MU-AREA x=0 y=0 w=1500 h=900 screen=2560x1664 monitor=1 scale=150")
        XCTAssertEqual(size.width, 1000, accuracy: 1, "150 % — 1500 / 1,5")
        size = try show("MU-AREA x=0 y=0 w=2400 h=1600 screen=2560x1664 monitor=1 scale=200")
        XCTAssertEqual(size.width, 1200, accuracy: 1)
        // Людина розтягнула вікно в 1,25 раза: наступна область — теж.
        window.setContentSize(NSSize(width: 1500, height: 1000))
        size = try show("MU-AREA x=0 y=0 w=1600 h=1200 screen=2560x1664 monitor=1 scale=200")
        XCTAssertEqual(size.width, 1000, accuracy: 1.5, "800 × 1,25")
        window.showWholeDesk(nil)
        XCTAssertEqual(window.frame, desk, "«Весь стіл» — вікно, як було")
        XCTAssertEqual(window.contentMinSize, NSSize(width: 600, height: 375))
        // Завелика для екрана Mac — найбільше, що влазить; потім менша — знову звичайного розміру.
        size = try show("MU-AREA x=0 y=134 w=2417 h=1530 screen=2560x1664 monitor=1 scale=100")
        XCTAssertEqual(size.height, 1073, accuracy: 1.5)
        size = try show("MU-AREA x=0 y=0 w=1536 h=998 screen=2560x1664 monitor=1 scale=100")
        XCTAssertEqual(size.width, 1536, accuracy: 1)
        // Маленьке вікно програми не роздувається до 600 точок.
        size = try show("MU-AREA x=0 y=0 w=400 h=300 screen=2560x1664 monitor=1 scale=100")
        XCTAssertEqual(size.width, 400, accuracy: 1)
    }

    /// Етап 0: вікно з областю не захоплює мишу, навіть якщо захоплення ввімкнено, і не відкривається на весь екран саме.
    func testAreaWindowBehavesLikeAnApp() throws {
        StreamWindow.captureDefaults.set(true, forKey: StreamWindow.captureKey)
        defer { StreamWindow.captureDefaults.set(false, forKey: StreamWindow.captureKey) }
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal))
        var s = settings(.cover)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(window.mode, .cover)
        XCTAssertTrue(window.grabbed, "увесь стіл на весь екран — як і було")
        XCTAssertNil(window.showArea("MU-AREA x=0 y=0 w=1200 h=800 screen=2560x1664 scale=100"))
        XCTAssertEqual(window.mode, .window, "область — вікно")
        XCTAssertFalse(window.grabbed, "курсор вільний")
        XCTAssertFalse(window.bars, "Dock і рядок меню на місці")
        XCTAssertEqual(window.level, .normal)
        XCTAssertTrue(window.canBecomeKey && window.canBecomeMain && window.styleMask.contains(.resizable))
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView } as? VideoView)
        window.contentView?.layoutSubtreeIfNeeded()
        journal.positions = []
        view.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(NSPoint(x: 600, y: 400), to: nil), modifierFlags: [], timestamp: 0,
                                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        XCTAssertFalse(window.grabbed, "клацання не захоплює")
        XCTAssertEqual(journal.positions.last.map { [$0.x, $0.y] }, [600, 400], "точка вікна = піксель програми")
        window.toggleMouse()
        XCTAssertFalse(window.grabbed)
        XCTAssertTrue(window.captureEnabled, "вибір для всього стола не зачеплено")
        // Перепідключення: область лишається вікном, хоч у параметрах і «на весь екран».
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(window.mode, .window)
        // За бажанням — на весь екран і назад.
        let place = window.frame
        window.toggleMode()
        XCTAssertNotEqual(window.mode, .window)
        window.toggleMode()
        XCTAssertEqual(window.mode, .window)
        XCTAssertEqual(window.frame, place)
    }

    /// Етап 0: з областю вікно без заголовка; кнопки — коли миша торкнулася верху; схований рядок клацань не забирає.
    func testAreaHidesTheTitlebar() throws {
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal))
        var s = settings(.window)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView } as? VideoView)
        let titlebar = { window.standardWindowButton(.closeButton)?.superview?.superview }
        let usual = window.styleMask
        XCTAssertTrue(window.showsTitlebar)
        XCTAssertNil(window.showArea("0,0,1536,998"))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.showsTitlebar)
        XCTAssertEqual(titlebar()?.isHidden, true)
        XCTAssertFalse(window.isMovable)
        XCTAssertEqual(try XCTUnwrap(window.contentView).frame.height, window.frame.height, accuracy: 0.5, "картинка — на все вікно")
        for action in [NSWindow.StyleMask.closable, .miniaturizable, .resizable] { XCTAssertTrue(window.styleMask.contains(action)) }
        // Що отримає клацання під верхнім краєм: в’ю з картинкою (панель сеансу — посередині, тут її немає).
        let frameView = try XCTUnwrap(window.contentView?.superview)
        let hit = { frameView.hitTest(NSPoint(x: 200, y: frameView.bounds.height - 10)) }
        XCTAssertTrue(hit() === view, "меню програми вгорі картинки натискається")

        view.onHover?(NSPoint(x: 200, y: 15), false)
        XCTAssertFalse(window.showsTitlebar, "просто біля верху — ще ні")
        view.onHover?(NSPoint(x: 200, y: 1), false)
        XCTAssertTrue(window.showsTitlebar && window.isMovable)
        XCTAssertEqual(titlebar()?.isHidden, false)
        XCTAssertFalse(hit() === view, "показаний рядок бере мишу на себе")
        XCTAssertGreaterThan(view.titlebarHeight, 20)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { XCTAssertEqual(window.standardWindowButton(button)?.isHiddenOrHasHiddenAncestor, false) }
        view.onHover?(NSPoint(x: 200, y: 20), false)
        XCTAssertTrue(window.showsTitlebar, "до кнопок можна дійти")
        view.onHover?(NSPoint(x: 200, y: 80), false)
        XCTAssertFalse(window.showsTitlebar)
        view.onHover?(NSPoint(x: 200, y: 12), true)
        XCTAssertTrue(window.showsTitlebar, "зайшла згори")
        view.onHover?(nil, false)
        XCTAssertFalse(window.showsTitlebar)
        XCTAssertEqual(view.titlebarHeight, 0)

        // Повний екран і назад — знову без заголовка й на тому самому місці.
        let place = window.frame
        window.toggleFullScreen(nil)
        XCTAssertEqual(window.mode, .cover)
        window.toggleFullScreen(nil)
        XCTAssertEqual(window.frame, place)
        XCTAssertEqual(titlebar()?.isHidden, true)
        // «Весь стіл» — звичайне вікно з заголовком.
        window.showWholeDesk(nil)
        XCTAssertEqual(window.styleMask, usual)
        XCTAssertTrue(window.showsTitlebar && window.isMovable)
        XCTAssertEqual(titlebar()?.isHidden, false)
        XCTAssertEqual(window.titleVisibility, .visible)
        XCTAssertLessThan(try XCTUnwrap(window.contentView).frame.height, window.frame.height)
        view.onHover?(NSPoint(x: 200, y: 300), false)
        XCTAssertTrue(window.showsTitlebar, "без області миша заголовка не чіпає")
        // Закрили з областю — наступний сеанс зі звичайним вікном.
        XCTAssertNil(window.showArea("0,0,1536,998"))
        window.windowWillClose(Notification(name: Notification.Name("тест")))
        XCTAssertEqual(window.styleMask, usual)
        XCTAssertTrue(window.showsTitlebar)
    }

    func testDoubleClickLandsOnTheSameSpot() throws {
        StreamWindow.captureDefaults.set(false, forKey: StreamWindow.captureKey)
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal))
        window.begin(name: "ПК", settings: settings(.window))
        window.show(.streaming, name: "ПК")
        XCTAssertFalse(window.grabbed)
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView } as? VideoView)
        view.layoutSubtreeIfNeeded()
        func click(_ type: NSEvent.EventType, _ p: NSPoint, count: Int) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1))
        }
        // Тремтіння руки: 3 пікселі ПК убік (у межах ~4, де Windows ще не бачить перетягування).
        let perPoint = view.streamSize.width / view.mapper.video.width
        let a = NSPoint(x: view.bounds.midX, y: view.bounds.midY), b = NSPoint(x: a.x + 3 / perPoint, y: a.y - 2 / perPoint)
        journal.entries = []
        journal.positions = []
        view.mouseDown(with: try click(.leftMouseDown, a, count: 1))
        view.mouseUp(with: try click(.leftMouseUp, a, count: 1))
        view.mouseDown(with: try click(.leftMouseDown, b, count: 2))
        view.mouseUp(with: try click(.leftMouseUp, b, count: 2))
        XCTAssertEqual(journal.entries, ["місце", "+left", "місце", "-left", "місце", "+left", "місце", "-left"])
        XCTAssertEqual(journal.positions[2], journal.positions[0], "друге натискання — там, де перше")
        let atB = journal.positions[3]
        XCTAssertNotEqual(atB, journal.positions[0], "далі курсор іде за мишею")
        // Нове одиночне клацання — там, де миша, без прив’язки.
        journal.positions = []
        view.mouseDown(with: try click(.leftMouseDown, b, count: 1))
        XCTAssertEqual(journal.positions, [atB])
    }

    /// На весь екран — рідний режим панелі на час сеансу (пікселі екрана = пікселі потоку); будь-який вихід — колишній.
    /// Повернення не вдалося (екран зник): запис лишається, і режим повертається, щойно екрани повернулися.
    func testFailedDisplayRestoreIsRetried() {
        let window = Offscreen()
        var s = settings(.cover)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(display.applied, [2])
        display.failing = true
        window.show(.ended(.failed(.noVideo)), name: "ПК")
        XCTAssertEqual(display.applied, [2, 1])
        XCTAssertNotNil(window.switchedDisplay, "не повернувся — не забуваємо")
        window.retryDisplayMode()
        XCTAssertNotNil(window.switchedDisplay)
        display.failing = false
        window.screensChanged()
        XCTAssertEqual(display.applied.last, 1)
        XCTAssertNil(window.switchedDisplay, "екран повернувся — режим теж")
        XCTAssertEqual(display.current, Display.scaled)
    }

    /// Повтори обмежені, і лише цей екран за id. Екрана немає — запис забуто одразу, нове перемикання не заблоковане.
    func testDisplayRestoreGivesUp() {
        let window = Offscreen()
        var s = settings(.cover)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        display.failing = true
        window.show(.ended(.failed(.noVideo)), name: "ПК")
        for _ in 0..<10 { window.retryDisplayMode() }
        XCTAssertEqual(display.applied, [2] + Array(repeating: 1, count: StreamWindow.restoreAttempts), "не більше \(StreamWindow.restoreAttempts) спроб")
        XCTAssertNil(window.switchedDisplay, "здалися — запис забуто")

        display.failing = false
        display.current = Display.scaled
        display.applied = []
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(display.applied, [2], "нове перемикання не заблоковане")
        display.online = false
        window.show(.ended(.failed(.noVideo)), name: "ПК")
        XCTAssertEqual(display.applied, [2], "екрана немає — не пробуємо")
        XCTAssertNil(window.switchedDisplay)
    }

    /// Екран блокування, інший користувач: сполучення мови й режим екрана — macOS; після повернення — знову сеансу.
    func testLockScreenGivesKeysAndDisplayBack() {
        let window = Offscreen()
        var s = settings(.cover)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        XCTAssertTrue(window.holdsSystemKeys)
        XCTAssertEqual(display.current, Display.native)
        window.setSystemAway(true)
        XCTAssertFalse(window.holdsSystemKeys, "пароль набирають мовою Mac: ⌃Space — macOS")
        XCTAssertTrue(hotKeys.off.isEmpty)
        XCTAssertEqual(display.current, Display.scaled)
        window.setSystemAway(false)
        XCTAssertTrue(window.holdsSystemKeys)
        XCTAssertEqual(display.current, Display.native)
    }

    /// Вікно стало ключовим раніше, ніж програма активною (⌘Tab назад): сполучення й режим — з активацією.
    func testActivationAfterKeyTakesKeysAndDisplay() {
        let window = Offscreen(), note = Notification(name: Notification.Name("тест"))
        var s = settings(.cover)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        window.active = false
        window.appResignedActive()
        XCTAssertFalse(window.holdsSystemKeys)
        XCTAssertEqual(display.current, Display.native, "картинку видно — режим лишається, хоч фокус пішов")
        window.windowDidBecomeKey(note)
        XCTAssertFalse(window.holdsSystemKeys, "програма ще неактивна")
        window.active = true
        window.appBecameActive()
        XCTAssertTrue(window.holdsSystemKeys)
        XCTAssertEqual(display.current, Display.native)
    }

    /// Скарга «моргає між екранами й на скриншоті»: фокус ходить туди-сюди (клацання на іншому моніторі, оверлей
    /// скриншота, ⌘Tab), а режим екрана перемикається рівно раз. Свайп на інший простір і назад за 2 с — теж.
    func testFocusChangesDoNotFlipTheDisplay() {
        let window = Offscreen(), note = Notification(name: Notification.Name("тест"))
        var s = settings(.cover)
        (s.width, s.height) = (2560, 1664)
        window.useClock()
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        for _ in 0..<5 {
            window.key = false
            window.windowDidResignKey(note)
            window.active = false
            window.appResignedActive()
            window.pass(5)
            window.active = true
            window.appBecameActive()
            window.key = true
            window.windowDidBecomeKey(note)
        }
        XCTAssertEqual(display.applied, [2], "одне перемикання на весь сеанс")
        window.visibleSpace = false
        window.spaceChanged()
        window.pass(1)
        window.visibleSpace = true
        window.spaceChanged()
        window.pass(5)
        XCTAssertEqual(display.applied, [2], "свайп туди й назад — без перемикань")
        window.visibleSpace = false
        window.spaceChanged()
        window.performMiniaturize(nil)
        XCTAssertEqual(display.applied, [2, 1], "⌘M/⌘H — одразу")
        window.pass(5)
        XCTAssertEqual(display.applied, [2, 1], "відкладена перевірка нічого не повторює")
    }

    private func streamingCover(_ window: Offscreen, _ mode: StreamSettings.WindowMode = .cover) {
        var s = settings(mode)
        (s.width, s.height) = (2560, 1664)
        window.useClock()
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(display.applied, [2])
    }

    /// Оверлей скриншота Mac Utils: MU Stream лишається активною, зверху — непрозоре вікно рівня `.screenSaver` на весь
    /// екран, оклюзія каже «закрито». Вибір області триває 10 с — режим не перемикається ні тоді, ні після закриття.
    func testScreenshotOverlayKeepsTheMode() {
        let window = Offscreen(), note = Notification(name: Notification.Name("тест"))
        streamingCover(window)
        window.key = false
        window.windowDidResignKey(note)  // ключовою стала панель оверлею, програма активна
        window.above = [window.screenshotOverlay]
        window.windowDidChangeOcclusionState(note)
        window.pass(10)
        XCTAssertEqual(display.applied, [2], "посеред вибору області екран не перемикається")
        window.above = []
        window.key = true
        window.windowDidBecomeKey(note)
        window.windowDidChangeOcclusionState(note)
        window.pass(5)
        XCTAssertEqual(display.applied, [2], "і після закриття оверлею")
        // ⌘⇧4 системи: програма стає неактивною, оверлей — вищого рівня.
        window.active = false
        window.above = [window.screenshotOverlay]
        window.appResignedActive()
        window.pass(10)
        XCTAssertEqual(display.applied, [2])
    }

    /// ⌘Tab з MU Stream у браузер на тому ж екрані: через 2 с — «Більше місця»; повернулися — знову 1:1. Повернулися
    /// раніше — без перемикань.
    func testOtherAppInFrontRestoresAfterGrace() {
        let window = Offscreen()
        streamingCover(window)
        window.active = false
        window.above = [window.browser]
        window.appResignedActive()
        window.pass(1.9)
        XCTAssertEqual(display.applied, [2], "ще в межах 2 с")
        window.pass(0.2)
        XCTAssertEqual(display.applied, [2, 1], "через 2 с — «Більше місця» для браузера")
        window.active = true
        window.above = []
        window.appBecameActive()
        XCTAssertEqual(display.applied, [2, 1, 2], "повернулися — 1:1")

        window.active = false
        window.above = [window.browser]
        window.appResignedActive()
        window.pass(1)
        window.active = true
        window.above = []
        window.appBecameActive()
        window.pass(5)
        XCTAssertEqual(display.applied, [2, 1, 2], "швидке повернення — без перемикань")
    }

    /// Клацнули на іншому моніторі (картинку видно — режим лишається), потім звідти ⌘Tab у браузер, чиє вікно на екрані
    /// картинки: подій для MU Stream, крім активації іншої програми, немає. І без неї — опитування раз на секунду.
    /// Браузер закрили, поки MU Stream неактивна, — знову 1:1.
    func testBrowserFromOtherMonitorCoversThePicture() {
        let window = Offscreen()
        streamingCover(window)
        window.active = false
        window.appResignedActive()
        window.pass(5)
        XCTAssertEqual(display.applied, [2], "інший монітор — режим лишається")
        window.above = [window.browser]
        window.otherAppActivated()
        window.pass(2.1)
        XCTAssertEqual(display.applied, [2, 1], "браузер закрив картинку — «Більше місця»")
        window.above = []
        window.pass(10)
        XCTAssertEqual(display.applied, [2, 1], "браузер закрили — під неактивною MU Stream 1:1 не вмикається")
        window.active = true
        window.appBecameActive()
        XCTAssertEqual(display.applied, [2, 1, 2], "повернулися в MU Stream — 1:1")
        // Вікно з’явилося пізно (запуск програми), без жодної події — опитування.
        window.active = false
        window.appResignedActive()
        window.above = [window.browser]
        window.pass(1.1)
        window.pass(2.1)
        XCTAssertEqual(display.applied, [2, 1, 2, 1])
    }

    /// Браузер і термінал поруч, по 40 % картинки кожен: разом закривають — «Більше місця»; одне вікно на 40 % — ні.
    func testTwoWindowsCoverTogether() {
        let window = Offscreen()
        streamingCover(window)
        let f = window.frame
        let left = MouseWatch.Window(number: 60, owner: 2, layer: 0, alpha: 1, bounds: CGRect(x: f.minX, y: f.minY, width: f.width * 0.4, height: f.height))
        let right = MouseWatch.Window(number: 61, owner: 4, layer: 0, alpha: 1, bounds: CGRect(x: f.maxX - f.width * 0.4, y: f.minY, width: f.width * 0.4, height: f.height))
        window.active = false
        window.above = [left]
        window.appResignedActive()
        window.pass(5)
        XCTAssertEqual(display.applied, [2], "40 % — картинку видно")
        window.above = [left, right]
        window.otherAppActivated()
        window.pass(2.1)
        XCTAssertEqual(display.applied, [2, 1], "80 % разом")
    }

    /// ⌘Tab у браузер, поки йде «Підключення…»: перепідключилися — 1:1 під браузером не вмикається; повернулися — вмикається.
    func testReconnectUnderBrowserWaits() {
        let window = Offscreen()
        streamingCover(window)
        window.show(.waitingForVideo, name: "ПК")
        XCTAssertEqual(display.applied, [2, 1])
        window.active = false
        window.above = [window.browser]
        window.appResignedActive()
        window.show(.streaming, name: "ПК")
        window.pass(10)
        XCTAssertEqual(display.applied, [2, 1], "під браузером — без 1:1")
        window.active = true
        window.above = []
        window.appBecameActive()
        XCTAssertEqual(display.applied, [2, 1, 2])
        // Перше підключення: людина пішла в браузер ще до картинки.
        window.show(.ended(.user), name: "ПК")
        window.active = false
        window.above = [window.browser]
        window.appResignedActive()
        window.show(.streaming, name: "ПК")
        window.pass(10)
        XCTAssertEqual(display.applied, [2, 1, 2, 1])
    }

    /// Ревю 3: вікно 1000×700 pt під неактивною MU Stream — 66 % екрана в 1:1 (1280×832) і 33 % у «Більше місця»
    /// (1710×1112). Кадр картинки `.cover` — весь екран у поточному режимі. Раніше: 18 перемикань за 30 с. Тепер —
    /// одне повернення, і 1:1 знову лише коли вікон над картинкою немає зовсім.
    func testMediumWindowDoesNotLoop() {
        let window = Offscreen(), d = display
        streamingCover(window)
        window.pictureFrame = { CGRect(x: 0, y: 0, width: CGFloat(d.current.width), height: CGFloat(d.current.height)) }
        window.above = [MouseWatch.Window(number: 70, owner: 2, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 700))]
        window.active = false
        window.appResignedActive()
        for _ in 0..<300 { window.pass(0.1) }
        XCTAssertEqual(display.applied, [2, 1], "за 30 с — не більше одного перемикання")
        // Вікно зсунули, тепер воно закриває 10 % — однаково є: «Більше місця» лишається.
        window.above = [MouseWatch.Window(number: 70, owner: 2, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 400, height: 400))]
        for _ in 0..<50 { window.pass(0.1) }
        XCTAssertEqual(display.applied, [2, 1])
        // Закрили — під неактивною MU Stream 1:1 не вмикається; повернулися в MU Stream — вмикається, і те саме вікно
        // знову — одне повернення.
        window.above = []
        for _ in 0..<50 { window.pass(0.1) }
        XCTAssertEqual(display.applied, [2, 1])
        window.active = true
        window.appBecameActive()
        XCTAssertEqual(display.applied, [2, 1, 2])
        window.active = false
        window.appResignedActive()
        window.above = [MouseWatch.Window(number: 70, owner: 2, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 700))]
        for _ in 0..<300 { window.pass(0.1) }
        XCTAssertEqual(display.applied, [2, 1, 2, 1])
    }

    /// Журнал 22.12 09:15: MU Stream неактивна, а покриття скаче 60 % ↔ 0 % кожні 3 с (вікно іншої програми міняє місце
    /// разом із режимом екрана). Раніше — повернення й 1:1 по колу, екран моргав. Тепер — не більше одного перемикання.
    func testOscillatingCoverUnderOtherAppSwitchesOnce() {
        let window = Offscreen()
        var lines: [String] = []
        window.displayLog = { lines.append($0) }
        streamingCover(window)
        XCTAssertEqual(display.applied, [2])
        let f = window.frame
        let big = MouseWatch.Window(number: 80, owner: 2, layer: 0, alpha: 1, bounds: CGRect(x: f.minX, y: f.minY, width: f.width * 0.6, height: f.height))
        window.active = false
        window.appResignedActive()
        for step in 0..<20 {
            window.above = step % 2 == 0 ? [big] : []
            window.otherAppActivated()
            for _ in 0..<30 { window.pass(0.1) }
        }
        XCTAssertLessThanOrEqual(display.applied.count - 1, 1, "за 60 с — не більше одного перемикання: \(display.applied)")
        XCTAssertEqual(display.applied, [2, 1])
        window.active = true
        window.appBecameActive()
        XCTAssertEqual(display.applied, [2, 1, 2], "клацнули у вікно — 1:1")
        // Кожне перемикання — у журналі: причина, покриття, власник верхнього вікна (bundle id чи pid, без назв).
        XCTAssertEqual(lines.count, 3, "\(lines)")
        XCTAssertTrue(lines[0].contains("MU Stream попереду; покриття 0 %"), lines[0])
        XCTAssertTrue(lines[1].hasPrefix("екран: повернуто 1710×1112 pt — закрито вікнами інших програм; покриття 58 %, згори pid 2"), lines[1])
        XCTAssertTrue(lines[2].contains("MU Stream попереду"), lines[2])
    }

    /// Вікно переїхало на інший екран, поки MU Stream неактивна (монітор від’єднали), — під браузер: старий режим повернуто,
    /// а 1:1 на новому — лише після читання покриття саме там.
    func testMovedToAnotherScreenRereadsCover() {
        let window = Offscreen()
        streamingCover(window)
        window.active = false
        window.appResignedActive()
        window.pass(2)
        XCTAssertEqual(display.applied, [2], "на старому екрані нічого не закриває")
        // На новому екрані (зовнішньому) — браузер.
        window.above = [MouseWatch.Window(number: 50, owner: 2, layer: 0, alpha: 1, bounds: Offscreen.external.frame.insetBy(dx: 0, dy: 20))]
        let reads = window.coverReads
        window.at = 1
        window.screensChanged()
        XCTAssertGreaterThan(window.coverReads, reads, "перечитали на новому екрані")
        window.pass(5)
        XCTAssertEqual(display.applied, [2, 1], "старий повернуто, під браузером 1:1 не вмикається")
        window.above = []
        window.pass(5)
        XCTAssertEqual(display.applied, [2, 1], "і без браузера — лише з поверненням фокуса")
        window.active = true
        window.appBecameActive()
        XCTAssertEqual(display.applied, [2, 1, 2])
    }

    /// Опитування — лише поки картинку видно: сховано системою, інший простір, сон екранів — жодного читання.
    func testNoPollingWhilePictureCannotChange() {
        let window = Offscreen()
        streamingCover(window)
        window.active = false
        window.above = [window.browser]
        window.appResignedActive()
        window.pass(3)
        XCTAssertEqual(display.applied, [2, 1])
        for hide in 0..<3 {
            switch hide {
            case 0: window.hiddenBySystem = true; window.appHiddenChanged()
            case 1: window.visibleSpace = false; window.spaceChanged()
            default: window.setScreensAsleep(true)
            }
            window.pass(1.1)
            let reads = window.coverReads
            for _ in 0..<30 { window.pass(1) }
            XCTAssertEqual(window.coverReads, reads, "\(hide): 30 с — без опитування")
            switch hide {
            case 0: window.hiddenBySystem = false; window.appHiddenChanged()
            case 1: window.visibleSpace = true; window.spaceChanged()
            default: window.setScreensAsleep(false)
            }
        }
        XCTAssertEqual(display.applied, [2, 1], "браузер лишився — «Більше місця»")
    }

    /// Пішли → повернулися → знову пішли за 2 с: перевірка, що прийшла зарано, планує залишок; режим повертається рівно
    /// раз, через 2 с від другого відходу. Власний простір (екран без вирізу).
    func testLeaveReturnLeaveInOwnSpace() {
        let window = Offscreen()
        window.at = 1
        streamingCover(window, .space)
        XCTAssertEqual(window.mode, .space)
        window.visibleSpace = false
        window.spaceChanged()
        window.pass(1)
        window.visibleSpace = true
        window.spaceChanged()
        window.pass(0.5)
        window.visibleSpace = false
        window.spaceChanged()
        window.pass(0.6)  // перша перевірка (2 с від першого відходу) — зарано для другого
        XCTAssertEqual(display.applied, [2])
        XCTAssertFalse(window.later.isEmpty, "залишок заплановано")
        window.pass(1.3)
        XCTAssertEqual(display.applied, [2], "ще 1,9 с від другого відходу")
        window.pass(0.2)
        XCTAssertEqual(display.applied, [2, 1], "рівно раз")
        window.pass(10)
        XCTAssertEqual(display.applied, [2, 1])
    }

    /// Під час відкладення: вимкнули налаштування, сеанс скінчився, блокування, вікно на іншому екрані — одразу.
    func testGraceIsCutShort() {
        for cut in 0..<4 {
            display.applied = []
            display.current = Display.scaled
            let window = Offscreen()
            streamingCover(window)
            window.visibleSpace = false
            window.spaceChanged()
            window.pass(0.5)
            XCTAssertEqual(display.applied, [2], "\(cut): ще чекаємо")
            switch cut {
            case 0: window.toggleDisplaySwitching(nil)
            case 1: window.show(.ended(.user), name: "ПК")
            case 2: window.setSystemAway(true)
            default:
                window.at = 1
                window.screensChanged()
            }
            XCTAssertEqual(display.applied, [2, 1], "\(cut): одразу")
            window.pass(5)
            XCTAssertEqual(display.applied, [2, 1], "\(cut): відкладена перевірка нічого не повторює")
            if cut == 0 { window.toggleDisplaySwitching(nil) }
            if cut == 2 { window.setSystemAway(false) }
            window.close()
        }
    }

    /// Сховала система (Dock, ⌘⌥H з іншої програми): через 2 с режим повертається; показала — 1:1. Перепідключення,
    /// поки сховано, режим не вмикає.
    func testHiddenBySystemAndReconnectWhileHidden() {
        let window = Offscreen()
        streamingCover(window)
        window.active = false
        window.hiddenBySystem = true
        window.appHiddenChanged()
        window.pass(2.1)
        XCTAssertEqual(display.applied, [2, 1])
        window.show(.waitingForVideo, name: "ПК")
        window.show(.streaming, name: "ПК")
        window.pass(5)
        XCTAssertEqual(display.applied, [2, 1], "перепідключилися схованими — не перемикаємо")
        window.hiddenBySystem = false
        window.appHiddenChanged()
        window.pass(0)
        XCTAssertEqual(display.applied, [2, 1], "показали, але попереду інша програма — чекаємо фокуса")
        window.active = true
        window.appBecameActive()
        XCTAssertEqual(display.applied, [2, 1, 2])
    }

    /// Екрани сплять: режим не чіпаємо; вікно переїхало на інший екран (монітор від’єднали) — старий повертаємо, а новий
    /// не перемикаємо в темряві, лише на пробудженні.
    func testScreensAsleep() {
        let window = Offscreen(), note = Notification(name: Notification.Name("тест"))
        streamingCover(window)
        window.setScreensAsleep(true)
        window.windowDidChangeOcclusionState(note)
        window.pass(60)
        XCTAssertEqual(display.applied, [2], "екрани сплять — режим лишається")
        window.at = 1
        window.screensChanged()
        XCTAssertEqual(display.applied, [2, 1], "старий екран — повернуто")
        window.pass(5)
        XCTAssertEqual(display.applied, [2, 1], "новий у темряві не перемикаємо")
        window.setScreensAsleep(false)
        XCTAssertEqual(display.applied, [2, 1, 2], "прокинулися — 1:1 на новому")
    }

    /// «Перемикати роздільність екрана Mac»: вимкнено — екран не чіпаємо; ввімкнули під час сеансу — перемикаємо.
    func testDisplaySwitchingSetting() {
        StreamWindow.captureDefaults.set(false, forKey: StreamWindow.switchDisplayKey)
        let window = Offscreen()
        var s = settings(.cover)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(display.applied, [])
        window.toggleDisplaySwitching(nil)
        XCTAssertEqual(display.applied, [2])
        window.toggleDisplaySwitching(nil)
        XCTAssertEqual(display.applied, [2, 1])
        XCTAssertNil(window.switchedDisplay)
    }

    func testFullScreenSwitchesDisplayToNativeAndBack() {
        let window = Offscreen(), note = Notification(name: Notification.Name("тест"))
        var s = settings(.cover)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        XCTAssertEqual(display.applied, [], "без картинки — нічого")
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(window.mode, .cover)
        XCTAssertEqual(display.applied, [2], "рідний 1280×832 HiDPI = 2560×1664 px")
        window.useClock()
        window.key = false
        window.windowDidResignKey(note)
        window.active = false
        window.appResignedActive()
        XCTAssertEqual(display.applied, [2], "фокус пішов (інший монітор, скриншот), картинку видно — екран не чіпаємо")
        window.visibleSpace = false
        window.spaceChanged()
        XCTAssertEqual(display.applied, [2], "пішли на інший простір — не одразу")
        window.pass(StreamWindow.displayGrace)
        XCTAssertEqual(display.applied, [2, 1], "інший простір — колишній «Більше місця»")
        window.visibleSpace = true
        window.spaceChanged()
        XCTAssertEqual(display.applied, [2, 1], "повернулися на простір, але MU Stream неактивна — чекаємо фокуса")
        window.active = true
        window.key = true
        window.windowDidBecomeKey(note)
        XCTAssertEqual(display.applied, [2, 1, 2], "фокус повернувся — 1:1")
        _ = window.handleKey(toggleChord())
        XCTAssertEqual(window.mode, .window)
        XCTAssertEqual(display.applied.last, 1, "вийшли з повного екрана")
        _ = window.handleKey(toggleChord())
        XCTAssertEqual(display.applied.last, 2)
        window.show(.waitingForVideo, name: "ПК")
        XCTAssertEqual(display.applied.last, 1, "перепідключення — без картинки")
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(display.applied.last, 2)
        window.show(.ended(.user), name: "ПК")
        XCTAssertEqual(display.applied.last, 1, "відключення")
        XCTAssertNil(window.switchedDisplay)
        window.show(.streaming, name: "ПК")
        window.restoreSessionHolds()
        XCTAssertEqual(display.applied.last, 1, "вихід із програми")
        window.windowDidBecomeKey(note)
        window.windowWillClose(note)
        XCTAssertEqual(display.applied.last, 1, "вікно закрито")
        XCTAssertEqual(display.applied.filter { $0 == 2 }.count, display.applied.filter { $0 == 1 }.count, "кожне перемикання повернуто: \(display.applied)")
    }

    /// У вікні, і коли екран уже дає стільки пікселів, скільки потік, — режим не чіпаємо.
    func testDisplayModeIsLeftAloneWhenNotNeeded() {
        let window = Offscreen()
        var s = settings(.window)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(display.applied, [], "звичайне вікно")
        let other = Offscreen()
        var full = settings(.cover)
        (full.width, full.height) = (3420, 2224)
        other.begin(name: "ПК", settings: full)
        other.show(.streaming, name: "ПК")
        XCTAssertEqual(display.applied, [], "3420×2224 у «Більше місця» — уже 1:1")
        let third = Offscreen()
        (full.width, full.height) = (1920, 1080)
        third.begin(name: "ПК", settings: full)
        third.show(.streaming, name: "ПК")
        XCTAssertEqual(display.applied, [], "режиму 1920×1080 px немає — роздільність людини, картинка масштабується")
    }

    func testScaleNote() {
        XCTAssertEqual(StreamWindow.scaleNote(surface: CGSize(width: 2560, height: 1664), stream: CGSize(width: 2560, height: 1664)), "")
        XCTAssertEqual(StreamWindow.scaleNote(surface: CGSize(width: 2560, height: 1663), stream: CGSize(width: 2560, height: 1664)), "", "пів пікселя пропорцій")
        XCTAssertEqual(StreamWindow.scaleNote(surface: CGSize(width: 3420, height: 2223), stream: CGSize(width: 2560, height: 1664)), "масштаб ×1,34")
        XCTAssertEqual(StreamWindow.scaleNote(surface: CGSize(width: 2100, height: 1365), stream: CGSize(width: 2560, height: 1664)), "масштаб ×0,82")
    }

    /// «Реальний розмір (1:1)»: піксель потоку — піксель екрана; не влазить — найбільше, що влазить, з тими ж пропорціями.
    func testActualSize() {
        let window = Offscreen()
        var s = settings(.window)
        (s.width, s.height) = (1920, 1080)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        window.actualSize(nil)
        let scale = window.backingScaleFactor, content = window.contentLayoutRect.size
        let visible = Offscreen.notched.visible
        if 1920 / scale <= visible.width, 1080 / scale <= visible.height - 40 {
            XCTAssertEqual(content.width * scale, 1920, accuracy: 0.5)
            XCTAssertEqual(content.height * scale, 1080, accuracy: 0.5)
        }
        XCTAssertTrue(visible.contains(window.frame), "\(window.frame)")
        XCTAssertEqual(content.width / content.height, 1920.0 / 1080, accuracy: 0.01)
        (s.width, s.height) = (7680, 4320)
        window.begin(name: "ПК", settings: s)
        window.actualSize(nil)
        XCTAssertTrue(visible.contains(window.frame), "не влазить — у межах екрана: \(window.frame)")
        XCTAssertEqual(window.contentLayoutRect.width / window.contentLayoutRect.height, 16.0 / 9, accuracy: 0.01)
    }

    /// Файли з Finder під керуванням Mac Utils: курсор ПК за мишею, спершу ввід, потім подія; кидок — лише після «приймаю».
    func testFilesDragAndDrop() throws {
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal))
        var clock = 100.0
        window.now = { clock }
        window.acceptsFiles = true
        window.onFiles = { event in
            switch event {
            case let .filesDrag(phase, count, point): journal.entries.append("drag \(phase.rawValue) \(count) \(point.map { "\($0.x),\($0.y)" } ?? "—")")
            case let .filesDropped(paths, point, truncated): journal.entries.append("dropped \(paths.count) \(point.map { "\($0.x),\($0.y)" } ?? "—") \(truncated)")
            default: journal.entries.append("\(event)")
            }
        }
        var s = settings(.window)
        (s.width, s.height) = (2560, 1600)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView } as? VideoView)
        view.layoutSubtreeIfNeeded()
        let files = [URL(fileURLWithPath: "/Volumes/Диск/Desktop/Звіт.xlsx"), URL(fileURLWithPath: "/Volumes/Диск/Desktop/Фото")]
        let centre = NSPoint(x: view.mapper.video.midX, y: view.mapper.video.midY)
        journal.entries = []
        XCTAssertEqual(window.dragFiles(.enter, files, at: centre), [])
        XCTAssertEqual(journal.entries, ["місце", "drag enter 2 1280,800"], "спершу курсор ПК, потім подія")
        XCTAssertFalse(window.dropFiles(files, at: centre), "Mac Utils ще не сказала «приймаю»")
        XCTAssertFalse(journal.entries.contains { $0.hasPrefix("dropped") })

        XCTAssertEqual(window.dragFiles(.enter, files, at: centre), [])
        window.filesTarget(on: true, text: "Відпустіть: 2 файли в «Звіти» на ПК")
        XCTAssertEqual(window.dropHint.text, "Відпустіть: 2 файли в «Звіти» на ПК")
        journal.entries = []
        XCTAssertEqual(window.dragFiles(.move, files, at: NSPoint(x: centre.x + 1, y: centre.y)), .copy)
        XCTAssertEqual(journal.entries, ["місце"], "курсор — завжди; подія — лише коли зсув ≥ 8 px і не частіше 5 разів на секунду")
        _ = window.dragFiles(.move, files, at: NSPoint(x: centre.x + 40, y: centre.y))
        XCTAssertEqual(journal.entries.last, "місце", "ще й 0,2 с не минуло")
        clock += 0.25
        _ = window.dragFiles(.move, files, at: NSPoint(x: centre.x + 40, y: centre.y))
        XCTAssertTrue(journal.entries.last?.hasPrefix("drag move 2 ") == true, "\(journal.entries)")
        journal.entries = []
        XCTAssertTrue(window.dropFiles(files, at: centre))
        XCTAssertEqual(journal.entries, ["місце", "dropped 2 1280,800 false"])
        XCTAssertNil(window.dropHint.text, "після кидка підказки немає")

        // Відвели назад до Finder: exit без точки, підказка зникає; target без перетягування — нічого.
        _ = window.dragFiles(.enter, files, at: centre)
        window.filesTarget(on: true, text: "…")
        journal.entries = []
        _ = window.dragFiles(.exit, [], at: .zero)
        XCTAssertEqual(journal.entries, ["drag exit 2 —"])
        XCTAssertNil(window.dropHint.text)
        window.filesTarget(on: true, text: "запізніле")
        XCTAssertNil(window.dropHint.text)

        // «Приймаю» прийшло, коли миша вже стоїть: періодичне оновлення без руху дає `.copy`, а вводу не дублює.
        _ = window.dragFiles(.enter, files, at: centre)
        journal.entries = []
        window.filesTarget(on: true, text: "Відпустіть")
        XCTAssertEqual(window.dragFiles(.move, files, at: centre), .copy)
        XCTAssertEqual(journal.entries, [], "миша стоїть — ні курсора, ні події")
        XCTAssertTrue(window.dropFiles(files, at: centre))

        // Mac Utils: «файли зараз недоступні» — кидок не приймається.
        _ = window.dragFiles(.enter, files, at: centre)
        window.filesTarget(on: false, text: "Файли зараз недоступні")
        XCTAssertEqual(window.dragFiles(.move, files, at: centre), [])
        XCTAssertFalse(window.dropFiles(files, at: centre))

        // Прогрес передачі на панелі; «Скасувати» — подія.
        window.filesProgress(text: "Фото.zip → «Звіти» · 2 з 3", fraction: 0.4, cancel: true)
        XCTAssertTrue(window.showsFilesProgress)
        journal.entries = []
        window.cancelFilesPressed()
        XCTAssertEqual(journal.entries, ["filesCancel"])
        window.filesProgress(text: nil, fraction: nil, cancel: false)
        XCTAssertFalse(window.showsFilesProgress)
    }

    /// Окрема MU Stream (без Mac Utils) файлів не приймає й подій не шле — лише підказка.
    func testFilesWithoutMacUtils() throws {
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal))
        window.onFiles = { journal.entries.append("\($0)") }
        window.begin(name: "ПК", settings: settings(.window))
        window.show(.streaming, name: "ПК")
        let files = [URL(fileURLWithPath: "/tmp/a.txt")]
        journal.entries = []
        XCTAssertEqual(window.dragFiles(.enter, files, at: NSPoint(x: 10, y: 10)), [])
        XCTAssertTrue(window.dropHint.text?.contains("Mac Utils") == true)
        XCTAssertFalse(window.dropFiles(files, at: NSPoint(x: 10, y: 10)))
        XCTAssertEqual(journal.entries, [])
    }

    func testCursorIsReleased() {
        func captured() -> Offscreen {
            let window = Offscreen()
            window.begin(name: "ПК", settings: settings(.cover))
            window.show(.streaming, name: "ПК")
            XCTAssertTrue(window.grabbed)
            return window
        }
        let note = Notification(name: Notification.Name("тест"))
        var window = captured()
        window.key = false
        window.windowDidResignKey(note)
        XCTAssertFalse(window.grabbed, "втрата фокуса")
        window.windowDidBecomeKey(note)
        XCTAssertFalse(window.grabbed)
        window.key = true
        window.windowDidBecomeKey(note)
        XCTAssertTrue(window.grabbed, "повернулися — гра далі")
        window.appResignedActive()
        XCTAssertFalse(window.grabbed, "⌥Tab чи ⌘Tab в іншу програму")
        window.active = false
        window.windowDidBecomeKey(note)
        XCTAssertFalse(window.grabbed, "програма ще не активна")
        window.active = true
        window.appBecameActive()
        XCTAssertTrue(window.grabbed)
        _ = window.handleKey(key(.keyDown, 12, [.control, .option, .shift]))
        XCTAssertFalse(window.grabbed, "⌃⌥⇧Q")
        window = captured()
        _ = window.handleKey(key(.keyDown, 4, .command))
        XCTAssertFalse(window.grabbed, "⌘H")
        window = captured()
        window.show(.ended(.host), name: "ПК")
        XCTAssertFalse(window.grabbed, "кінець сеансу")
        window.windowDidBecomeKey(note)
        XCTAssertFalse(window.grabbed, "без картинки не захоплює")
        window = captured()
        window.close()
        XCTAssertFalse(window.grabbed, "вікно закрито")
        window = captured()
        window.begin(name: "ПК", settings: settings(.cover))
        XCTAssertFalse(window.grabbed, "новий сеанс: до першої картинки курсор вільний")
    }

    /// Робочий стіл: у вікні — звичайний курсор, на весь екран (обидва способи) — захоплений, ⌃⌥⇧F назад — відпущений.
    func testCaptureFollowsFullScreen() {
        for (at, mode) in [(0, StreamSettings.WindowMode.cover), (1, .space)] {
            let window = Offscreen(), note = Notification(name: Notification.Name("тест"))
            window.at = at
            window.begin(name: "ПК", settings: settings(.window))
            window.show(.streaming, name: "ПК")
            window.windowDidBecomeKey(note)
            XCTAssertFalse(window.grabbed)
            window.toggleFullScreen(nil)
            XCTAssertEqual(window.mode, mode)
            XCTAssertTrue(window.grabbed, "вікно й так було ключовим — окремої події немає")
            _ = window.handleKey(toggleChord())
            XCTAssertEqual(window.mode, .window)
            XCTAssertFalse(window.grabbed, "⌃⌥⇧F")
            _ = window.handleKey(toggleChord())
            XCTAssertTrue(window.grabbed)
            window.slowExit = true
            window.toggleFullScreen(nil)
            if at == 1 {
                window.windowWillExitFullScreen(note)
                window.windowDidBecomeKey(note)
            }
            XCTAssertFalse(window.grabbed, "зелена кнопка чи меню; під час виходу з простору теж")
        }
    }

    /// Вікно лишається ключовим, але курсор потрібен macOS. Перший рух над картинкою захоплює знову.
    func testSystemGetsTheCursor() throws {
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal))
        window.begin(name: "ПК", settings: settings(.cover))
        window.show(.streaming, name: "ПК")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView })
        view.layoutSubtreeIfNeeded()
        func move() throws { view.mouseMoved(with: try mouseEvent(.mouseMoved, window, dx: 1, dy: 1)) }
        _ = window.handleKey(key(.keyDown, 13))  // W у грі
        journal.entries = []
        window.moves = 10
        window.checkMouse()
        XCTAssertTrue(window.grabbed)
        window.moves = 20
        window.checkMouse()
        XCTAssertFalse(window.grabbed, "рухи йдуть повз вікно")
        XCTAssertEqual(journal.entries, [], "сторож міг помилитися: W на ПК лишається натиснутою")
        try move()
        XCTAssertTrue(window.grabbed)
        window.moves = 30
        window.checkMouse()
        XCTAssertTrue(window.grabbed, "після повернення пропуски рахуються заново")

        window.overlays = [1]
        window.checkMouse()
        window.checkMouse()
        XCTAssertFalse(window.grabbed, "Mission Control або Центр сповіщень")
        try move()
        XCTAssertFalse(window.grabbed, "ще відкритий")
        window.overlays = []
        try move()
        XCTAssertFalse(window.grabbed, "список вікон ще не перечитано")
        window.checkMouse()
        window.checkMouse()
        try move()
        XCTAssertTrue(window.grabbed)

        window.spaceChanged()
        XCTAssertTrue(window.grabbed, "власний простір відкрили самі")
        window.visibleSpace = false
        window.spaceChanged()
        XCTAssertFalse(window.grabbed, "інший простір")
        _ = window.handleKey(mouseChord())
        XCTAssertFalse(window.grabbed, "увімкнене, але віддане macOS — ⌃⌥⇧M вимикає")
        _ = window.handleKey(mouseChord())
        XCTAssertTrue(window.grabbed, "ще раз — вмикає й захоплює")

        _ = window.handleKey(key(.keyDown, 13))  // ⌃⌥⇧M відпустив клавіші; знову W
        journal.entries = []
        window.systemNeedsCursor()
        XCTAssertFalse(window.grabbed, "екран заблоковано")
        XCTAssertEqual(journal.entries, ["-87"], "відпускання W прийде вже не до нас")
        window.screensChanged()
        window.windowDidBecomeKey(Notification(name: Notification.Name("тест")))
        XCTAssertFalse(window.grabbed, "під екраном блокування — лише рухом")
        window.key = false
        window.windowDidResignKey(Notification(name: Notification.Name("тест")))
        window.key = true
        try move()
        XCTAssertFalse(window.grabbed, "фокус забрали — чекаємо на нього, а не на рух")
    }

    /// Відданий курсор: таймер сторожа живе, поки курсор не відпустили зовсім.
    func testWatchStopsAfterRelease() {
        let window = Offscreen(), note = Notification(name: Notification.Name("тест"))
        window.begin(name: "ПК", settings: settings(.cover))
        window.show(.streaming, name: "ПК")
        XCTAssertTrue(window.isWatching)
        window.moves = 10
        window.checkMouse()
        window.moves = 20
        window.checkMouse()
        XCTAssertFalse(window.grabbed)
        XCTAssertTrue(window.isWatching, "чекаємо, коли закриють Mission Control")
        window.key = false
        window.windowDidResignKey(note)
        XCTAssertFalse(window.isWatching, "вибрали іншу програму")
        window.key = true
        window.windowDidBecomeKey(note)
        XCTAssertTrue(window.grabbed && window.isWatching)
        window.show(.ended(.host), name: "ПК")
        XCTAssertFalse(window.isWatching)
    }

    /// Клавішу відпустили в Mission Control: `keyUp` до нас не прийде, на ПК вона не має лишитися натиснутою.
    func testKeysLiftedWhileTheSystemHasTheCursor() {
        for keyStateWorks in [true, false] {
            let journal = Journal(), window = Offscreen(sender: Sink(journal: journal))
            window.down = keyStateWorks ? [13] : nil
            window.begin(name: "ПК", settings: settings(.cover))
            window.show(.streaming, name: "ПК")
            _ = window.handleKey(key(.keyDown, 13))
            journal.entries = []
            window.moves = 10
            window.checkMouse()
            window.moves = 20
            window.checkMouse()
            XCTAssertFalse(window.grabbed)
            window.checkMouse()
            XCTAssertEqual(journal.entries, [], "W ще тримають (або цього не видно)")
            window.down = keyStateWorks ? [] : nil
            window.checkMouse()
            XCTAssertEqual(journal.entries, keyStateWorks ? ["-87"] : [], "keyState без дозволу мовчить — нічого не відпускаємо")
            if !keyStateWorks {
                window.overlays = [1]
                window.checkMouse()
                window.checkMouse()
                XCTAssertEqual(journal.entries, ["-87"], "вікно накрите Mission Control — клавіатура однаково не в нас")
            }
        }
    }

    /// Кришку закрили з монітором, поки курсор під екраном блокування: спосіб показу не змінюється й мишу не захоплює.
    /// Перший рух над картинкою після розблокування — змінює й захоплює.
    func testScreensChangeWhileLocked() throws {
        let window = Offscreen()
        window.begin(name: "ПК", settings: settings(.space))
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(window.mode, .cover, "екран із вирізом")
        XCTAssertTrue(window.grabbed)
        window.systemNeedsCursor()
        let grabs = window.grabs
        (window.areas, window.at) = ([Offscreen.external], 0)
        window.screensChanged()
        XCTAssertEqual(window.mode, .cover, "поки курсор у macOS — не перемикаємо")
        XCTAssertFalse(window.grabbed)
        XCTAssertEqual(window.grabs, grabs, "курсор не ховали ні на мить")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView })
        view.mouseMoved(with: try mouseEvent(.mouseMoved, window, dx: 1, dy: 1))
        XCTAssertEqual(window.mode, .space, "монітор без вирізу — власний простір")
        XCTAssertTrue(window.grabbed)
    }

    /// У звичайному вікні курсор, відданий macOS, повертає клацання, а не рух: інакше його «засмоктує» дорогою до Dock.
    /// Захоплення — одне налаштування: вимкнене не вмикається ні повним екраном, ні поверненням фокуса (⌘Tab),
    /// ні після Mission Control, ні новим підключенням; ⌃⌥⇧M перемикає й зберігає (mustream-capture).
    func testCaptureSettingIsTheOnlySource() throws {
        let store = StreamWindow.captureDefaults
        store.set(false, forKey: StreamWindow.captureKey)
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal)), note = Notification(name: Notification.Name("тест"))
        window.begin(name: "ПК", settings: settings(.cover))
        window.show(.streaming, name: "ПК")
        XCTAssertFalse(window.grabbed, "повний екран сам захоплення не вмикає")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView })
        view.layoutSubtreeIfNeeded()
        view.mouseMoved(with: try mouseEvent(.mouseMoved, window, dx: 5, dy: 5))
        XCTAssertFalse(window.grabbed)

        // ⌘Tab в іншу програму й назад.
        window.active = false
        window.windowDidResignKey(note)
        window.active = true
        window.windowDidBecomeKey(note)
        XCTAssertFalse(window.grabbed, "повернення фокуса")

        // Mission Control: курсор і так у macOS; закрили — рух над картинкою не захоплює.
        window.overlays = [1]
        window.checkMouse()
        window.overlays = []
        window.checkMouse()
        view.mouseMoved(with: try mouseEvent(.mouseMoved, window, dx: 5, dy: 5))
        XCTAssertFalse(window.grabbed, "після Mission Control")

        // Вікно й назад на весь екран (⌃⌥⇧F).
        _ = window.handleKey(toggleChord())
        _ = window.handleKey(toggleChord())
        XCTAssertFalse(window.grabbed, "знову весь екран")

        // Перепідключення (зокрема з пресетом від Mac Utils).
        window.begin(name: "ПК", settings: settings(.space))
        window.show(.streaming, name: "ПК")
        XCTAssertFalse(window.grabbed, "нове підключення")

        // ⌃⌥⇧M вмикає й зберігає: далі все те саме вже захоплює.
        _ = window.handleKey(mouseChord())
        XCTAssertTrue(window.grabbed)
        XCTAssertTrue(store.bool(forKey: StreamWindow.captureKey))
        window.begin(name: "ПК", settings: settings(.cover))
        window.show(.streaming, name: "ПК")
        XCTAssertTrue(window.grabbed, "увімкнене — і після перепідключення")
        window.active = false
        window.windowDidResignKey(note)
        XCTAssertFalse(window.grabbed, "фокус пішов")
        window.active = true
        window.windowDidBecomeKey(note)
        XCTAssertTrue(window.grabbed, "повернувся — захоплює, бо увімкнено")

        // І вимикає та зберігає; нове вікно (новий запуск MU Stream) бере збережене.
        _ = window.handleKey(mouseChord())
        XCTAssertFalse(window.grabbed)
        XCTAssertEqual(store.object(forKey: StreamWindow.captureKey) as? Bool, false)
        let next = Offscreen(sender: Sink(journal: Journal()))
        next.begin(name: "ПК", settings: settings(.cover))
        next.show(.streaming, name: "ПК")
        XCTAssertFalse(next.grabbed)
        next.close()
        window.close()
    }

    func testWindowedReturnNeedsAClick() throws {
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal))
        window.begin(name: "ПК", settings: settings(.window))
        window.show(.streaming, name: "ПК")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView })
        view.layoutSubtreeIfNeeded()
        let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown))  // у вікні захоплення ввімкнене — захоплює клацання
        view.mouseUp(with: try event(.leftMouseUp))
        XCTAssertTrue(window.grabbed)
        window.systemNeedsCursor()
        view.mouseMoved(with: try event(.mouseMoved))
        XCTAssertFalse(window.grabbed)
        journal.entries = []
        view.mouseDown(with: try event(.leftMouseDown))
        XCTAssertTrue(window.grabbed)
        XCTAssertEqual(journal.entries, [], "клацання, що захопило, на ПК не йде")
    }

    /// Поки мишу захоплено, кнопки панелі недосяжні: замість них підказка. ⌃⌥⇧M повертає їх.
    func testPanelAfterRelease() throws {
        let window = Offscreen()
        window.begin(name: "ПК", settings: settings(.cover))
        window.show(.streaming, name: "ПК")
        let panel = try XCTUnwrap(window.contentView?.subviews.first { $0 is SessionPanel })
        func parts(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + parts($0) } }
        // «Скасувати» — рядка прогресу файлів, його видно лише під час передачі.
        let buttons = parts(panel).compactMap { $0 as? NSButton }.filter { $0.title != "Скасувати" }
        XCTAssertEqual(buttons.count, 3)
        XCTAssertTrue(buttons.allSatisfy(\.isHidden))
        XCTAssertTrue(parts(panel).contains { ($0 as? NSTextField)?.stringValue.contains("⌃⌥⇧M") == true })
        _ = window.handleKey(mouseChord())
        XCTAssertFalse(panel.isHidden)
        XCTAssertFalse(buttons.contains(where: \.isHidden))
        buttons.first { $0.title == "Захопити мишу" }?.performClick(nil)
        XCTAssertTrue(window.grabbed)
    }

    /// Режим 1:1 на весь екран (1280×832 pt замість 1710×1112 pt): точки більші в 1,34 раза — плашка на стільки ж
    /// менша, тож фізично та сама, і стоїть нижче вирізу цього режиму. Картинка — як і була, на весь екран 1:1.
    func testPanelKeepsItsSizeInNativeMode() throws {
        let window = Offscreen()
        var s = settings(.cover)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        XCTAssertEqual(display.applied, [2])
        XCTAssertEqual(window.panelScale, 1280.0 / 1710.0, accuracy: 0.001)
        window.areas[0] = Offscreen.native
        window.screensChanged()
        _ = window.handleKey(mouseChord())
        let panel = try XCTUnwrap(window.contentView?.subviews.first { $0 is SessionPanel } as? SessionPanel)
        XCTAssertFalse(panel.isHidden)
        XCTAssertEqual(panel.scale, 1280.0 / 1710.0, accuracy: 0.001)
        let usual = SessionPanel()
        func labels(_ view: NSView) -> [NSTextField] { view.subviews.flatMap { (($0 as? NSTextField).map { [$0] } ?? []) + labels($0) } }
        let name = try XCTUnwrap(labels(panel).first { $0.stringValue == "ПК" })
        XCTAssertEqual(try XCTUnwrap(name.font).pointSize, 12.5 * 1280 / 1710, accuracy: 0.01)
        XCTAssertEqual(panel.frame.height, usual.fittingSize.height * 1280 / 1710, accuracy: 2, "висота — як звична, помножена на масштаб")
        let content = try XCTUnwrap(window.contentView)
        XCTAssertEqual(window.frame.size, NSSize(width: 1280, height: 832))
        XCTAssertLessThanOrEqual(panel.frame.maxY, content.bounds.height - Offscreen.native.safeTop, "не налазить на виріз")
        XCTAssertEqual(panel.frame.midX, content.bounds.midX, accuracy: 1)
        let view = try XCTUnwrap(content.subviews.first { $0 is VideoView } as? VideoView)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.clip.frame, CGRect(x: 0, y: 0, width: 1280, height: 832), "картинка — на весь екран під вирізом, як і була")
        _ = window.handleKey(toggleChord())
        XCTAssertEqual(display.applied.last, 1, "вийшли з повного екрана — режим повернуто")
        XCTAssertEqual(window.panelScale, 1, "без перемикання — звичайний розмір")
    }

    /// Без перемикання (у вікні, вимкнене перемикання, екран уже 1:1) плашка звичайного розміру.
    func testPanelIsUsualWithoutSwitching() throws {
        let window = Offscreen()
        var s = settings(.window)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        _ = window.handleKey(mouseChord())
        _ = window.handleKey(mouseChord())
        let panel = try XCTUnwrap(window.contentView?.subviews.first { $0 is SessionPanel } as? SessionPanel)
        XCTAssertEqual(display.applied, [])
        XCTAssertEqual(panel.scale, 1)
        XCTAssertEqual(window.panelScale, 1)
    }

    /// У звичайному вікні мишу захоплює ⌃⌥⇧M, з першого разу. Після втрати фокуса — клацання, і саме воно на ПК не йде.
    func testWindowedCapture() throws {
        StreamWindow.captureDefaults.set(false, forKey: StreamWindow.captureKey)
        let journal = Journal(), window = Offscreen(sender: Sink(journal: journal)), note = Notification(name: Notification.Name("тест"))
        var game = settings(.window)
        game.app = "Гра"
        window.begin(name: "ПК", settings: game)
        window.show(.streaming, name: "ПК")
        window.windowDidBecomeKey(note)
        XCTAssertFalse(window.grabbed, "інакше не взятися за заголовок")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView })
        view.layoutSubtreeIfNeeded()
        let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        func click(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try click(.leftMouseDown))
        view.mouseUp(with: try click(.leftMouseUp))
        XCTAssertFalse(window.grabbed, "захоплення вимкнено — клацання йде на ПК, навіть для гри")
        _ = window.handleKey(mouseChord())
        XCTAssertTrue(window.grabbed, "перше ж ⌃⌥⇧M")
        XCTAssertTrue(StreamWindow.captureDefaults.bool(forKey: StreamWindow.captureKey), "і запам’ятало")
        window.windowDidResignKey(note)
        window.windowDidBecomeKey(note)
        XCTAssertFalse(window.grabbed)
        journal.entries = []
        view.mouseDown(with: try click(.leftMouseDown))
        view.mouseUp(with: try click(.leftMouseUp))
        XCTAssertTrue(window.grabbed)
        XCTAssertEqual(journal.entries, [])
        view.mouseDown(with: try click(.leftMouseDown))
        XCTAssertEqual(journal.entries, ["+left"])
        // Повний екран і назад: на весь екран захоплює сам, у вікні знову чекає на клацання.
        _ = window.handleKey(toggleChord())
        XCTAssertTrue(window.grabbed)
        _ = window.handleKey(toggleChord())
        XCTAssertFalse(window.grabbed)
    }

    /// Картинка займає вікно цілком (з точністю до пропорцій) у звичайному вікні, після захоплення миші й зміни розміру,
    /// і весь екран у режимі «поверх екрана». Розміри — як у користувача: 3420×2224 на екрані 1710×1112 з вирізом.
    func testPictureSize() throws {
        let window = Offscreen()
        var s = settings(.window)
        (s.width, s.height) = (3420, 2224)
        window.begin(name: "ПК", settings: s)
        window.show(.streaming, name: "ПК")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView } as? VideoView)
        func check(_ step: String) {
            window.contentView?.layoutSubtreeIfNeeded()
            let content = window.contentView!.bounds.size, video = view.clip.frame
            XCTAssertEqual(view.frame.size, content, step)
            XCTAssertGreaterThan(content.width, 590, step)
            XCTAssertEqual(video.width / video.height, 3420 / 2224, accuracy: 0.01, step)
            XCTAssertEqual(max(video.width / content.width, video.height / content.height), 1, accuracy: 0.002, "\(step): \(video) у \(content)")
            XCTAssertEqual(video.midX, content.width / 2, accuracy: 1, step)
            XCTAssertEqual(video.midY, content.height / 2, accuracy: 1, step)
        }
        check("звичайне вікно")
        XCTAssertEqual(window.contentAspectRatio, NSSize(width: 3420, height: 2224))
        _ = window.handleKey(mouseChord())  // захоплення ввімкнене, але курсор вільний — ⌃⌥⇧M вимикає
        _ = window.handleKey(mouseChord())  // і знову вмикає, захоплюючи
        XCTAssertTrue(window.grabbed)
        check("миша захоплена")
        window.setContentSize(NSSize(width: 900, height: 585))
        window.windowDidResize(Notification(name: Notification.Name("тест")))
        check("менше вікно")
        _ = window.handleKey(mouseChord())
        check("миша вільна")
        window.toggleFullScreen(nil)
        XCTAssertEqual(window.mode, .cover)
        XCTAssertEqual(window.frame, Offscreen.notched.frame)
        check("на весь екран")
        XCTAssertEqual(view.clip.frame.height, Offscreen.notched.frame.height, accuracy: 0.5, "під виріз")
        window.toggleFullScreen(nil)
        XCTAssertEqual(window.mode, .window)
        check("знову вікно")
    }

    /// Перемикачі вікон беруть `AXStandardWindow`; вікно без рамки macOS сама називає `AXUnknown`.
    func testFullScreenWindowIsInWindowSwitchers() {
        let window = Offscreen()
        window.begin(name: "ПК", settings: settings(.cover))
        XCTAssertEqual(window.mode, .cover)
        XCTAssertEqual(window.accessibilitySubrole(), .standardWindow)
        XCTAssertEqual(window.accessibilityRole(), .window)
        XCTAssertFalse(window.title.isEmpty)
        XCTAssertEqual(window.level, .normal)
        XCTAssertFalse(window.isExcludedFromWindowsMenu)
        XCTAssertTrue(window.collectionBehavior.isDisjoint(with: [.ignoresCycle, .transient, .stationary]))
        XCTAssertTrue(StreamWindow.coverOptions.isDisjoint(with: [.disableProcessSwitching, .disableHideApplication]), "⌘Tab працює")
    }

    /// Сховане вікно завершеного сеансу закрили, а програма стала активною ще до кінця виходу з простору.
    func testClosingAHiddenSpaceWindowLeavesItOnce() {
        let window = Offscreen()
        window.at = 1
        window.begin(name: "ПК", settings: settings(.space))
        window.show(.streaming, name: "ПК")
        _ = window.handleKey(key(.keyDown, 4, .command))
        window.show(.ended(.host), name: "ПК")
        (window.active, window.slowExit) = (true, true)
        let toggles = window.spaceToggles
        window.close()
        window.appBecameActive()
        window.makeKeyAndOrderFront(nil)
        XCTAssertEqual(window.spaceToggles, toggles + 1)
        window.space = false
        window.windowDidExitFullScreen(Notification(name: Notification.Name("тест")))
        XCTAssertFalse(window.isOpen)
    }

    private final class App: AppDelegate {
        var connects = 0
        var delivered: [(event: ControlEvent, session: Int?)] = []
        var sink: (any InputSink)?
        override func newStreamWindow() -> StreamWindow { sink.map { Offscreen(sender: $0) } ?? Offscreen() }
        override func deliver(_ event: ControlEvent, session: Int?) { delivered.append((event, session)) }
        override func unhideApp() {}
        override func activateApp() {}
        override func showConnect() { connects += 1 }
    }

    /// Dock, рядок меню, команда `show`: поточне вікно сеансу або вікно підключення, але не обидва.
    func testShowCurrent() throws {
        let app = App(arguments: []), window = try XCTUnwrap(app.streamWindow as? Offscreen)
        app.showCurrent()
        XCTAssertEqual(app.connects, 1)
        XCTAssertEqual(window.shown, 0)
        // Сеанс скінчився під ⌘H у власному просторі; показ приходить раніше, ніж програма стає активною, або пізніше.
        window.at = 1
        for showFirst in [true, false] {
            window.begin(name: "ПК", settings: settings(.space))
            XCTAssertEqual(window.mode, .space)
            window.show(.streaming, name: "ПК")
            _ = window.handleKey(key(.keyDown, 4, .command))
            window.show(.ended(.host), name: "ПК")
            let shown = window.shown
            window.active = true
            if showFirst { app.showCurrent(); window.appBecameActive() } else { window.appBecameActive(); app.showCurrent() }
            XCTAssertGreaterThan(window.shown, shown)
            XCTAssertEqual(window.mode, .window)
            XCTAssertEqual(app.connects, 1, "вікно підключення не вискакує поверх")
        }
        window.close()
        XCTAssertEqual(app.connects, 2, "закрили — назад до підключення")
        app.showCurrent()
        XCTAssertEqual(app.connects, 3)

        let controlled = App(arguments: ["--control"])
        controlled.showCurrent()
        XCTAssertEqual(controlled.connects, 0, "керує Mac Utils — свого вікна підключення немає")
    }

    /// Під керуванням Mac Utils: закрите вікно — `closed`; «Відключитися» — `disconnect-requested`, і лише якщо Mac Utils
    /// не відповіла (вікно відкрите, нового підключення немає) — відключитися самій. Події несуть номер сеансу.
    func testControlledEvents() async throws {
        let journal = Journal(), app = App(arguments: ["--control"])
        app.sink = Sink(journal: journal)
        let window = try XCTUnwrap(app.streamWindow as? Offscreen)
        app.disconnectFallback = 0.2
        app.run(.connect(host: "pc", settings: settings(.window), id: 7))
        // У тестах файла зв’язування немає (сеансу немає) — Mac Utils дізнається чому, а не чекає мовчки.
        let broken = StreamFailure.pairingStore(HostStore.defaultFilePath)
        XCTAssertEqual(app.delivered.map(\.event), [.notice(broken.message), .state(.ended(.failed(broken))), .closed],
                       "вікна немає — closed, щоб Mac Utils завершила процес")
        XCTAssertEqual(app.delivered.map(\.session), [7, 7, 7])
        XCTAssertTrue(broken.message.contains("~/Library/Application Support/MU Stream/pairing.json"), broken.message)
        window.begin(name: "ПК", settings: settings(.window))
        window.show(.streaming, name: "ПК")

        // Win+L — запасне блокування.
        app.run(.lock)
        XCTAssertEqual(journal.entries.suffix(4), ["+91", "+76", "-76", "-91"])

        app.disconnectPressed()
        XCTAssertEqual(app.delivered.last?.event, .disconnectRequested)
        XCTAssertEqual(app.delivered.last?.session, 7)
        XCTAssertTrue(window.isOpen, "спершу Mac Utils блокує Windows")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(window.isOpen, "Mac Utils мовчить — відключилися самі")
        XCTAssertEqual(app.delivered.last?.event, .closed)
        XCTAssertEqual(app.delivered.last?.session, 7)

        app.run(.lock)
        XCTAssertEqual(journal.entries.filter { $0 == "+91" }.count, 1, "без сеансу Win+L не надсилається")

        // Mac Utils відповіла новим підключенням — запасний шлях уже не спрацьовує; події — з новим номером.
        let next = App(arguments: ["--control"])
        next.disconnectFallback = 0.2
        let second = try XCTUnwrap(next.streamWindow as? Offscreen)
        next.run(.connect(host: "pc", settings: settings(.window), id: 8))
        second.begin(name: "ПК", settings: settings(.window))
        second.show(.streaming, name: "ПК")
        next.disconnectPressed()
        XCTAssertEqual(next.delivered.last?.session, 8)
        next.run(.connect(host: "pc", settings: settings(.window), id: 9))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(second.isOpen, "нове підключення — не відключатися")
        second.close()
        XCTAssertEqual(next.delivered.last?.event, .closed)
        XCTAssertEqual(next.delivered.last?.session, 9)

        // Без керування подій немає.
        let plain = App(arguments: [])
        plain.streamWindow.begin(name: "ПК", settings: settings(.window))
        plain.streamWindow.close()
        XCTAssertTrue(plain.delivered.isEmpty)
    }

    /// Під керуванням відкладений запуск (іде «Завершити сеанс на ПК») одразу підтверджується `checking` з номером
    /// сеансу: інакше Mac Utils за 15 с без подій вирішила б, що MU Stream не відповідає, і завершила б її (review15 п. 1).
    func testDeferredConnectIsAcknowledged() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mustream-ack-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let store = try HostStore(folder: folder)
        // Закритий порт: «Завершити» і відкладений запуск швидко отримають відмову, без мережі назовні.
        let pc = "127.0.0.1:1"
        try store.remember(try XCTUnwrap(HostAddress(pc)), certificate: "немає", name: "ПК")
        let app = App(arguments: ["--control"]), session = StreamSession(store: store)
        app.session = session
        session.quitOnHost(pc)
        app.run(.connect(host: pc, settings: settings(.window), id: 3))
        XCTAssertTrue(session.isStartPending, "«Завершити сеанс на ПК» ще йде")
        XCTAssertEqual(app.delivered.last?.event, .state(.checking))
        XCTAssertEqual(app.delivered.last?.session, 3)

        // Без відкладення — жодного зайвого `checking` від AppDelegate (стан повідомляє сам сеанс).
        var waited = 0
        while session.isStartPending || session.state.isActive, waited < 500 {
            try await Task.sleep(for: .milliseconds(20))
            waited += 1
        }
        XCTAssertFalse(session.isStartPending)
        let before = app.delivered.count
        app.run(.connect(host: "не адреса", settings: settings(.window), id: 4))
        XCTAssertEqual(app.delivered.count, before, "запуск не відкладено — AppDelegate нічого не додає")
        XCTAssertFalse(session.state.isActive)
    }

    /// Вікно підключення: список ПК, вибрано останній; параметри — свої в кожного; додати, перейменувати, видалити — у вікні.
    func testHostList() throws {
        let window = ConnectWindow()
        var list = SavedHosts()
        var work = settings(.window), games = settings(.cover)
        (work.fps, games.fps) = (60, 120)
        list.used("192.0.2.10", settings: work, at: Date(timeIntervalSince1970: 1_800_000_000))
        list.used("gaming-pc.example.ts.net", settings: games, at: Date(timeIntervalSince1970: 1_800_000_100))
        list.add("198.51.100.7", name: "Ноутбук у вітальні")
        list.rename("192.0.2.10", to: "Робочий ПК")
        window.show(list) { address in
            ConnectWindow.Pairing(paired: address != "198.51.100.7", date: nil, name: address.hasPrefix("gaming") ? "Ігровий ПК" : "ПК-1")
        }
        XCTAssertEqual(window.listedNames, ["Ігровий ПК", "Робочий ПК", "Ноутбук у вітальні"], "без своєї назви — та, що повідомив ПК")
        XCTAssertEqual(window.selectedAddress, "gaming-pc.example.ts.net", "вибраний — останній")
        XCTAssertEqual(window.chosen.fps, 120)
        let labels = window.contentView?.descendants(NSTextField.self).map(\.stringValue) ?? []
        XCTAssertEqual(labels.filter { $0 == "зв’язано" }.count, 2)
        XCTAssertEqual(labels.filter { $0 == "не зв’язано" }.count, 1)

        var connected: [(String, Int)] = []
        window.onConnect = { connected.append(($0, $1.fps)) }
        window.select(1)
        XCTAssertEqual(window.chosen.fps, 60, "параметри робочого")
        window.connectPressed()
        XCTAssertEqual(connected.map(\.0), ["192.0.2.10"])
        XCTAssertEqual(connected.last?.1, 60)

        // Перейменування в рядку: ↩ — зберегти; Esc — скасувати.
        var renamed: [String] = []
        window.onRename = { renamed.append("\($0)=\($1)") }
        window.beginRename()
        let field = try XCTUnwrap(window.renameField)
        field.stringValue = "Офіс"
        window.endRename(save: true)
        XCTAssertEqual(renamed, ["192.0.2.10=Офіс"])
        XCTAssertEqual(window.listedNames[1], "Офіс")
        window.beginRename()
        window.renameField?.stringValue = "Інше"
        window.endRename(save: false)
        XCTAssertEqual(window.listedNames[1], "Офіс")

        // Видалення: спершу підтвердження у вікні.
        var deleted: [String] = []
        window.onDelete = { deleted.append($0) }
        window.select(2)
        window.beginDelete()
        XCTAssertTrue(window.isConfirmingDelete)
        window.cancelDelete()
        XCTAssertEqual(deleted, [])
        window.beginDelete()
        XCTAssertTrue(window.contentView?.descendants(NSTextField.self).contains { $0.stringValue == "Видалити «Ноутбук у вітальні»?" } == true)
        window.confirmDelete()
        XCTAssertEqual(deleted, ["198.51.100.7"])
        XCTAssertEqual(window.listedNames, ["Ігровий ПК", "Офіс"])
        XCTAssertEqual(window.selectedAddress, "192.0.2.10")
        XCTAssertFalse(window.isConfirmingDelete)
    }

    /// «Додати ПК»: додає й одразу підключає з параметрами останнього; порожній список — одразу форма.
    func testAddHost() {
        let window = ConnectWindow()
        window.show(SavedHosts()) { _ in ConnectWindow.Pairing(paired: false, date: nil, name: "") }
        XCTAssertTrue(window.isAdding, "перший запуск — одразу «Додати ПК»")
        var added: [String] = [], connected: [(String, Int)] = []
        window.onAdd = { added.append("\($0)|\($1)") }
        window.onConnect = { connected.append(($0, $1.fps)) }
        window.confirmAdd(address: "не адреса", name: "")
        XCTAssertEqual(added, [], "не адреса — лишаємось у формі")
        XCTAssertTrue(window.isAdding)

        var list = SavedHosts()
        var games = settings(.window)
        games.fps = 120
        list.used("gaming-pc.example.ts.net", settings: games, at: Date())
        window.show(list) { _ in ConnectWindow.Pairing(paired: true, date: nil, name: "") }
        XCTAssertFalse(window.isAdding)
        window.beginAdd()
        window.confirmAdd(address: " 203.0.113.25 ", name: "Новий")
        XCTAssertEqual(added, ["203.0.113.25|Новий"])
        XCTAssertEqual(connected.first?.0, "203.0.113.25")
        XCTAssertEqual(connected.first?.1, 120, "новий ПК — з параметрами останнього")
    }

    func testDayLabels() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(ConnectWindow.day(now, now: now), "сьогодні")
        XCTAssertEqual(ConnectWindow.day(now - 86400, now: now), "учора")
        XCTAssertFalse(ConnectWindow.day(now - 86400 * 5, now: now).isEmpty)
    }

    /// Збережена роздільність, якої немає в списку (інший екран, старіша збірка), лишається вибраною.
    func testSavedSizeOutsideTheList() {
        let window = ConnectWindow()
        var saved = settings(.window)
        (saved.width, saved.height) = (3420, 2224)
        window.fill(host: "pc", settings: saved)
        XCTAssertEqual([window.chosen.width, window.chosen.height], [3420, 2224])
        (saved.width, saved.height) = (1920, 1080)
        window.fill(host: "pc", settings: saved)
        XCTAssertEqual([window.chosen.width, window.chosen.height], [1920, 1080])
    }

    /// «Авто» — типово; число в назві стежить за роздільністю й 4:4:4; свій вибір — до 150 Мбіт/с — зберігається.
    func testBitrateChoice() throws {
        let window = ConnectWindow()
        var saved = settings(.window)
        (saved.width, saved.height, saved.yuv444) = (2560, 1664, true)
        window.fill(host: "pc", settings: saved)
        XCTAssertFalse(window.chosen.customBitrate)
        XCTAssertEqual(window.chosen.bitrate(), 90000)
        let menu = try XCTUnwrap(window.contentView?.descendants(NSPopUpButton.self).first { $0.itemTitles.first?.hasPrefix("Авто —") == true })
        XCTAssertEqual(menu.itemTitles.first, "Авто — 90 Мбіт/с")
        XCTAssertTrue(menu.itemTitles.suffix(3) == ["100 Мбіт/с", "120 Мбіт/с", "150 Мбіт/с"], "\(menu.itemTitles)")
        menu.selectItem(withTitle: "120 Мбіт/с")
        XCTAssertEqual([window.chosen.bitrate()], [120_000])
        XCTAssertTrue(window.chosen.customBitrate)
        saved.customBitrate = true
        saved.bitrateKbps = 20000
        window.fill(host: "pc", settings: saved)
        XCTAssertEqual(menu.titleOfSelectedItem, "20 Мбіт/с")
        XCTAssertEqual(window.chosen.bitrate(), 20000)
    }

    func testShowingTheWindowClearsHidden() {
        let window = Offscreen()
        window.begin(name: "ПК", settings: settings(.cover))
        window.show(.streaming, name: "ПК")
        _ = window.handleKey(key(.keyDown, 4, .command))
        window.makeKeyAndOrderFront(nil)  // рядок меню, команда `show`
        let shown = window.shown
        window.active = true
        window.appBecameActive()
        XCTAssertEqual(window.shown, shown)
    }

    func testLeavingFullScreenAfterTheSession() throws {
        let window = Offscreen()
        var closed = 0
        window.onClose = { closed += 1 }
        window.begin(name: "ПК", settings: settings(.cover))
        window.show(.ended(.failed(.noVideo)), name: "ПК")
        XCTAssertTrue(window.handleKey(toggleChord()))
        XCTAssertEqual(window.mode, .window)
        XCTAssertFalse(window.bars)
        XCTAssertTrue(window.handleKey(toggleChord()))
        XCTAssertEqual(window.mode, .cover)
        XCTAssertFalse(window.handleKey(key(.keyDown, 13, .command)), "⌘W іде в меню")
        let item = try XCTUnwrap(AppDelegate.menu().items.last?.submenu?.items.first { $0.keyEquivalent == "w" })
        XCTAssertTrue(window.validateMenuItem(item))
        window.performClose(nil)
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(window.mode, .window)
        XCTAssertFalse(window.bars)
    }

    /// Значок у Dock і в ⌘Tab: програма звичайна, а не фонова; значок і меню є.
    func testAppIsInTheDock() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "Info.plist"))
        let info = try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertNil(info["LSUIElement"])
        XCTAssertNil(info["LSBackgroundOnly"])
        XCTAssertEqual(info["NSPrefersDisplaySafeAreaCompatibilityMode"] as? Bool, false)
        let icon = try XCTUnwrap(info["CFBundleIconFile"] as? String)
        XCTAssertNotNil(NSImage(contentsOf: root.appending(path: "Resources/\(icon).icns")))
        let main = try String(contentsOf: root.appending(path: "Sources/MUStream/main.swift"), encoding: .utf8)
        XCTAssertTrue(main.contains("setActivationPolicy(.regular)"))
        XCTAssertEqual(AppDelegate.menu().items.compactMap(\.submenu).count, 3)
    }

    private final class Journal: @unchecked Sendable { var entries: [String] = [], positions: [PointerMapper.Position] = [] }

    private struct Sink: InputSink {
        let journal: Journal
        func send(_ key: PCKey, down: Bool) { journal.entries.append((down ? "+" : "-") + "\(key.vk)") }
        func move(_ p: PointerMapper.Position) { journal.entries.append("місце"); journal.positions.append(p) }
        func move(dx: Int16, dy: Int16) { journal.entries.append("зсув \(dx),\(dy)") }
        func button(_ button: InputSender.Button, down: Bool) { journal.entries.append((down ? "+" : "-") + "\(button)") }
        func scroll(x: Int16, y: Int16) {}
    }

    private final class Link: StreamLink {
        let journal: Journal
        init(_ journal: Journal) { self.journal = journal }
        func start(host: HostAddress, info: ServerInfo, rtsp: String?, settings: StreamSettings, key: Data, iv: Data,
                   onFrame: @escaping @Sendable (CMSampleBuffer) -> Void, onEvent: @escaping @Sendable (StreamConnection.Event) -> Void) {
            onEvent(.stage("тест")); onEvent(.connected); onEvent(.firstFrame)
        }
        func stop(_ done: (@Sendable () -> Void)?) { journal.entries.append("stop"); done?() }
        func waitUntilStopped(seconds: Double) {}
        func snapshot() -> StreamStats? { nil }
    }

    /// Тримали Shift і кнопку миші, а сеанс завершили не клавішами (панель, рядок меню, вихід, сон): ПК дізнається про відпускання до зупинки.
    func testHeldKeysAndButtonsAreReleasedBeforeTheStop() async throws {
        let host = try XCTUnwrap(fake_host_start("0000")), folder = FileManager.default.temporaryDirectory.appending(path: "mustream-\(UUID().uuidString)")
        defer { fake_host_stop(host); try? FileManager.default.removeItem(at: folder) }
        let journal = Journal(), window = StreamWindow(sender: Sink(journal: journal))
        let session = StreamSession(store: try HostStore(folder: folder), link: Link(journal))
        window.releaseInputBeforeStop(of: session)
        let live = expectation(description: "картинка")
        session.onState = { state in
            window.show(state, name: "ПК")
            if case let .pairing(pin) = state { fake_host_set_pin(host, pin); fake_host_hold_pairing(host, false) }
            if state == .streaming { live.fulfill() }
        }
        fake_host_hold_pairing(host, true)
        session.start(host: "127.0.0.1:\(fake_host_http_port(host))", settings: StreamSettings())
        await fulfillment(of: [live], timeout: 10)

        XCTAssertTrue(window.handleKey(key(.flagsChanged, 56, .shift)))
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView })
        view.layoutSubtreeIfNeeded()
        let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        view.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: .shift, timestamp: 0, windowNumber: 0,
                                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        XCTAssertEqual(journal.entries, ["+\(PCKey.shift.vk)", "місце", "+left"])
        journal.entries = []
        session.stop()
        XCTAssertEqual(journal.entries, ["-\(PCKey.shift.vk)", "-left", "stop"])
    }

    /// Mac Utils перестала читати канал: вікно не чекає, стани доходять, статистика пропускається.
    func testControlOutputDoesNotBlock() throws {
        let pipe = Pipe(), output = ControlOutput(pipe.fileHandleForWriting), started = Date()
        for _ in 0..<5000 { output.send(.stats(StreamStats())) }
        for _ in 0..<900 { output.send(.state(.streaming)) }
        output.flush(seconds: 0.1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        output.send(.state(.ended(.user)))
        var read = Data()
        let last = Data(#""state":"ended"}"#.utf8) + Data([0x0A])
        while read.range(of: last) == nil { read += pipe.fileHandleForReading.availableData }
        let lines = read.split(separator: 0x0A).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(lines.filter { $0.contains(#""state":"streaming""#) }.count, 900)
        XCTAssertLessThan(lines.count, 5000)
    }

    /// MUSTREAM_SNAPSHOTS=<папка> — зберегти вигляд вікон у PNG.
    func testSnapshots() throws {
        guard let folder = ProcessInfo.processInfo.environment["MUSTREAM_SNAPSHOTS"] else { throw XCTSkip("лише за запитом") }
        func save(_ view: NSView, _ name: String) throws {
            view.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: URL(filePath: folder).appending(path: name + ".png"))
        }
        let connect = ConnectWindow()
        var list = SavedHosts()
        let now = Date()
        list.used("gaming-pc.example.ts.net", settings: StreamSettings(), at: now - 86400)
        list.used("192.0.2.10", settings: StreamSettings(), at: now)
        list.add("198.51.100.7", name: "Ноутбук у вітальні")
        list.rename("192.0.2.10", to: "Робочий ПК")
        list.rename("gaming-pc.example.ts.net", to: "Ігровий ПК")
        connect.show(list) { ConnectWindow.Pairing(paired: $0 != "198.51.100.7", date: now - 3 * 86400, name: "") }
        try save(XCTUnwrap(connect.contentView), "connect")
        connect.beginDelete()
        try save(XCTUnwrap(connect.contentView), "connect-delete")
        connect.cancelDelete()
        connect.select(1)
        connect.beginRename()
        try save(XCTUnwrap(connect.contentView), "connect-rename")
        connect.endRename(save: false)
        connect.beginAdd()
        try save(XCTUnwrap(connect.contentView), "connect-add")
        for (name, state) in [("pairing", SessionState.pairing(pin: "4816")), ("connecting", .connecting(stage: "RTSP")), ("failed", .ended(.failed(.noVideo))), ("streaming", .streaming)] {
            let window = StreamWindow()
            window.setContentSize(NSSize(width: 900, height: 560))
            window.show(state, name: "Мій ПК")
            var stats = StreamStats()
            (stats.fps, stats.rttMs) = (60, 24)
            window.show(stats)
            try save(XCTUnwrap(window.contentView), name)
        }
        // Плашка на весь екран у режимі 1:1 (1280×832 pt) — було (звичний розмір у більших точках) і стало (фізично
        // та сама, що й у 1710×1112 pt). Для порівняння — звичний режим екрана без перемикання.
        let native = Offscreen()
        var s = settings(.cover)
        (s.width, s.height) = (2560, 1664)
        native.begin(name: "PTAH", settings: s)
        native.show(.streaming, name: "PTAH")
        native.areas[0] = Offscreen.native
        native.screensChanged()
        var stats = StreamStats()
        (stats.fps, stats.rttMs) = (40, 19)
        native.show(stats)
        _ = native.handleKey(mouseChord())
        let content = try XCTUnwrap(native.contentView)
        try save(content, "overlay-after-1280")
        let panel = try XCTUnwrap(content.subviews.first { $0 is SessionPanel } as? SessionPanel)
        panel.scale = 1
        let size = panel.fittingSize
        panel.frame = NSRect(x: ((content.bounds.width - size.width) / 2).rounded(), y: content.bounds.height - size.height - 10 - Offscreen.native.safeTop,
                             width: size.width, height: size.height)
        try save(content, "overlay-before-1280")
        let usual = Offscreen()
        (s.width, s.height) = (3420, 2224)  // уже 1:1 у 1710×1112 pt: екран не перемикається
        usual.begin(name: "PTAH", settings: s)
        usual.show(.streaming, name: "PTAH")
        usual.show(stats)
        // Кнопки видно, лише поки мишу не захоплено — як у кадрі 1:1 вище.
        _ = usual.handleKey(mouseChord())
        if usual.grabbed { _ = usual.handleKey(mouseChord()) }
        try save(XCTUnwrap(usual.contentView), "overlay-usual-1710")
        try cropSnapshots(folder)
    }

    /// Етап 0, PNG: тестовий «стіл ПК» 2560×1664 з «вікном програми» — увесь стіл і лише область вікна.
    /// Знімок шарів (`render(in:)`): картинка потоку — шар, `cacheDisplay` її не малює.
    private func cropSnapshots(_ folder: String) throws {
        let desk = try XCTUnwrap(Self.testDesk())
        let window = Offscreen()
        var s = settings(.window)
        (s.width, s.height) = (2560, 1664)
        window.begin(name: "PTAH", settings: s)
        window.setContentSize(NSSize(width: 960, height: 624))
        window.show(.streaming, name: "PTAH")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView } as? VideoView)
        let picture = CALayer()
        picture.contents = desk
        picture.contentsGravity = .resize
        view.video.addSublayer(picture)
        func render(_ name: String) throws {
            view.layoutSubtreeIfNeeded()
            picture.frame = view.video.bounds
            let size = view.bounds.size, scale: CGFloat = 2
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
            context.scaleBy(x: scale, y: scale)
            if view.layer?.isGeometryFlipped == true {
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 1, y: -1)
            }
            try XCTUnwrap(view.layer).render(in: context)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(filePath: folder).appending(path: name + ".png"))
        }
        try render("crop-before-desk")
        XCTAssertNil(window.showArea("MU-AREA x=640 y=120 w=1280 h=900 screen=2560x1664 monitor=1"))
        try render("crop-after-area")
        // Рядок із кнопками поверх картинки (саму картинку `cacheDisplay` не малює — тло чорне).
        view.onHover?(NSPoint(x: 200, y: 1), false)
        let frameView = try XCTUnwrap(window.contentView?.superview)
        frameView.layoutSubtreeIfNeeded()
        let strip = try XCTUnwrap(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
        frameView.cacheDisplay(in: frameView.bounds, to: strip)
        try XCTUnwrap(strip.representation(using: .png, properties: [:])).write(to: URL(filePath: folder).appending(path: "crop-titlebar.png"))
    }

    /// Стіл ПК: сітка, «вікно програми» 1280×900 у (640, 120) з рамкою й заголовком, «меню» під ним, мітки в кутах вікна.
    private static func testDesk() -> CGImage? {
        let w = 2560, h = 1664
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Координати ПК: y згори — перевертаємо контекст.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(CGColor(red: 0.12, green: 0.32, blue: 0.55, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.15))
        for x in stride(from: 0, to: w, by: 80) { ctx.stroke(CGRect(x: x, y: 0, width: 0, height: h)) }
        for y in stride(from: 0, to: h, by: 80) { ctx.stroke(CGRect(x: 0, y: y, width: w, height: 0)) }
        ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.12, alpha: 1))
        ctx.fill(CGRect(x: 0, y: h - 96, width: w, height: 96))  // панель задач
        let app = CGRect(x: 640, y: 120, width: 1280, height: 900)
        ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.94, alpha: 1))
        ctx.fill(app)
        ctx.setFillColor(CGColor(red: 0.85, green: 0.45, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: app.minX, y: app.minY, width: app.width, height: 64))  // заголовок
        ctx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: app.minX + 120, y: app.minY + 64, width: 360, height: 420))  // меню
        ctx.setFillColor(CGColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1))
        for corner in [CGPoint(x: app.minX, y: app.minY), CGPoint(x: app.maxX - 24, y: app.minY), CGPoint(x: app.minX, y: app.maxY - 24), CGPoint(x: app.maxX - 24, y: app.maxY - 24)] {
            ctx.fill(CGRect(origin: corner, size: CGSize(width: 24, height: 24)))  // мітки кутів: мають бути видні цілком
        }
        return ctx.makeImage()
    }
}

private extension NSView {
    func descendants<T: NSView>(_: T.Type) -> [T] { subviews.flatMap { (($0 as? T).map { [$0] } ?? []) + $0.descendants(T.self) } }
}
