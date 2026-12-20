import Foundation

/// Розмова Mac Utils ↔ MU Stream: рядки JSON через stdin і stdout окремого процесу (`--control`).
/// Лише прості команди й події: жодних кадрів, ключів чи внутрішніх структур. Змінюється тільки додаванням полів.
public enum ControlCommand: Equatable, Sendable {
    case connect(host: String, settings: StreamSettings)
    case disconnect
    case show
    case quit

    private struct Wire: Codable { var cmd: String; var host: String?; var settings: StreamSettings? }

    /// Незнайома команда чи зіпсований рядок — nil (старий компонент просто їх ігнорує).
    public init?(line: Data) {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: line) else { return nil }
        switch wire.cmd {
        case "connect":
            guard let host = wire.host else { return nil }
            self = .connect(host: host, settings: (wire.settings ?? StreamSettings()).sanitized)
        case "disconnect": self = .disconnect
        case "show": self = .show
        case "quit": self = .quit
        default: return nil
        }
    }
}

public enum ControlEvent: Equatable, Sendable {
    case hello
    case state(SessionState)
    case stats(StreamStats)
    /// Сказати людині (Mac Utils показує сповіщення). Додано пізніше: старий Mac Utils рядок ігнорує.
    case notice(String)
    /// Вікно сеансу закрито: Mac Utils завершує MU Stream, і значок зникає з Dock.
    case closed
    /// Людина натиснула «Відключитися» у вікні. Mac Utils спершу блокує Windows, потім надсилає `disconnect`.
    case disconnectRequested

    public static let version = 1

    private struct Wire: Encodable {
        var event: String
        var version: Int?
        var state: String?, pin: String?, reason: String?, message: String?
        var stats: StreamStats?
    }

    /// Один рядок JSON без переведення рядка.
    public var line: Data {
        var wire: Wire
        switch self {
        case .hello: wire = Wire(event: "hello", version: Self.version)
        case let .stats(stats): wire = Wire(event: "stats", stats: stats)
        case let .notice(text): wire = Wire(event: "notice", message: text)
        case .closed: wire = Wire(event: "closed")
        case .disconnectRequested: wire = Wire(event: "disconnect-requested")
        case let .state(state):
            wire = Wire(event: "state", state: state.name)
            if case let .pairing(pin) = state { wire.pin = pin }
            if case let .ended(reason) = state {
                switch reason {
                case .user: wire.reason = "user"
                case .host: wire.reason = "host"
                case let .failed(failure): (wire.reason, wire.message) = (failure.code, failure.message)
                }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(wire)) ?? Data("{}".utf8)
    }
}

extension SessionState {
    public var name: String {
        switch self {
        case .idle: "idle"
        case .checking: "checking"
        case .pairing: "pairing"
        case .launching: "launching"
        case .connecting: "connecting"
        case .waitingForVideo: "waiting-for-video"
        case .streaming: "streaming"
        case .ended: "ended"
        }
    }
}

/// Байти з каналу → цілі рядки. Надто довгий рядок відкидається разом із рештою до наступного.
public struct LineBuffer: Sendable {
    private var pending = Data(), skipping = false
    private let limit: Int
    public init(limit: Int = 65_536) { self.limit = limit }

    public mutating func append(_ chunk: Data) -> [Data] {
        var out: [Data] = []
        for part in chunk.split(separator: 0x0A, omittingEmptySubsequences: false).enumerated() {
            if part.offset > 0 {
                if !skipping, !pending.isEmpty { out.append(pending) }
                pending = Data()
                skipping = false
            }
            guard !skipping else { continue }
            pending += part.element
            if pending.count > limit { pending = Data(); skipping = true }
        }
        return out
    }
}
