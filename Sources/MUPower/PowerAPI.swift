import Foundation

// Ответы read-only API power-bot (`Tools/power-bot/README.md`). Время — ISO 8601 (UTC): в пояс Mac переводится при показе.

package enum PowerState: String, Codable, Sendable { case on, off, unknown }

package struct PowerStatus: Codable, Equatable, Sendable {
    package struct Next: Codable, Equatable, Sendable {
        package var type: String
        package var at: Date
        package var until: Date?
        package init(type: String, at: Date, until: Date? = nil) { self.type = type; self.at = at; self.until = until }
    }
    package struct Sensor: Codable, Equatable, Sendable {
        package var kind: String
        package var online: Bool
        package init(kind: String, online: Bool) { self.kind = kind; self.online = online }
    }
    package var now: Date
    package var power: PowerState
    /// Почему «неизвестно»: `starting`, `stale`.
    package var reason: String?
    package var since: Date?
    package var source: String?
    package var lastCheckAt: Date?
    package var pollSec: Int
    package var sensors: [Sensor]
    package var cloud: String?
    package var next: Next?
    package var group: String?

    package init(now: Date, power: PowerState, reason: String? = nil, since: Date? = nil, source: String? = "lamp",
                 lastCheckAt: Date? = nil, pollSec: Int = 60, sensors: [Sensor] = [], cloud: String? = "ok", next: Next? = nil, group: String? = nil) {
        self.now = now; self.power = power; self.reason = reason; self.since = since; self.source = source
        self.lastCheckAt = lastCheckAt; self.pollSec = pollSec; self.sensors = sensors; self.cloud = cloud; self.next = next; self.group = group
    }

    /// Роутер дома: в сети / нет; nil — бот о нём не знает.
    package var routerOnline: Bool? { sensors.first { $0.kind == "router" }?.online }
}

/// Промежуток; `end == nil` — ещё идёт.
package struct PowerSpan: Codable, Equatable, Sendable {
    package var start: Date
    package var end: Date?
    package var kind: String?
    package init(start: Date, end: Date?, kind: String? = nil) { self.start = start; self.end = end; self.kind = kind }
}

package struct PowerSchedule: Codable, Equatable, Sendable {
    package struct Day: Codable, Equatable, Sendable {
        /// Дата дома, `YYYY-MM-DD`.
        package var date: String
        /// Начало этих суток дома.
        package var dayStart: Date
        /// `applies`, `waiting`, `emergency`.
        package var status: String
        package init(date: String, dayStart: Date, status: String) { self.date = date; self.dayStart = dayStart; self.status = status }
    }
    package var group: String?
    package var fetchedAt: Date?
    package var days: [Day]
    /// Отключения по графику, уже склеенные через полночь дома.
    package var outages: [PowerSpan]

    package init(group: String? = nil, fetchedAt: Date? = nil, days: [Day], outages: [PowerSpan]) {
        self.group = group; self.fetchedAt = fetchedAt; self.days = days; self.outages = outages
    }

    package var emergency: Bool { days.contains { $0.status == "emergency" } }
}

package struct PowerHistory: Codable, Equatable, Sendable {
    package var from: Date
    package var trackingSince: Date
    package var outages: [PowerSpan]
    /// «Нет данных».
    package var gaps: [PowerSpan]
    package init(from: Date, trackingSince: Date, outages: [PowerSpan], gaps: [PowerSpan]) {
        self.from = from; self.trackingSince = trackingSince; self.outages = outages; self.gaps = gaps
    }
}

package enum PowerJSON {
    /// Бот пишет время с миллисекундами (`toISOString`) и без них (график).
    package static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = date(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "не дата: \(text)"))   // l10n: data — текст ошибки декодера, не интерфейс
        }
        return decoder
    }

    package static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}
