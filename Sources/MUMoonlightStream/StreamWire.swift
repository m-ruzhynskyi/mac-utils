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
        case connect(host: String, settings: Settings)
        case disconnect
        case show
        case quit

        private struct Line: Encodable { var cmd: String; var host: String?; var settings: Settings? }

        /// Одна строка JSON без перевода строки.
        package var line: Data {
            let wire: Line
            switch self {
            case let .connect(host, settings): wire = Line(cmd: "connect", host: host, settings: settings)
            case .disconnect: wire = Line(cmd: "disconnect")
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
        }

        /// nil — испорченная строка или событие, которого эта версия Mac Utils не знает.
        package init?(line: Data) {
            guard let wire = try? JSONDecoder().decode(Line.self, from: line) else { return nil }
            switch wire.event {
            case "hello": self = .hello(version: wire.version ?? 0)
            case "stats":
                guard let stats = wire.stats else { return nil }
                self = .stats(stats)
            case "notice":
                guard let message = wire.message, !message.isEmpty else { return nil }
                self = .notice(message)
            case "closed": self = .closed
            case "disconnect-requested": self = .disconnectRequested
            case "state":
                switch wire.state {
                case "idle": self = .state(.idle)
                case "checking": self = .state(.checking)
                case "pairing": self = .state(.pairing(pin: wire.pin ?? ""))
                case "launching": self = .state(.launching)
                case "connecting": self = .state(.connecting)
                case "waiting-for-video": self = .state(.waitingForVideo)
                case "streaming": self = .state(.streaming)
                case "ended": self = .state(.ended(reason: wire.reason ?? "", message: wire.message))
                default: return nil
                }
            default: return nil
            }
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
