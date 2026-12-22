import AppKit
import SwiftUI
import XCTest
import MUCore
@testable import MacUtils
@testable import MUWindowSnap

/// «Окно поверх всех»: чьё окно закрепляется, открепление и строка в панели (pin-nothing, ревью #349).
/// Настоящих программ, захвата экрана и фокуса тесты не трогают: всё через `WindowPin.System`.
@MainActor
final class WindowPinTests: XCTestCase {
    private let own: pid_t = 1, safari: pid_t = 20, telegram: pid_t = 30

    /// Подменный экран: кто впереди, открыто ли своё окно, у каждой программы одно окно с номером = pid.
    private final class Desk {
        var front: pid_t?
        var ownWindow = false
        var activated: [pid_t] = []
    }

    private func make(_ desk: Desk) -> WindowPin {
        var system = WindowPin.System()
        var asked: pid_t = 0
        system.frontPID = { desk.front }
        system.ownWindowVisible = { desk.ownWindow }
        system.app = { asked = $0; return .current }
        system.activate = { _ in desk.activated.append(asked); desk.front = asked }
        system.focusedWindow = { (AXUIElementCreateSystemWide(), CGWindowID($0)) }
        system.canCapture = { true }
        system.start = { _ in }
        return WindowPin(system: system, own: own)
    }

    /// Панель открылась: до этого запомнили цель, теперь впереди Mac Utils.
    private func openPanel(_ pin: WindowPin, _ desk: Desk) {
        pin.panelWillOpen()
        desk.front = own
    }

    // MARK: Закрепление и открепление

    func testPinnedFromPanelIsUnpinnedByHotKey() {
        let desk = Desk(), pin = make(desk)
        desk.front = safari
        openPanel(pin, desk)
        pin.toggleFocused(fromPanel: true)
        XCTAssertEqual(pin.pins.map(\.windowID), [CGWindowID(safari)])
        XCTAssertEqual(desk.activated, [safari], "фокус вернулся программе")
        pin.toggleFocused()
        XCTAssertTrue(pin.pins.isEmpty, "⌃⌥P открепляет")
    }

    func testHotKeyPinsFrontAppAndKeepsFocus() {
        let desk = Desk(), pin = make(desk)
        desk.front = telegram
        pin.toggleFocused()
        XCTAssertEqual(pin.pins.map(\.windowID), [CGWindowID(telegram)])
        XCTAssertTrue(desk.activated.isEmpty)
    }

    func testOwnWindowBeforePanelIsNotReplacedByAnotherApp() {
        let desk = Desk(), pin = make(desk)
        desk.front = safari
        openPanel(pin, desk)
        // Потом открыли редактор Mac Utils, а из него — панель.
        desk.ownWindow = true
        openPanel(pin, desk)
        XCTAssertEqual(pin.origin.beforePanel, .ownWindow)
        pin.toggleFocused(fromPanel: true)
        XCTAssertTrue(pin.pins.isEmpty)
        XCTAssertTrue(desk.activated.isEmpty)
    }

    // MARK: Память о программах

    func testPanelClosedWithoutActionStillFindsApp() {
        var origin = PinOrigin(own: own)
        origin.activated(safari, isRegular: true)
        origin.panelWillOpen(front: safari, ownWindowVisible: false)
        XCTAssertEqual(origin.target(front: own, ownWindowVisible: false, fromPanel: false), .app(safari))
        origin.panelWillOpen(front: own, ownWindowVisible: false)
        XCTAssertEqual(origin.target(front: own, ownWindowVisible: false, fromPanel: true), .app(safari), "панель открыли ещё раз")
        XCTAssertEqual(origin.target(front: own, ownWindowVisible: true, fromPanel: false), .ownWindow)
        XCTAssertEqual(origin.target(front: nil, ownWindowVisible: false, fromPanel: false), PinOrigin.Target.none)
    }

    func testTracksOnlyOrdinaryOtherApps() {
        var origin = PinOrigin(own: own)
        origin.activated(safari, isRegular: true)
        origin.activated(own, isRegular: true)
        origin.activated(77, isRegular: false)
        XCTAssertEqual(origin.lastApp, safari, "сам Mac Utils и фоновые службы не в счёт")
        // Окно инструментов открыто; сходили в Telegram и вернулись.
        origin.activated(telegram, isRegular: true)
        XCTAssertEqual(origin.target(front: own, ownWindowVisible: true, fromPanel: true), .app(telegram))
        origin.terminated(telegram)
        XCTAssertEqual(origin.target(front: own, ownWindowVisible: true, fromPanel: true), PinOrigin.Target.none)
        XCTAssertNil(origin.lastApp)
    }

    // MARK: Строка в панели

    /// Настоящее действие строки, без подмены: щелчок → закреплено окно программы, бывшей до панели.
    func testPanelRowPinsAppBeforePanel() throws {
        let desk = Desk(), pin = make(desk)
        desk.front = safari
        openPanel(pin, desk)
        try clickRows(pin, enabled: true)
        XCTAssertEqual(pin.pins.map(\.windowID), [CGWindowID(safari)])
    }

    func testNoPanelRowWhenFeatureIsOff() throws {
        let desk = Desk(), pin = make(desk)
        desk.front = safari
        openPanel(pin, desk)
        try clickRows(pin, enabled: false)
        XCTAssertTrue(pin.pins.isEmpty)
        XCTAssertTrue(desk.activated.isEmpty)
    }

    /// Щёлкает по карточке сверху вниз, пока что-нибудь не закрепится. Окно — далеко за краем экрана, события — только ему.
    private func clickRows(_ pin: WindowPin, enabled: Bool) throws {
        // Свои настройки на каждый вызов: щелчки попадают и в соседние переключатели, а тесты идут параллельными процессами.
        let suite = "WindowPinTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(enabled, forKey: Pref.windowPin)

        let size = NSSize(width: 460, height: 320)
        let host = NSHostingView(rootView: WindowsQuick(pin: pin)
            .defaultAppStorage(defaults)
            .environment(\.controlActiveState, .key)
            .frame(width: size.width, height: size.height, alignment: .top))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        for offset in stride(from: CGFloat(4), to: size.height, by: 16) where pin.pins.isEmpty {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 90, y: size.height - offset), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            // Панель закрывается 0,25 с, потом — действие.
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        }
    }
}
