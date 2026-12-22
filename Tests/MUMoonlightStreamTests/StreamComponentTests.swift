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
        // Не настоящая позначка: у человека может идти сеанс MU Stream под Mac Utils.
        StreamComponent.defaultHeldKeysMarker = folder.appending(path: "held-keys-mac-utils.json")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testCommandLines() {
        var settings = StreamWire.Settings(width: 2560, height: 1664, fps: 60, bitrateKbps: 25_000, codec: .hevc, yuv444: true, window: .space)
        settings.app = ""
        XCTAssertEqual(String(decoding: StreamWire.Command.connect(host: "pc.local", settings: settings, id: 3).line, as: UTF8.self),
                       #"{"cmd":"connect","host":"pc.local","id":3,"settings":{"app":"","bitrateKbps":25000,"codec":"hevc","fps":60,"height":1664,"#
                       + #""macKeys":true,"sound":true,"width":2560,"window":"space","yuv444":true}}"#)
        settings.keepScale = true
        XCTAssertTrue(String(decoding: StreamWire.Command.connect(host: "pc.local", settings: settings, id: 3).line, as: UTF8.self).contains(#""keepScale":true"#))
        XCTAssertEqual(String(decoding: StreamWire.Command.quit.line, as: UTF8.self), #"{"cmd":"quit"}"#)
        XCTAssertEqual(String(decoding: StreamWire.Command.disconnect.line, as: UTF8.self), #"{"cmd":"disconnect"}"#)
        XCTAssertEqual(String(decoding: StreamWire.Command.show.line, as: UTF8.self), #"{"cmd":"show"}"#)
        XCTAssertEqual(String(decoding: StreamWire.Command.lock.line, as: UTF8.self), #"{"cmd":"lock"}"#)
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
        XCTAssertEqual(event(#"{"event":"keep-scale","on":true}"#), .keepScale(true))
        XCTAssertNil(event(#"{"event":"keep-scale"}"#))
        XCTAssertEqual(event(#"{"event":"disconnect-requested"}"#), .disconnectRequested)
        XCTAssertEqual(StreamWire.Event.parse(Data(#"{"event":"closed","session":4}"#.utf8))?.session, 4)
        XCTAssertNil(StreamWire.Event.parse(Data(#"{"event":"closed"}"#.utf8))?.session, "старая MU Stream — без номера")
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

    /// «Исходный код»: тег версии вложенной MU Stream в открытом репозитории (GPL-3.0 — именно этот код); без версии — репозиторий.
    func testSourceURLPointsAtTheBundledVersion() throws {
        func app(_ version: String?) throws -> URL {
            let url = folder.appending(path: "\(UUID().uuidString)/MU Stream.app")
            try FileManager.default.createDirectory(at: url.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
            var info: [String: Any] = ["CFBundleIdentifier": StreamComponent.bundleID, "CFBundleExecutable": StreamComponent.executableName]
            if let version { info["CFBundleShortVersionString"] = version }
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appending(path: "Contents/Info.plist"))
            return url
        }
        XCTAssertEqual(StreamComponent.sourceURL(app: try app("1.2.3")).absoluteString, "https://github.com/m-ruzhynskyi/mu-stream/tree/v1.2.3")
        for bad in [nil, "0.0.0", "1.2", "1.2.3-beta"] {
            XCTAssertEqual(StreamComponent.sourceURL(app: try app(bad)), StreamComponent.repository, bad ?? "нет версии")
        }
        XCTAssertEqual(StreamComponent.sourceURL(app: nil), StreamComponent.repository)
        // Из пути к исполняемому файлу — та же папка .app.
        let bundled = try app("4.5.6")
        let component = StreamComponent(executable: bundled.appending(path: "Contents/MacOS/MUStream"))
        XCTAssertEqual(component.sourceURL.absoluteString, "https://github.com/m-ruzhynskyi/mu-stream/tree/v4.5.6")
    }

    func testNoComponent() {
        let missing = StreamComponent(executable: nil)
        XCTAssertFalse(missing.isAvailable)
        XCTAssertNil(missing.licensesFolder)
        XCTAssertFalse(missing.connect(host: "pc", settings: StreamWire.Settings(width: 1920, height: 1080, fps: 60, bitrateKbps: 20_000)))
        XCTAssertFalse(missing.isRunning)
        XCTAssertNil(StreamComponent.bundled(in: folder), "в папке без MU Stream.app — нет")
    }

    /// Подделка MU Stream с тем же порядком событий, что у настоящей: события — с номером сеанса (`connect.id`);
    /// `connect` во время сеанса сначала закрывает прежний (его `ended` — со старым номером); закрытое окно — `closed`
    /// через `closeDelay`; на `quit` выход через `quitDelay` (настоящая ждёт сеть до 5 с); `ignoreQuit` — зависла.
    private func fakeMU(closeDelay: Double = 0, quitDelay: Double = 0, ignoreQuit: Bool = false) throws -> (URL, URL) {
        let record = folder.appending(path: "commands-\(UUID().uuidString).txt")
        let fake = try makeFake("""
        echo '{"event":"hello","version":1}'
        cur=""
        while IFS= read -r line; do
          printf '%s\\n' "$line" >> '\(record.path)'
          id=$(printf '%s' "$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
          case "$line" in
            *'"cmd":"connect"'*)
              if [ -n "$cur" ]; then echo "{\\"event\\":\\"state\\",\\"reason\\":\\"user\\",\\"session\\":$cur,\\"state\\":\\"ended\\"}"; fi
              cur=$id
              echo "{\\"event\\":\\"state\\",\\"session\\":$cur,\\"state\\":\\"checking\\"}"
              echo '{"event":"future"}'
              echo "{\\"event\\":\\"state\\",\\"session\\":$cur,\\"state\\":\\"streaming\\"}" ;;
            *'"cmd":"disconnect"'*)
              echo "{\\"event\\":\\"state\\",\\"reason\\":\\"user\\",\\"session\\":$cur,\\"state\\":\\"ended\\"}"
              old=$cur; cur=""
              (sleep \(closeDelay); echo "{\\"event\\":\\"closed\\",\\"session\\":$old}") & ;;
            *'"cmd":"quit"'*) \(ignoreQuit ? ":" : "sleep \(quitDelay); exit 0") ;;
          esac
        done
        """)
        return (fake, record)
    }

    private func commands(_ record: URL) -> [String] {
        ((try? String(contentsOf: record, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private let small = StreamWire.Settings(width: 1920, height: 1080, fps: 30, bitrateKbps: 8000)
    private let big = StreamWire.Settings(width: 2560, height: 1664, fps: 60, bitrateKbps: 25_000)

    /// Запуск с подключением, события, `closed` → `quit` → процесс вышел: значок пропал бы из Dock.
    func testProcessLifecycle() async throws {
        let (fake, record) = try fakeMU()
        let component = StreamComponent(executable: fake)
        var events: [StreamWire.Event] = []
        component.onEvent = { events.append($0) }
        XCTAssertTrue(component.isAvailable)
        XCTAssertTrue(component.connect(host: "pc.local", settings: big))
        XCTAssertTrue(component.isRunning)
        XCTAssertTrue(component.isSessionActive, "сразу после connect сеанс уже идёт")
        try await wait { component.state == .streaming }
        XCTAssertEqual(events, [.hello(version: 1), .state(.checking), .state(.streaming)], "незнакомое событие пропущено")

        component.disconnect()
        try await wait { !component.isRunning }
        XCTAssertEqual(component.state, .ended(reason: "user", message: nil))
        XCTAssertEqual(events.filter { $0 == .closed }.count, 1, "конец — один раз")
        let sent = commands(record)
        XCTAssertEqual(sent.count, 3, sent.joined(separator: "\n"))
        XCTAssertTrue(sent[0].hasPrefix(#"{"cmd":"connect","host":"pc.local","id":1,"#))
        XCTAssertEqual(Array(sent.dropFirst()), [#"{"cmd":"disconnect"}"#, #"{"cmd":"quit"}"#], "закрыто окно — сразу quit")

        // Следующее подключение запускает процесс заново.
        XCTAssertTrue(component.connect(host: "pc.local", settings: small))
        try await wait { component.state == .streaming }
        component.quit()
        XCTAssertFalse(component.isSessionActive, "после quit сеанса нет")
        try await wait { !component.isRunning }
    }

    /// Смена пресета: `ended` прежнего сеанса приходит после нового `connect` и не должен его «закрыть» (review13 п. 1).
    func testReconnectKeepsTheNewSession() async throws {
        let (fake, record) = try fakeMU()
        let component = StreamComponent(executable: fake)
        var events: [StreamWire.Event] = []
        component.onEvent = { events.append($0) }
        component.connect(host: "pc", settings: big)
        try await wait { component.state == .streaming }
        events = []
        component.connect(host: "pc", settings: small)
        try await wait { self.commands(record).count == 2 && component.state == .streaming && events.count >= 2 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(events, [.state(.checking), .state(.streaming)], "ended прежнего сеанса отброшен")
        XCTAssertTrue(component.isSessionActive)
        component.quit()
        try await wait { !component.isRunning }
    }

    /// Окно закрыли, и тут же новое подключение: запоздавший `closed` прежнего сеанса не убивает новый (review13 п. 2Б).
    func testLateClosedDoesNotQuitTheNewSession() async throws {
        let (fake, record) = try fakeMU(closeDelay: 0.4)
        let component = StreamComponent(executable: fake)
        component.connect(host: "pc", settings: big)
        try await wait { component.state == .streaming }
        component.disconnect()
        try await wait { component.state == .ended(reason: "user", message: nil) }
        component.connect(host: "pc", settings: small)
        try await wait { component.state == .streaming }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(component.isRunning)
        XCTAssertEqual(component.state, .streaming)
        XCTAssertFalse(commands(record).contains(#"{"cmd":"quit"}"#), "closed прежнего сеанса — не повод выходить")
        component.quit()
        try await wait { !component.isRunning }
    }

    /// Подключение, пока процесс выходит после `quit`: не теряется, уходит новому процессу (review13 п. 2А).
    func testConnectWhileQuittingGoesToANewProcess() async throws {
        let (fake, record) = try fakeMU(quitDelay: 0.5)
        let component = StreamComponent(executable: fake)
        component.connect(host: "pc", settings: big)
        try await wait { component.state == .streaming }
        component.quit()
        XCTAssertFalse(component.isQueued)
        XCTAssertTrue(component.connect(host: "pc", settings: small))
        XCTAssertTrue(component.isSessionActive, "подключение ждёт выхода")
        XCTAssertTrue(component.isQueued)
        component.show()
        XCTAssertEqual(commands(record).filter { $0.contains("show") }.count, 0, "выходящему процессу команды не идут")
        try await wait { self.commands(record).filter { $0.contains("\"cmd\":\"connect\"") }.count == 2 && component.state == .streaming }
        XCTAssertFalse(component.isQueued)
        let connects = commands(record).filter { $0.contains("\"cmd\":\"connect\"") }
        XCTAssertTrue(connects[1].contains("\"id\":2") && connects[1].contains("\"width\":1920"), connects[1])
        XCTAssertTrue(component.isRunning)
        component.quit()
        try await wait { !component.isRunning }
    }

    /// Не вышла после `quit` — завершить через `quitTimeout`.
    func testStuckProcessIsTerminated() async throws {
        let (fake, _) = try fakeMU(ignoreQuit: true)
        let component = StreamComponent(executable: fake)
        component.quitTimeout = 0.3
        component.connect(host: "pc", settings: big)
        try await wait { component.state == .streaming }
        component.quit()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(component.isRunning, "сначала ждём")
        try await wait(seconds: 3) { !component.isRunning }
    }

    /// MU Stream запустилась, но на `connect` молчит (зависла, сеанса не будет): не считать сеанс идущим вечно —
    /// конец с причиной `no-answer` и выход, следующее нажатие начнёт заново (review14 C).
    func testSilentComponentEndsTheSession() async throws {
        let fake = try makeFake("""
        echo '{"event":"hello","version":1}'
        while IFS= read -r line; do :; done
        """)
        let component = StreamComponent(executable: fake)
        component.firstEventTimeout = 0.3
        var events: [StreamWire.Event] = []
        component.onEvent = { events.append($0) }
        XCTAssertTrue(component.connect(host: "pc", settings: big))
        XCTAssertTrue(component.isSessionActive)
        try await wait { !component.isRunning }
        XCTAssertEqual(component.state, .ended(reason: StreamComponent.noAnswer, message: nil))
        XCTAssertFalse(component.isSessionActive)
        XCTAssertEqual(events, [.hello(version: 1), .state(.ended(reason: StreamComponent.noAnswer, message: nil)), .closed])
    }

    /// Ответила — тайм-аут молчания не срабатывает.
    func testAnsweringComponentIsNotTimedOut() async throws {
        let (fake, _) = try fakeMU()
        let component = StreamComponent(executable: fake)
        component.firstEventTimeout = 0.3
        component.connect(host: "pc", settings: big)
        try await wait { component.state == .streaming }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(component.state, .streaming)
        XCTAssertTrue(component.isRunning)
        component.quit()
        try await wait { !component.isRunning }
    }

    /// Процесс закрыл свой stdin и ещё жив: запись в мёртвый канал — ошибка записи, а не SIGPIPE для Mac Utils.
    func testWritingIntoAClosedPipe() async throws {
        let fake = try makeFake("""
        exec 0<&-
        echo '{"event":"hello","version":1}'
        sleep 3
        """)
        let component = StreamComponent(executable: fake)
        component.quitTimeout = 0.2
        var hello = false
        component.onEvent = { if case .hello = $0 { hello = true } }
        _ = component.connect(host: "pc", settings: big)
        try await wait { hello }
        try await Task.sleep(for: .milliseconds(100))
        component.show()
        XCTAssertFalse(component.lock(), "сеанса нет")
        component.disconnect()
        component.quit()
        try await wait(seconds: 3) { !component.isRunning }
    }

    /// MU Stream упала посреди сеанса: состояние — конец, `closed` — один раз.
    func testCrashedComponent() async throws {
        let fake = try makeFake("""
        read -r line
        echo '{"event":"state","session":1,"state":"streaming"}'
        sleep 0.2
        exit 3
        """)
        let component = StreamComponent(executable: fake)
        var closed = 0
        component.onEvent = { if $0 == .closed { closed += 1 } }
        XCTAssertTrue(component.connect(host: "pc", settings: big))
        try await wait { component.state == .streaming }
        try await wait { !component.isRunning }
        XCTAssertEqual(component.state, .ended(reason: "exited", message: nil))
        XCTAssertEqual(closed, 1)
        XCTAssertFalse(component.isSessionActive)
    }

    /// MU Stream упала, пока держала ⌃Space и ⌥⌘D выключенными (осталась позначка): Mac Utils запускает `--restore-keys`.
    /// Без позначки — ничего не запускает.
    func testCrashWithHeldKeysRestoresThem() async throws {
        let restored = folder.appending(path: "restored.txt"), marker = folder.appending(path: "held-keys.json")
        let fake = try makeFake("""
        if [ "$1" = "--restore-keys" ]; then echo "$@" >> '\(restored.path)'; rm -f '\(marker.path)'; exit 0; fi
        echo '{"event":"hello","version":1}'
        read -r line
        echo '{"event":"state","session":1,"state":"streaming"}'
        sleep 0.2
        kill -9 $$
        """)
        let component = StreamComponent(executable: fake)
        component.heldKeysMarker = marker
        try Data("[52,60,61]".utf8).write(to: marker)
        XCTAssertTrue(component.connect(host: "pc", settings: big))
        try await wait { !component.isRunning }
        try await wait { FileManager.default.fileExists(atPath: restored.path) }
        XCTAssertEqual(try String(contentsOf: restored, encoding: .utf8), "--restore-keys --control\n")

        try FileManager.default.removeItem(at: restored)
        XCTAssertTrue(component.connect(host: "pc", settings: big))
        try await wait { !component.isRunning }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(FileManager.default.fileExists(atPath: restored.path), "позначки нет — нечего возвращать")
    }

    /// Зависшая MU Stream: `quit` и SIGTERM не помогают (главная очередь стоит) — через `killTimeout` SIGKILL; затем
    /// `--restore-keys --control`, а подключение, пришедшее во время выхода, — лишь после него.
    func testHungProcessIsKilledAndKeysRestoredBeforeNextSession() async throws {
        let restored = folder.appending(path: "restored.txt"), marker = folder.appending(path: "held-keys-mac-utils.json")
        let fake = try makeFake("""
        if [ "$1" = "--restore-keys" ]; then sleep 0.3; echo "$@" >> '\(restored.path)'; rm -f '\(marker.path)'; exit 0; fi
        trap '' TERM
        echo '{"event":"hello","version":1}'
        while IFS= read -r line; do
          case "$line" in
            *'"cmd":"connect"'*)
              id=$(printf '%s' "$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
              if [ -f '\(marker.path)' ]; then echo "ранний" >> '\(restored.path).early'; fi
              echo "{\\"event\\":\\"state\\",\\"session\\":$id,\\"state\\":\\"streaming\\"}" ;;
            *'"cmd":"quit"'*) while :; do sleep 1; done ;;
          esac
        done
        """)
        let component = StreamComponent(executable: fake)
        component.heldKeysMarker = marker
        (component.quitTimeout, component.killTimeout) = (0.2, 0.3)
        XCTAssertTrue(component.connect(host: "pc", settings: big))
        try await wait { component.state == .streaming }
        try Data("[60]".utf8).write(to: marker)  // сеанс забрал ⌃Space
        component.quit()
        XCTAssertTrue(component.connect(host: "pc", settings: big), "во время выхода — в очередь")
        try await wait { FileManager.default.fileExists(atPath: restored.path) }
        try await wait { component.state == .streaming && component.isRunning }
        XCTAssertFalse(FileManager.default.fileExists(atPath: restored.path + ".early"), "новый сеанс — лишь после --restore-keys")
        component.quit()
    }

    private func makeFake(_ body: String) throws -> URL {
        let url = folder.appending(path: "MUStream")
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func wait(seconds: Double = 10, _ condition: () -> Bool) async throws {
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
