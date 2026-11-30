import Darwin
import Foundation
@testable import MUAIBackend

/// Подставные codex и claude тестов подсказчика: `/bin/sh` со скриптом, метка теста — в имени файла (видна в `ps`).
enum FakeCLIProcesses {
    /// Живые процессы скриптов с меткой: sh (его `sleep` и прочее — потомки, по имени их не найти).
    static func shells(marker: String) -> [pid_t] {
        let pipe = Pipe()
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,command="]
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n")
            .filter { $0.contains("/bin/sh") && $0.contains(marker) }
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? "") }
    }

    /// Конец теста: SIGKILL скриптам и всем их потомкам. Раньше убивался только sh, а его `sleep 30` жил дальше, держал
    /// трубы открытыми и доживал до чужих тестов шарда. Дерево собирается до сигналов: убитый sh отдаёт детей launchd.
    static func killAll(marker: String) {
        let tree = shells(marker: marker).flatMap { ProcessTree.descendants(of: $0) + [$0] }
        for pid in tree { kill(pid, SIGKILL) }
    }
}

/// Ожидание не дольше `seconds`: зависший прогрев или выключение — провал теста с понятным текстом, а не шард,
/// который молчит до тайм-аута шага CI (35 мин) без имени теста. Таймер — на очереди GCD, не на пуле задач Swift:
/// срабатывает, даже если пул занят. Зависшая операция отменяется и брошена — её процессы убьёт `tearDown`.
func bounded<T: Sendable>(_ seconds: TimeInterval, _ what: String,
                          _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
        let once = ResumeOnce(continuation)
        let work = Task {
            do { once.resume(.success(try await operation())) } catch { once.resume(.failure(error)) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            work.cancel()
            once.resume(.failure(BoundedTimeout(what: what, seconds: seconds)))
        }
    }
}

struct BoundedTimeout: LocalizedError, Equatable {
    var what: String
    var seconds: TimeInterval
    var errorDescription: String? { "\(what): нет ответа за \(Int(seconds)) с" }
}

private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }

    func resume(_ result: Result<T, Error>) {
        let pending: CheckedContinuation<T, Error>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(with: result)
    }
}
