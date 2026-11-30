import CrashTrace
import XCTest
@testable import MUAIBackend

/// Окружение процесса не меняется ни в коде, ни в тестах: `setenv`/`unsetenv` в setUp/tearDown тестов подсказчика шли,
/// пока потоки прошлого теста (процессы-дети, их трубы, прогрев) работали, — по POSIX это гонка. Падений xctest она
/// на macOS не объясняет (проверено отдельно, ноябрь 2026), но окружение детей теперь задаётся явно —
/// `CLIEnvironment.setAdditions`, без общего состояния процесса.
final class ProcessEnvironmentGuardTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    func testNoProcessEnvironmentMutation() throws {
        // Имена собраны из частей: сам этот файл не должен попадаться.
        let calls = ["set", "unset", "put"].map { $0 + "env(" }
        var found: [String] = []
        for folder in ["Sources", "Tests"] {
            let base = Self.root.appendingPathComponent(folder)
            let files = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                for (number, line) in text.components(separatedBy: "\n").enumerated() {
                    let code = line.components(separatedBy: "//").first ?? line
                    if calls.contains(where: { code.contains($0) }) {
                        found.append("\(url.path.replacingOccurrences(of: Self.root.path + "/", with: "")):\(number + 1)")
                    }
                }
            }
        }
        XCTAssertEqual(found, [], "окружение xctest/Mac Utils меняется под ногами у других потоков — CLIEnvironment.setAdditions")
    }

    func testAdditionsReachChildEnvironmentAndGoAway() async {
        await CLIEnvironment.shared.setAdditions(["MU_GUARD_PROBE": "1", "CODEX_HOME": "/tmp/mu-guard"])
        let with = await CLIEnvironment.shared.environment(for: "/bin/echo")
        await CLIEnvironment.shared.setAdditions([:])
        let without = await CLIEnvironment.shared.environment(for: "/bin/echo")
        XCTAssertEqual(with["MU_GUARD_PROBE"], "1")
        XCTAssertEqual(with["CODEX_HOME"], "/tmp/mu-guard")
        XCTAssertEqual(CodexCLI.userConfigURL(environment: with).path, "/tmp/mu-guard/config.toml", "тёплый Codex смотрит config.toml там")
        XCTAssertNil(without["MU_GUARD_PROBE"])
        XCTAssertEqual(without["CODEX_HOME"], ProcessInfo.processInfo.environment["CODEX_HOME"])
        XCTAssertNotNil(with["PATH"], "добавки не заменяют остальное окружение")
    }

    /// CI включает печать стека при падении (MU_CRASH_TRACE=1): обработчик сигналов стоит с загрузки тестов.
    func testCrashTraceIsInstalledWhenAsked() {
        let asked = ProcessInfo.processInfo.environment["MU_CRASH_TRACE"] == "1"
        XCTAssertEqual(mu_crash_trace_installed() == 1, asked)
    }
}
