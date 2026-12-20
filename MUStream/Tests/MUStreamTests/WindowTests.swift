import AppKit
import MUStreamCore
import XCTest
@testable import MUStream

/// Вікна створюються, але на екран не виводяться.
@MainActor
final class WindowTests: XCTestCase {
    private func key(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                         isARepeat: false, keyCode: code)!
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
        connect.fill(host: "Мій-ПК", settings: StreamSettings())
        try save(XCTUnwrap(connect.contentView), "connect")
        for (name, state) in [("pairing", SessionState.pairing(pin: "4816")), ("connecting", .connecting(stage: "RTSP")), ("failed", .ended(.failed(.noVideo))), ("streaming", .streaming)] {
            let window = StreamWindow()
            window.setContentSize(NSSize(width: 900, height: 560))
            window.show(state, name: "Мій ПК")
            var stats = StreamStats()
            (stats.fps, stats.rttMs) = (60, 24)
            window.show(stats)
            try save(XCTUnwrap(window.contentView), name)
        }
    }
}
