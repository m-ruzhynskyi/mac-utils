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

        private struct Line: Encodable { var cmd: String; var host: String?; var id: Int?; var settings: Settings? }

        /// Одна строка JSON без перевода строки.
        package var line: Data {
            let wire: Line
            switch self {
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
    }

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

        private struct Line: Decodable {
            var event: String
            var version: Int?
            var state: String?, pin: String?, reason: String?, message: String?
            var stats: Stats?
            var session: Int?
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
