import Foundation

/// Разговор Mac Utils ↔ MU Stream: строки JSON через stdin и stdout отдельного процесса (`MUStream --control`).
/// Описание строк — своё, кода MU Stream (GPL-3.0) здесь нет: только формат команд и событий. Формат меняется только
/// добавлением полей и событий; незнакомое событие — nil, его пропускаем.
package enum StreamWire {
    /// Что просим у ПК. Поля как в команде `connect`.
    package struct Settings: Codable, Equatable, Sendable {
        package enum Codec: String, Codable, CaseIterable, Sendable { case auto, hevc, h264 }
        /// `window` — окно Mac; `space` — весь экран в своём пространстве; `cover` — без рамки поверх экрана.
        package enum Window: String, Codable, CaseIterable, Sendable { case window, space, cover }

        package var width: Int
        package var height: Int
        package var fps: Int
        package var bitrateKbps: Int
        /// true — `bitrateKbps` выбрал человек; false — «авто» (MU Stream считает, как Moonlight). nil — не передаётся:
        /// старая Mac Utils, MU Stream тогда считает выбором всё, кроме прежнего типового 25 000.
        package var customBitrate: Bool?
        package var codec: Codec
        package var yuv444: Bool
        package var window: Window
        package var sound = true
        package var macKeys = true
        /// Приложение ПК; пусто — Desktop.
        package var app = ""
        /// «Не менять масштаб Mac»; nil — не передаётся: MU Stream оставляет своё.
        package var keepScale: Bool?

        package init(width: Int, height: Int, fps: Int, bitrateKbps: Int, codec: Codec = .auto, yuv444: Bool = false, window: Window = .window) {
            self.width = width; self.height = height; self.fps = fps; self.bitrateKbps = bitrateKbps
            self.codec = codec; self.yuv444 = yuv444; self.window = window
        }
    }

    package enum Command: Equatable, Sendable {
        /// `id` — номер сеанса: события этого сеанса приходят с ним в поле `session`.
        case connect(host: String, settings: Settings, id: Int)
        case disconnect
        case show
        case quit
        /// Win+L в сеанс — запасная блокировка Windows без MU Link.
        case lock
        /// Ответ на `files-drag` (pc-files §6.2): принимать ли бросок и что написать в подсказке (уже переведено).
        case filesTarget(session: Int, on: Bool, text: String)
        /// Строка передачи на панели сеанса (pc-files §6.4); `text` nil — спрятать.
        case filesProgress(session: Int, text: String?, fraction: Double?, cancel: Bool)

        private struct Line: Encodable { var cmd: String; var host: String?; var id: Int?; var settings: Settings? }

        /// Одна строка JSON без перевода строки.
        package var line: Data {
            let wire: Line
            switch self {
            case let .filesTarget(session, on, text):
                return Self.encode(FilesLine(cmd: "files-target", session: session, on: on, text: text))
            case let .filesProgress(session, text, fraction, cancel):
                // `text: null` — спрятать строку; при тексте `fraction` есть всегда (null — без полосы).
                let share = fraction.map { (min(1, max(0, $0)) * 1000).rounded() / 1000 }
                return Self.encode(FilesLine(cmd: "files-progress", session: session, text: text, progress: text == nil ? nil : (share, cancel)))
            case let .connect(host, settings, id): wire = Line(cmd: "connect", host: host, id: id, settings: settings)
            case .disconnect: wire = Line(cmd: "disconnect")
            case .lock: wire = Line(cmd: "lock")
            case .show: wire = Line(cmd: "show")
            case .quit: wire = Line(cmd: "quit")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return (try? encoder.encode(wire)) ?? Data("{}".utf8)
        }

        /// `files-target` и `files-progress`: `text` пишется всегда (и null), `fraction` — null, если полосы нет.
        private struct FilesLine: Encodable {
            var cmd: String
            var session: Int
            var on: Bool?
            var text: String?
            var progress: (fraction: Double?, cancel: Bool)?

            enum Key: String, CodingKey { case cmd, session, on, text, fraction, cancel }

            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: Key.self)
                try c.encode(cmd, forKey: .cmd)
                try c.encode(session, forKey: .session)
                try c.encodeIfPresent(on, forKey: .on)
                try c.encode(text, forKey: .text)
                if let progress {
                    try c.encode(progress.fraction, forKey: .fraction)
                    try c.encode(progress.cancel, forKey: .cancel)
                }
            }
        }

        private static func encode(_ line: some Encodable) -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return (try? encoder.encode(line)) ?? Data("{}".utf8)
        }
    }

    /// Точка на картинке потока, пиксели сеанса; начало — левый верхний угол (pc-files §6).
    package struct Point: Codable, Equatable, Sendable {
        package var x: Int
        package var y: Int
        package init(x: Int, y: Int) { self.x = x; self.y = y }
    }

    /// Перетаскивание файлов над окном (pc-files §6.1).
    package enum DragPhase: String, Codable, Sendable { case enter, move, exit }

    package enum State: Equatable, Sendable {
        case idle, checking, launching, connecting, waitingForVideo, streaming
        case pairing(pin: String)
        /// `reason`: `user`, `host` или код ошибки; `message` — пояснение для человека.
        case ended(reason: String, message: String?)

        /// Сеанс идёт: от проверки ПК до конца.
        package var isActive: Bool {
            switch self {
            case .idle, .ended: return false
            default: return true
            }
        }
    }

    package struct Stats: Codable, Equatable, Sendable {
        package var fps = 0.0
        package var rttMs: Int?
        package var lossPercent = 0.0
        package var decodeMs = 0.0
        package var mbps = 0.0
        package init() {}
    }

    package enum Event: Equatable, Sendable {
        case hello(version: Int)
        case state(State)
        case stats(Stats)
        /// Сказать человеку.
        case notice(String)
        /// Окно сеанса закрыто — MU Stream можно завершать.
        case closed
        /// «Отключиться» в окне: Mac Utils сначала блокирует Windows, потом шлёт `disconnect`.
        case disconnectRequested
        /// Над окном тянут файлы (pc-files §6.1): `count` элементов, точка на картинке или nil (чёрная полоса).
        case filesDrag(phase: DragPhase, count: Int, point: Point?)
        /// Файлы брошены (pc-files §6.3): пути POSIX, точка броска, `truncated` — не все пути влезли в строку.
        case filesDropped(paths: [String], point: Point?, truncated: Bool)
        /// «Отменить» передачу на панели сеанса (pc-files §6.4).
        case filesCancel
        /// «Не менять масштаб Mac» переключили в меню MU Stream.
        case keepScale(Bool)

        private struct Line: Decodable {
            var event: String
            var version: Int?
            var state: String?, pin: String?, reason: String?, message: String?
            var stats: Stats?
            var session: Int?
            var phase: String?, count: Int?, point: Point?
            var paths: [String]?, truncated: Bool?
            var on: Bool?
        }

        /// nil — испорченная строка или событие, которого эта версия Mac Utils не знает.
        package init?(line: Data) {
            guard let parsed = Self.parse(line) else { return nil }
            self = parsed.event
        }

        /// Событие и номер сеанса, к которому оно относится (nil — MU Stream старше, номеров нет).
        package static func parse(_ line: Data) -> (event: Event, session: Int?)? {
            guard let wire = try? JSONDecoder().decode(Line.self, from: line), let event = event(wire) else { return nil }
            return (event, wire.session)
        }

        private static func event(_ wire: Line) -> Event? {
            let result: Event
            switch wire.event {
            case "hello": result = .hello(version: wire.version ?? 0)
            case "stats":
                guard let stats = wire.stats else { return nil }
                result = .stats(stats)
            case "notice":
                guard let message = wire.message, !message.isEmpty else { return nil }
                result = .notice(message)
            case "closed": result = .closed
            case "disconnect-requested": result = .disconnectRequested
            case "files-drag":
                guard let phase = wire.phase.flatMap(DragPhase.init(rawValue:)) else { return nil }
                result = .filesDrag(phase: phase, count: max(0, wire.count ?? 0), point: wire.point)
            case "files-dropped":
                guard let paths = wire.paths else { return nil }
                result = .filesDropped(paths: paths, point: wire.point, truncated: wire.truncated ?? false)
            case "files-cancel": result = .filesCancel
            case "keep-scale":
                guard let on = wire.on else { return nil }
                result = .keepScale(on)
            case "state":
                switch wire.state {
                case "idle": result = .state(.idle)
                case "checking": result = .state(.checking)
                case "pairing": result = .state(.pairing(pin: wire.pin ?? ""))
                case "launching": result = .state(.launching)
                case "connecting": result = .state(.connecting)
                case "waiting-for-video": result = .state(.waitingForVideo)
                case "streaming": result = .state(.streaming)
                case "ended": result = .state(.ended(reason: wire.reason ?? "", message: wire.message))
                default: return nil
                }
            default: return nil
            }
            return result
        }
    }

    /// Байты из канала → целые строки. Слишком длинная строка отбрасывается вместе с остатком до следующей.
    package struct Lines: Sendable {
        private var pending = Data(), skipping = false
        private let limit: Int
        package init(limit: Int = 65_536) { self.limit = limit }

        package mutating func append(_ chunk: Data) -> [Data] {
            var out: [Data] = []
            for (i, part) in chunk.split(separator: 0x0A, omittingEmptySubsequences: false).enumerated() {
                if i > 0 {
                    if !skipping, !pending.isEmpty { out.append(pending) }
                    pending = Data()
                    skipping = false
                }
                guard !skipping else { continue }
                pending += part
                if pending.count > limit { pending = Data(); skipping = true }
            }
            return out
        }
    }
}
