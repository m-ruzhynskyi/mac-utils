import AppKit
import SwiftUI
import XCTest
import MUCore
@testable import MacUtils
@testable import MUWindowSnap

/// «Окно поверх всех»: чьё окно закрепляется и нажимается ли строка в панели (pin-nothing: строка была просто текстом).
@MainActor
final class WindowPinTests: XCTestCase {
    func testHotKeyPinsFrontApp() {
        XCTAssertEqual(WindowPin.target(front: 10, own: 1, last: 20, fromPanel: false), .app(10))
    }

    func testOwnWindowInFrontIsNamedNotSwapped() {
        XCTAssertEqual(WindowPin.target(front: 1, own: 1, last: 20, fromPanel: false), .ownWindow)
        XCTAssertEqual(WindowPin.target(front: nil, own: 1, last: 20, fromPanel: false), WindowPin.Target.none)
    }

    func testPanelPinsAppThatWasInFront() {
        XCTAssertEqual(WindowPin.target(front: 1, own: 1, last: 20, fromPanel: true), .app(20))
        XCTAssertEqual(WindowPin.target(front: 1, own: 1, last: nil, fromPanel: true), WindowPin.Target.none)
        // Панель закрылась, и программа успела вернуться вперёд.
        XCTAssertEqual(WindowPin.target(front: 30, own: 1, last: 20, fromPanel: true), .app(30))
    }

    /// Щелчок по строке «Окна поверх всех» вызывает закрепление. Окно — далеко за краем экрана, события — только ему.
    func testPanelRowIsClickable() throws {
        var calls = 0
        let size = NSSize(width: 460, height: 320)
        let host = NSHostingView(rootView: WindowsQuick(pinWindow: { calls += 1 })
            .environment(\.controlActiveState, .key)
            .frame(width: size.width, height: size.height, alignment: .top))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        // По пути щелчок попадает в соседние переключатели: их значения (в домене тестов) возвращаем.
        let keys = [Pref.switcher, Pref.windowSnap, Pref.appVolume]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) } }
        // Строку ищем сверху вниз, чтобы не зависеть от высоты строк и языка.
        for offset in stride(from: CGFloat(4), to: size.height, by: 8) where calls == 0 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 90, y: size.height - offset), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(calls, 1)
    }
}
