import CoreMedia
import Foundation
import MUStreamCore
@testable import MUStreamEngine

/// З’єднання без мережі: одразу «показує» перший кадр і записує, що й коли просили.
final class FakeLink: StreamLink, @unchecked Sendable {
    private let lock = NSLock(), holdStop: Bool
    private var entries: [String] = [], onEvent: (@Sendable (StreamConnection.Event) -> Void)?, done: (@Sendable () -> Void)?

    init(holdStop: Bool = false) { self.holdStop = holdStop }

    var log: [String] { lock.withLock { entries } }
    func note(_ entry: String) { lock.withLock { entries.append(entry) } }
    func emit(_ event: StreamConnection.Event) { lock.withLock { onEvent }?(event) }

    func start(host: HostAddress, info: ServerInfo, rtsp: String?, settings: StreamSettings, key: Data, iv: Data,
               onFrame: @escaping @Sendable (CMSampleBuffer) -> Void, onEvent: @escaping @Sendable (StreamConnection.Event) -> Void) {
        note("start")
        lock.withLock { self.onEvent = onEvent }
        onEvent(.stage("тест"))
        onEvent(.connected)
        onEvent(.firstFrame)
    }

    func stop(_ done: (@Sendable () -> Void)?) {
        note("stop")
        if holdStop { lock.withLock { self.done = done } } else { done?() }
    }

    func finishStop() { lock.withLock { done }?() }
    func waitUntilStopped(seconds: Double) { note("wait") }
    func snapshot() -> StreamStats? { nil }
}
