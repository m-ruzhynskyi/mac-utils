import Foundation
import MUStreamCore

/// Події для Mac Utils. Пише окрема черга: якщо той бік перестав читати, вікно не зависає, а статистика пропускається.
final class ControlOutput: @unchecked Sendable {
    private let file: FileHandle
    private let queue = DispatchQueue(label: "mustream.control")
    private let lock = NSLock()
    private var waiting = 0

    init(_ file: FileHandle) { self.file = file }

    func send(_ event: ControlEvent, session: Int? = nil) {
        let accepted = lock.withLock {
            if case .stats = event, waiting >= 4 { return false }
            guard waiting < 1000 else { return false }
            waiting += 1
            return true
        }
        guard accepted else { return }
        queue.async { [self] in
            try? file.write(contentsOf: event.line(session: session) + Data([0x0A]))
            lock.withLock { waiting -= 1 }
        }
    }

    /// Перед виходом: дати дописати останні події, але не чекати на того, хто не читає.
    func flush(seconds: Double) {
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        _ = done.wait(timeout: .now() + seconds)
    }
}
