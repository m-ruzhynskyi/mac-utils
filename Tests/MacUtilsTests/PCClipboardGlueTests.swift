import XCTest
@testable import MacUtils
import MULink
import MUPCClipboard
import MUMoonlightStream
import Combine

/// Общий буфер (MOON-1): итог команды MU Link → код для сервиса буфера.
@MainActor
final class PCClipboardGlueTests: XCTestCase {
    func testErrorCodes() {
        XCTAssertNil(PCClipboardGlue.errorCode(.done))
        XCTAssertEqual(PCClipboardGlue.errorCode(.notConnected), "not-connected", "нет связи — ждать, только последнее")
        XCTAssertEqual(PCClipboardGlue.errorCode(.unsupported), "unsupported")
        XCTAssertEqual(PCClipboardGlue.errorCode(.noAnswer), "no-answer")
        XCTAssertEqual(PCClipboardGlue.errorCode(.failed("clipboard-busy")), "clipboard-busy")
    }

    /// clip-1222: ПК открыт во встроенном MU Stream (Moonlight не запущен) — это «стрим открыт»; стрим другого ПК — нет.
    func testStreamOpenIncludesMUStreamOfMainPCOnly() {
        XCTAssertTrue(PCClipboardGlue.streamOpen(moonlight: false, builtin: true, isMain: true), "MU Stream")
        XCTAssertTrue(PCClipboardGlue.streamOpen(moonlight: true, builtin: false, isMain: true), "Moonlight")
        XCTAssertFalse(PCClipboardGlue.streamOpen(moonlight: false, builtin: false, isMain: true))
        XCTAssertFalse(PCClipboardGlue.streamOpen(moonlight: false, builtin: true, isMain: false), "стрим другого ПК (review MEDIUM-1)")
        XCTAssertFalse(PCClipboardGlue.streamOpen(moonlight: true, builtin: false, isMain: false))
    }

    /// clip-1222, review MEDIUM-2: сама подписка `start()`. Режим по умолчанию «пока открыт стрим», Moonlight не запущен,
    /// вместо MU Stream — подделка на /bin/sh (как в StreamComponentTests). connect → ПК получает `clip-sync on`, опрос идёт;
    /// стрим переключили на другой ПК → `off`; обратно → `on`; закрыли окно → `off`; снова connect и `quit()` → `off` сразу,
    /// до выхода процесса (LOW: `quitting`); MU Stream упала → `off`. Без подписки на MU Stream тест не проходит.
    func testStartFollowsMUStreamSessionAndMainPC() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pc-clip-glue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = folder.appending(path: "MUStream")
        try ("""
        #!/bin/sh
        echo '{"event":"hello","version":1}'
        cur=""
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
          case "$line" in
            *'"cmd":"connect"'*) cur=$id; echo "{\\"event\\":\\"state\\",\\"session\\":$cur,\\"state\\":\\"streaming\\"}" ;;
            *'"cmd":"disconnect"'*)
              echo "{\\"event\\":\\"state\\",\\"reason\\":\\"user\\",\\"session\\":$cur,\\"state\\":\\"ended\\"}"
              echo "{\\"event\\":\\"closed\\",\\"session\\":$cur}" ;;
            *'"cmd":"quit"'*) sleep 2; exit 0 ;;
          esac
        done
        """ + "\n").write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let stream = StreamComponent(executable: fake)
        stream.heldKeysMarker = folder.appending(path: "held-keys.json")
        let defaults = UserDefaults(suiteName: "pc-clip-glue-start-\(UUID().uuidString)")!
        let service = PCClipboardService(pasteboard: SnapshotPasteboard(), defaults: defaults)
        var syncs: [Bool] = []
        var main = true
        let mainChanged = PassthroughSubject<Void, Never>()
        let client = LinkClient(signer: GlueSigner(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Mac")
        PCClipboardGlue.stop()  // приложение-хост тестов могло уже запустить glue
        PCClipboardGlue.start(client: client, service: service, stream: stream, isMain: { main },
                              mainChanges: mainChanged.eraseToAnyPublisher(), pcReady: { true })
        defer { PCClipboardGlue.stop(); service.stopPollingForTests(); stream.quit() }
        // start() подставляет свой `setSync` (→ MU Link); подмена — после: первое обновление придёт через главную очередь.
        service.setSync = { on, _ in syncs.append(on) }

        try await wait { syncs == [false] }
        XCTAssertEqual(syncs, [false], "старт без стрима")
        guard syncs == [false] else { return }
        XCTAssertFalse(service.active, "стрима нет — буфер молчит")

        XCTAssertTrue(stream.connect(host: "pc.local", settings: .init(width: 1920, height: 1080, fps: 30, bitrateKbps: 8000)))
        try await wait { syncs.last == true }
        XCTAssertTrue(service.active, "Mac → ПК: опрос буфера идёт")

        main = false; mainChanged.send()
        try await wait { syncs.last == false }
        XCTAssertFalse(service.active, "стрим другого ПК — буфер с ПК пары не включаем")
        main = true; mainChanged.send()
        try await wait { syncs.last == true }

        stream.disconnect()
        try await wait { syncs.last == false }
        XCTAssertFalse(service.active, "закрыли окно MU Stream — буфер молчит")
        try await wait { !stream.isRunning }

        XCTAssertTrue(stream.connect(host: "pc.local", settings: .init(width: 1920, height: 1080, fps: 30, bitrateKbps: 8000)))
        try await wait { syncs.last == true }
        stream.quit()
        try await wait(seconds: 1) { syncs.last == false }
        XCTAssertTrue(stream.isRunning, "буфер выключен ещё до выхода процесса")
        try await wait { !stream.isRunning }

        XCTAssertTrue(stream.connect(host: "pc.local", settings: .init(width: 1920, height: 1080, fps: 30, bitrateKbps: 8000)))
        try await wait { syncs.last == true }
        kill(stream.processIDForTests ?? 0, SIGKILL)
        try await wait { syncs.last == false }
        XCTAssertFalse(service.active, "MU Stream упала — буфер молчит")
    }

    private struct GlueSigner: LinkSigner {
        var publicKey: String { "demo" }
        func sign(link message: String) -> String { "" }
        func sign(linkV2 message: Data) -> Data? { nil }
    }

    private func wait(seconds: Double = 10, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { return XCTFail("не дождались") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
