import Foundation
import XCTest
@testable import MUMoonlightStream

/// Mac Utils ↔ MU Stream: строки JSON и процесс. Вместо MU Stream — подделка на /bin/sh: та же граница, что у настоящей
/// (отдельный процесс, stdin/stdout), но без окон и сети.
@MainActor
final class StreamComponentTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "mu-stream-component-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testCommandLines() {
        var settings = StreamWire.Settings(width: 2560, height: 1664, fps: 60, bitrateKbps: 25_000, codec: .hevc, yuv444: true, window: .space)
        settings.app = ""
        XCTAssertEqual(String(decoding: StreamWire.Command.connect(host: "pc.local", settings: settings).line, as: UTF8.self),
                       #"{"cmd":"connect","host":"pc.local","settings":{"app":"","bitrateKbps":25000,"codec":"hevc","fps":60,"height":1664,"#
                       + #""macKeys":true,"sound":true,"width":2560,"window":"space","yuv444":true}}"#)
        XCTAssertEqual(String(decoding: StreamWire.Command.quit.line, as: UTF8.self), #"{"cmd":"quit"}"#)
        XCTAssertEqual(String(decoding: StreamWire.Command.disconnect.line, as: UTF8.self), #"{"cmd":"disconnect"}"#)
        XCTAssertEqual(String(decoding: StreamWire.Command.show.line, as: UTF8.self), #"{"cmd":"show"}"#)
    }

    func testEvents() {
        func event(_ text: String) -> StreamWire.Event? { StreamWire.Event(line: Data(text.utf8)) }
        XCTAssertEqual(event(#"{"event":"hello","version":1}"#), .hello(version: 1))
        XCTAssertEqual(event(#"{"event":"state","pin":"4816","state":"pairing"}"#), .state(.pairing(pin: "4816")))
        XCTAssertEqual(event(#"{"event":"state","state":"waiting-for-video"}"#), .state(.waitingForVideo))
        XCTAssertEqual(event(#"{"event":"state","message":"Порт закрито","reason":"no-video","state":"ended"}"#),
                       .state(.ended(reason: "no-video", message: "Порт закрито")))
        XCTAssertEqual(event(#"{"event":"stats","stats":{"decodeMs":1.5,"fps":59.9,"lossPercent":0,"mbps":21,"rttMs":24}}"#)?.stats?.rttMs, 24)
        XCTAssertEqual(event(#"{"event":"notice","message":"ПК не закрив сеанс"}"#), .notice("ПК не закрив сеанс"))
        XCTAssertEqual(event(#"{"event":"closed"}"#), .closed)
        XCTAssertEqual(event(#"{"event":"disconnect-requested"}"#), .disconnectRequested)
        for unknown in [#"{"event":"future"}"#, #"{"event":"state","state":"future"}"#, "not json", #"{"event":"notice"}"#, "{}"] {
            XCTAssertNil(event(unknown), "незнакомое — пропустить: \(unknown)")
        }
        XCTAssertTrue(StreamWire.State.streaming.isActive)
        XCTAssertFalse(StreamWire.State.ended(reason: "user", message: nil).isActive)
    }

    func testLines() {
        var lines = StreamWire.Lines(limit: 8)
        XCTAssertEqual(lines.append(Data("ab".utf8)), [])
        XCTAssertEqual(lines.append(Data("c\nde\n\nf".utf8)).map { String(decoding: $0, as: UTF8.self) }, ["abc", "de"])
        XCTAssertEqual(lines.append(Data("0123456789\ngh\n".utf8)).map { String(decoding: $0, as: UTF8.self) }, ["gh"], "слишком длинная — отбросить")
    }

    func testNoComponent() {
        let missing = StreamComponent(executable: nil)
        XCTAssertFalse(missing.isAvailable)
        XCTAssertNil(missing.licensesFolder)
        XCTAssertFalse(missing.connect(host: "pc", settings: StreamWire.Settings(width: 1920, height: 1080, fps: 60, bitrateKbps: 20_000)))
        XCTAssertFalse(missing.isRunning)
        XCTAssertNil(StreamComponent.bundled(in: folder), "в папке без MU Stream.app — нет")
    }

    /// Запуск с подключением, события, `closed` → `quit` → процесс вышел: значок пропал бы из Dock.
    func testProcessLifecycle() async throws {
        let record = folder.appending(path: "commands.txt")
        let fake = try makeFake("""
        echo '{"event":"hello","version":1}'
        while IFS= read -r line; do
          printf '%s\\n' "$line" >> '\(record.path)'
          case "$line" in
            *'"cmd":"connect"'*) echo '{"event":"state","state":"checking"}'; echo '{"event":"future"}'; echo '{"event":"state","state":"streaming"}' ;;
            *'"cmd":"disconnect"'*) echo '{"event":"state","reason":"user","state":"ended"}'; echo '{"event":"closed"}' ;;
            *'"cmd":"quit"'*) exit 0 ;;
          esac
        done
        """)
        let component = StreamComponent(executable: fake)
        var events: [StreamWire.Event] = []
        component.onEvent = { events.append($0) }
        XCTAssertTrue(component.isAvailable)
        XCTAssertTrue(component.connect(host: "pc.local", settings: StreamWire.Settings(width: 2560, height: 1664, fps: 60, bitrateKbps: 25_000)))
        XCTAssertTrue(component.isRunning)
        try await wait { component.state == .streaming }
        XCTAssertEqual(events.first, .hello(version: 1))
        XCTAssertEqual(events, [.hello(version: 1), .state(.checking), .state(.streaming)], "незнакомое событие пропущено")

        component.disconnect()
        try await wait { !component.isRunning }
        XCTAssertEqual(component.state, .ended(reason: "user", message: nil))
        let sent = try String(contentsOf: record, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(sent.count, 3, sent.joined(separator: "\n"))
        XCTAssertTrue(sent[0].hasPrefix(#"{"cmd":"connect","host":"pc.local","#))
        XCTAssertEqual(Array(sent.dropFirst()), [#"{"cmd":"disconnect"}"#, #"{"cmd":"quit"}"#], "закрыто окно — сразу quit")

        // Следующее подключение запускает процесс заново.
        XCTAssertTrue(component.connect(host: "pc.local", settings: StreamWire.Settings(width: 1920, height: 1080, fps: 30, bitrateKbps: 8000)))
        try await wait { component.state == .streaming }
        component.quit()
        try await wait { !component.isRunning }
    }

    /// MU Stream упала посреди сеанса: состояние — конец, команда в мёртвый канал не роняет Mac Utils (SIGPIPE).
    func testCrashedComponent() async throws {
        let fake = try makeFake("""
        read -r line
        echo '{"event":"state","state":"streaming"}'
        exit 3
        """)
        let component = StreamComponent(executable: fake)
        var closed = 0
        component.onEvent = { if $0 == .closed { closed += 1 } }
        XCTAssertTrue(component.connect(host: "pc", settings: StreamWire.Settings(width: 1920, height: 1080, fps: 60, bitrateKbps: 20_000)))
        try await wait { !component.isRunning }
        XCTAssertEqual(component.state, .ended(reason: "exited", message: nil))
        XCTAssertEqual(closed, 1)
        component.show()
        component.disconnect()
    }

    private func makeFake(_ body: String) throws -> URL {
        let url = folder.appending(path: "MUStream")
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func wait(_ condition: () -> Bool, seconds: Double = 10) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { return XCTFail("не дождались") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

private extension StreamWire.Event {
    var stats: StreamWire.Stats? { if case let .stats(s) = self { return s }; return nil }
}
