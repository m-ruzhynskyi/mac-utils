import Foundation

/// Розмова Mac Utils ↔ MU Stream: рядки JSON через stdin і stdout окремого процесу (`--control`).
/// Лише прості команди й події: жодних кадрів, ключів чи внутрішніх структур. Змінюється тільки додаванням полів.
public enum ControlCommand: Equatable, Sendable {
    /// `id` — номер сеансу від Mac Utils: події цього сеансу несуть його в полі `session`, тож запізнілі події попереднього
    /// (його `ended`, `closed`) Mac Utils відрізнить від нових. nil — Mac Utils старша, номерів немає.
    case connect(host: String, settings: StreamSettings, id: Int? = nil)
    case disconnect
    case show
    case quit
    /// Win+L у сеанс: запасне блокування Windows, коли Mac Utils не має MU Link.
    case lock
    /// Відповідь Mac Utils на `files-drag`: чи прийме вона файли (`on`) і що написати в підказці.
    case filesTarget(on: Bool, text: String?, session: Int?)
    /// Прогрес передачі на панелі сеансу; `text == nil` — сховати. `fraction` 0…1 або nil (невідомо).
    case filesProgress(text: String?, fraction: Double?, cancel: Bool, session: Int?)

    private struct Wire: Codable {
        var cmd: String; var host: String?; var settings: StreamSettings?; var id: Int?
        var session: Int?, on: Bool?, text: String?, fraction: Double?, cancel: Bool?
    }

    /// Незнайома команда чи зіпсований рядок — nil (старий компонент просто їх ігнорує).
    public init?(line: Data) {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: line) else { return nil }
        switch wire.cmd {
        case "connect":
            guard let host = wire.host else { return nil }
            self = .connect(host: host, settings: (wire.settings ?? StreamSettings()).sanitized, id: wire.id)
        case "disconnect": self = .disconnect
        case "lock": self = .lock
        case "show": self = .show
        case "quit": self = .quit
        case "files-target": self = .filesTarget(on: wire.on ?? false, text: wire.text, session: wire.session)
        case "files-progress":
            self = .filesProgress(text: wire.text, fraction: wire.fraction.map { min(max($0, 0), 1) }, cancel: wire.cancel ?? false, session: wire.session)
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
    /// Над вікном тягнуть файли з Finder: `phase` — enter, move чи exit; `point` — пікселі картинки ПК, nil — поза нею.
    case filesDrag(phase: DragPhase, count: Int, point: StreamPoint?)
    /// Файли кинули у вікно (після `files-target` з `on`): шляхи — як перетягнули, без повторів; що не влізло — `truncated`.
    case filesDropped(paths: [String], point: StreamPoint?, truncated: Bool)
    /// «Скасувати» передачу на панелі сеансу.
    case filesCancel
    /// «Не змінювати масштаб Mac» перемкнули в меню MU Stream: Mac Utils запам’ятовує, щоб наступний `connect` не повернув старе.
    case keepScale(Bool)

    public enum DragPhase: String, Sendable { case enter, move, exit }

    /// Межа рядка в Mac Utils (`StreamWire.Lines`), з запасом.
    public static let lineLimit = 65_000

    /// `files-dropped`, що влазить у рядок: шляхи без повторів, у тому ж порядку; що не влізло, не шлеться.
    public static func filesDropped(_ paths: [String], point: StreamPoint?, session: Int?) -> ControlEvent {
        var seen = Set<String>(), unique: [String] = []
        for path in paths where seen.insert(path).inserted { unique.append(path) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var size = ControlEvent.filesDropped(paths: [], point: point, truncated: true).line(session: session).count
        var fitting: [String] = []
        for path in unique {
            let cost = ((try? encoder.encode(path))?.count ?? lineLimit) + (fitting.isEmpty ? 0 : 1)
            guard size + cost <= lineLimit else { return .filesDropped(paths: fitting, point: point, truncated: true) }
            size += cost
            fitting.append(path)
        }
        return .filesDropped(paths: fitting, point: point, truncated: false)
    }

    public static let version = 1

    private struct Wire: Encodable {
        var event: String
        var version: Int?
        var state: String?, pin: String?, reason: String?, message: String?
        var stats: StreamStats?
        var session: Int?
        var phase: String?, count: Int?, paths: [String]?, truncated: Bool?, on: Bool?
        /// Подвійна необов’язковість: `.some(nil)` пише `"point":null` (поза картинкою), `nil` — поля немає.
        var point: StreamPoint??
    }

    /// Один рядок JSON без переведення рядка.
    public var line: Data { line(session: nil) }

    /// З номером сеансу (`connect.id`), до якого подія належить; nil — без поля.
    public func line(session: Int?) -> Data {
        var wire: Wire
        switch self {
        case .hello: wire = Wire(event: "hello", version: Self.version)
        case let .stats(stats): wire = Wire(event: "stats", stats: stats)
        case let .notice(text): wire = Wire(event: "notice", message: text)
        case .closed: wire = Wire(event: "closed")
        case .disconnectRequested: wire = Wire(event: "disconnect-requested")
        case let .filesDrag(phase, count, point):
            wire = Wire(event: "files-drag")
            (wire.phase, wire.count, wire.point) = (phase.rawValue, count, .some(point))
        case let .filesDropped(paths, point, truncated):
            wire = Wire(event: "files-dropped")
            (wire.paths, wire.point, wire.truncated) = (paths, .some(point), truncated)
        case .filesCancel: wire = Wire(event: "files-cancel")
        case let .keepScale(on): wire = Wire(event: "keep-scale", on: on)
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
        if case .stats = self {} else if case .hello = self {} else { wire.session = session }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(wire)) ?? Data("{}".utf8)
    }
}

/// Точка на картинці ПК у пікселях потоку, від лівого верхнього кута.
public struct StreamPoint: Codable, Equatable, Sendable {
    public var x, y: Int
    public init(x: Int, y: Int) { (self.x, self.y) = (x, y) }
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
