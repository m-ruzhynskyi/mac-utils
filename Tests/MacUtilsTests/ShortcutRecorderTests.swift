import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import MUCore
@testable import MUDesign

/// Запись сочетания не должна пережить своё окно: пока она идёт, сочетание снято (`suspend(true)`), и если окно настроек
/// закрыть, не дописав, функция молчала бы до перезапуска. Окно настроек при закрытии не освобождается — как здесь.
@MainActor
final class ShortcutRecorderTests: XCTestCase {
    func testClosingWindowEndsRecordingAndGivesHotKeyBack() throws {
        try checkRecordingEnds("окно закрыли") { $0.close() }
    }

    /// Окно осталось на виду, но щёлкнули в другую программу. Настоящую активность не трогаем: шлём то же уведомление.
    func testInactiveVisibleWindowEndsRecordingAndGivesHotKeyBack() throws {
        try checkRecordingEnds("окно неактивно") { window in
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            XCTAssertTrue(window.isVisible)
        }
    }

    private func checkRecordingEnds(_ what: String, _ end: (NSWindow) -> Void) throws {
        var calls: [Bool] = []
        let size = NSSize(width: 300, height: 80)
        let combo = LayoutHotKey(keyCode: kVK_ANSI_P, modifiers: controlKey | optionKey)
        let host = NSHostingView(rootView: ShortcutRecorder(hotKey: combo, suspend: { calls.append($0) }, onChange: { _ in
            XCTFail("сочетание не меняли")
        }).frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = VisibleWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer {
            window.contentView = nil
            window.close()
        }
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: size.width / 2, y: size.height / 2), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(calls, [true], "запись началась, сочетание снято")
        XCTAssertTrue(ShortcutRecording.isActive)

        // Чужое окно запись не обрывает.
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: NSWindow())
        XCTAssertEqual(calls, [true])

        end(window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(calls, [true, false], "\(what) — сочетание снова стоит")
        XCTAssertFalse(ShortcutRecording.isActive)
    }
}

/// Окно за пределами экрана macOS считает закрытым другими окнами; здесь оно «видно», пока открыто.
private final class VisibleWindow: NSWindow {
    override var occlusionState: NSWindow.OcclusionState { isVisible ? [.visible] : [] }
}
