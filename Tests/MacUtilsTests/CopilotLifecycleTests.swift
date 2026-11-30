@testable import MacUtils
import XCTest
@testable import MUCopilot
@testable import MUAIBackend

/// Ревью подсказчика: тёплые процессы не переживают выключение, прогрев и остановка идут по очереди.
/// Вместо claude и codex — подставные скрипты /bin/sh (метка в имени файла видна в ps); настоящие программы не запускаются.
final class CopilotLifecycleTests: XCTestCase {
    private var folder: URL!
    private var marker = ""

    override func setUp() async throws {
        marker = "mu-copilot-fake-\(UUID().uuidString.prefix(8))"
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(marker, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Тёплый Codex смотрит config.toml в CODEX_HOME: в тестах — пустая папка, а не настоящий ~/.codex.
        // Не setenv: окружение детей — явно, без общего состояния процесса (ProcessEnvironmentGuardTests).
        await CLIEnvironment.shared.setAdditions(["CODEX_HOME": folder.path])
    }

    override func tearDown() async throws {
        await CLIEnvironment.shared.setAdditions([:])
        killAll()
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Claude

    /// Подставной `claude -p --input-format stream-json`: на каждую строку ввода — итог; первый ответ (прогрев) — через `delay` с.
    private func fakeClaude(delay: Double) throws -> String {
        let result = #"{"type":"result","subtype":"success","is_error":false,"result":"ок"}"#
        return try script("claude", """
        first=1
        while IFS= read -r line; do
          if [ "$first" = 1 ]; then sleep \(delay); first=0; fi
          echo '\(result)'
        done
        """)
    }

    func testClaudeShutdownDuringWarmUpLeavesNoProcess() async throws {
        let host = ClaudeWarmHost(executable: try fakeClaude(delay: 1.5), system: "s", model: nil, effort: nil)
        let warm = Task { await host.warmUp() }
        try await waitFor { self.count() >= 1 }
        try await bounded(10, "выключение во время прогрева") { await host.shutdown() }
        try await bounded(10, "прогрев после выключения") { await warm.value }
        try await waitFor { self.count() == 0 }
        XCTAssertEqual(count(), 0, "процесс, запущенный прогревом до выключения, должен закрыться")
    }

    func testClaudeSpareSessionIsClosedOnShutdown() async throws {
        let host = ClaudeWarmHost(executable: try fakeClaude(delay: 0), system: "s", model: nil, effort: nil)
        try await bounded(10, "прогрев") { await host.warmUp() }
        // Пятый вопрос заводит запасную сессию в фоне.
        for _ in 0..<(ClaudeWarmHost.recycleAfter - 1) { try await bounded(10, "вопрос") { try await host.ask("вопрос") { _ in } } }
        try await waitFor { self.count() >= 2 }
        try await bounded(10, "выключение") { await host.shutdown() }
        try await waitFor { self.count() == 0 }
        XCTAssertEqual(count(), 0, "запасная сессия не должна пережить выключение")
    }

    func testClaudeAnswersFromWarmSession() async throws {
        let host = ClaudeWarmHost(executable: try fakeClaude(delay: 0), system: "s", model: nil, effort: nil)
        try await bounded(10, "прогрев") { await host.warmUp() }
        let text = try await bounded(10, "вопрос") {
            let box = TextBox()
            try await host.ask("вопрос") { box.append($0) }
            return box.text
        }
        XCTAssertEqual(text, "ок")
        let info = await host.lastInfo
        XCTAssertEqual(info?.cold, false)
        XCTAssertEqual(count(), 1)
        try await bounded(10, "выключение") { await host.shutdown() }
    }

    // MARK: Codex

    /// Подставной `codex app-server`: отвечает на initialize. `pause` — задержка перед ответом.
    private func fakeCodex(pause: Double) throws -> String {
        try script("codex", """
        if printf '%s ' "$@" | grep -q 'mcp list'; then echo '[]'; exit 0; fi
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/.*"id":\\([0-9][0-9]*\\).*/\\1/p')
          if [ -n "$id" ]; then sleep \(pause); printf '{"id":%s,"result":{}}\\n' "$id"; fi
        done
        """)
    }

    func testCodexConcurrentWarmUpsStartOneServer() async throws {
        let host = CodexWarmHost(executable: try fakeCodex(pause: 0.5))
        try await bounded(10, "два прогрева сразу") {
            async let a: Void = host.warmUp()
            async let b: Void = host.warmUp()
            _ = try await (a, b)
        }
        XCTAssertEqual(count(), 1, "гибрид (два вопроса сразу) не должен убивать и перезапускать сервер")
        try await bounded(10, "выключение") { await host.shutdown() }
        try await waitFor { self.count() == 0 }
        XCTAssertEqual(count(), 0)
    }

    func testCodexShutdownDuringStartLeavesNoProcess() async throws {
        let host = CodexWarmHost(executable: try fakeCodex(pause: 1.5))
        let warm = Task { try? await host.warmUp() }
        try await waitFor { self.count() >= 1 }
        try await bounded(10, "выключение во время запуска") { await host.shutdown() }
        try await bounded(10, "запуск после выключения") { await warm.value }
        try await waitFor { self.count() == 0 }
        XCTAssertEqual(count(), 0)
    }

    /// Модель взялась за инструмент: ход отклоняется, `codex app-server` со всеми потомками останавливается сразу,
    /// до результата команды (его `sleep 30` не доживает). Запуск — с запретами и выключенными MCP-серверами пользователя.
    func testCodexToolItemStopsServer() async throws {
        let args = folder.appendingPathComponent("args.txt").path
        let codex = try script("codex", """
        if printf '%s ' "$@" | grep -q 'mcp list'; then echo '[{"name":"github"}]'; exit 0; fi
        echo "$@" > '\(args)'
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/^{"id":\\([0-9][0-9]*\\),.*/\\1/p')
          case "$line" in
            *'"method":"turn'*) printf '{"id":%s,"result":{}}\\n' "$id"
              printf '{"method":"item/started","params":{"threadId":"th1","item":{"type":"commandExecution","id":"c"}}}\\n'
              sleep 30 ;;
            *'"method":"thread'*) printf '{"id":%s,"result":{"thread":{"id":"th1"}}}\\n' "$id" ;;
            *) [ -n "$id" ] && printf '{"id":%s,"result":{}}\\n' "$id" ;;
          esac
        done
        """)
        let host = CodexWarmHost(executable: codex)
        let failure = try await bounded(15, "ход с инструментом") { () -> AIFailure? in
            let stream = try await host.ask(prompt: "вопрос", system: "s", model: nil, effort: "low")
            do { for try await _ in stream {} } catch let failure as AIFailure { return failure }
            return nil
        }
        XCTAssertEqual(failure, AIFailure.toolUse(.codex, kind: "commandExecution"), "ход с инструментом не должен дойти до ответа")
        try await waitFor { self.count() == 0 }
        XCTAssertEqual(count(), 0, "процесс и его sleep остановлены")
        let launched = try String(contentsOfFile: args, encoding: .utf8)
        XCTAssertTrue(launched.contains("--disable shell_tool"), launched)
        XCTAssertTrue(launched.contains("mcp_servers.github.enabled=false"), launched)
        await host.shutdown()
    }

    // MARK: Процесс

    func testWritingToExitedProcessDoesNotRaiseSIGPIPE() async throws {
        let process = WarmProcess(executable: "/usr/bin/true", arguments: [], environment: ProcessInfo.processInfo.environment,
                                  directory: folder)
        try process.start()
        process.process.waitUntilExit()
        try await Task.sleep(nanoseconds: 100_000_000)
        process.write(Data(String(repeating: "x", count: 200_000).utf8)) // без F_SETNOSIGPIPE тест упал бы по сигналу
        process.terminate()
    }

    // MARK: Сессия

    /// Прогрев долгий: выключение отменяет его, и остановка идёт строго после него.
    @MainActor
    func testQuickOnOffShutsDownAfterWarmUp() async throws {
        let ai = OrderedAI()
        let session = CopilotSession(ai: ai, listener: SilentListener(), settings: { CopilotSettings() }, log: { _ in })
        session.start()
        try await Task.sleep(nanoseconds: 50_000_000)
        session.stop()
        try await waitFor { ai.events.contains("shutdown") }
        XCTAssertEqual(ai.events, ["warm-start", "warm-cancelled", "shutdown"])
        // Включили и сразу выключили ещё раз до того, как прогрев начался: прогрева после остановки нет.
        session.start()
        session.stop()
        try await waitFor { ai.events.filter { $0 == "shutdown" }.count == 2 }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(ai.events.last, "shutdown")
    }

    // MARK: Помощники

    private func script(_ name: String, _ body: String) throws -> String {
        let url = folder.appendingPathComponent("\(name)-\(marker)")
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    /// Сколько процессов подставных программ живо (sh со скриптом; его sleep — потомки).
    private func count() -> Int { pids().count }

    private func pids() -> [pid_t] {
        let pipe = Pipe()
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,command="]
        ps.standardOutput = pipe
        try? ps.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n")
            .filter { $0.contains("/bin/sh") && $0.contains(marker) }
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? "") }
    }

    private func killAll() { FakeCLIProcesses.killAll(marker: marker) }

    private func waitFor(_ timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
    }
}

/// Куски ответа из `@Sendable`-замыкания.
private final class TextBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""
    var text: String { lock.withLock { value } }
    func append(_ piece: String) { lock.withLock { value += piece } }
}

private final class OrderedAI: CopilotAIClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [String] = []
    var events: [String] { lock.withLock { _events } }
    private func note(_ e: String) { lock.withLock { _events.append(e) } }

    func stream(prompt: String, system: String, images: [Data], profile: CopilotAIProfile) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func warmUp(system: String) async {
        note("warm-start")
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        note(Task.isCancelled ? "warm-cancelled" : "warm-done")
    }

    func shutdown() async { note("shutdown") }
}

@MainActor
private final class SilentListener: CopilotListening {
    var onFailure: (@MainActor (String) -> Void)?
    func start(language: String?, reactToPauses: Bool, onUtterance: @escaping @MainActor (Utterance) -> Void) throws {}
    func stop() {}
}
