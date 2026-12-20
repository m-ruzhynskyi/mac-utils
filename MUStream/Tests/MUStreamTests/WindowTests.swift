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

    /// Вікно займає екран разом зі смугою вирізу, картинка — все вікно. Лише геометрія: на екран вікно не виводиться.
    func testFullScreenCoversTheNotch() throws {
        XCTAssertTrue(StreamWindow.needsCover(safeTop: 37.5), "власний простір macOS під виріз не заходить")
        XCTAssertFalse(StreamWindow.needsCover(safeTop: 0))
        guard let screen = NSScreen.main else { throw XCTSkip("немає екрана") }
        let window = StreamWindow(), scale = screen.backingScaleFactor
        window.fill(screen)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.frame, screen.frame)
        XCTAssertEqual(window.constrainFrameRect(screen.frame, to: screen), screen.frame, "macOS не зсуває вікно під рядок меню")
        let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is VideoView } as? VideoView)
        XCTAssertEqual(view.frame.size, screen.frame.size)
        view.streamSize = CGSize(width: screen.frame.width * scale, height: screen.frame.height * scale)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.video.frame.minY, 0, accuracy: 0.5)
        XCTAssertEqual(view.video.frame.height, screen.frame.height, accuracy: 0.5)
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

    private final class Journal: @unchecked Sendable { var entries: [String] = [] }

    private struct Sink: InputSink {
        let journal: Journal
        func send(_ key: PCKey, down: Bool) { journal.entries.append((down ? "+" : "-") + "\(key.vk)") }
        func move(_: PointerMapper.Position) {}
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
        XCTAssertEqual(journal.entries, ["+\(PCKey.shift.vk)", "+left"])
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
