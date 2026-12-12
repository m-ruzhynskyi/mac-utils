import Foundation
import MUL10n

/// Что показывать о свете. Всё — чистые функции: проверяются без сети и окон.
package enum PowerPhase: Equatable, Sendable {
    /// Адрес или токен не заданы.
    case unconfigured
    /// Первый запрос ещё не вернулся.
    case connecting
    case on(since: Date)
    case off(since: Date)
    case unknown(PowerUnknown)

    package var isOff: Bool { if case .off = self { return true }; return false }
}

package enum PowerUnknown: Equatable, Sendable {
    /// Pi не отвечает.
    case piSilent
    /// Токен не подошёл.
    case unauthorized
    /// Бот отвечает, но давно не проверял свет.
    case stale
    /// Бот только запустился.
    case starting
}

/// Последний ответ `/status` и когда он пришёл.
package struct PowerReading: Equatable, Sendable {
    package var status: PowerStatus
    package var receivedAt: Date
    package init(status: PowerStatus, receivedAt: Date) { self.status = status; self.receivedAt = receivedAt }
}

package enum PowerModel {
    /// Ответа нет дольше — «Pi не отвечает» (три опроса раз в 30 с).
    package static let silentAfter: TimeInterval = 100

    package static func phase(configured: Bool, reading: PowerReading?, failure: PowerUnknown?, now: Date) -> PowerPhase {
        guard configured else { return .unconfigured }
        if failure == .unauthorized { return .unknown(.unauthorized) }
        guard let reading else { return failure.map(PowerPhase.unknown) ?? .connecting }
        // Старое состояние за текущее не выдаётся.
        if now.timeIntervalSince(reading.receivedAt) > silentAfter { return .unknown(.piSilent) }
        let s = reading.status
        guard s.power != .unknown, let since = s.since else { return .unknown(s.reason == "starting" ? .starting : .stale) }
        // Возраст проверки — по часам Pi (`now` из того же ответа) плюс время с получения: расхождение часов не мешает.
        let limit = max(180, TimeInterval(3 * s.pollSec))
        if let check = s.lastCheckAt, s.now.timeIntervalSince(check) + now.timeIntervalSince(reading.receivedAt) > limit + silentAfter {
            return .unknown(.stale)
        }
        return s.power == .on ? .on(since: since) : .off(since: since)
    }

    // MARK: - Сутки на Mac

    /// Кусок суток: доли от 0 до 1 (в сутки перевода часов их длина 23 или 25 часов).
    package struct Segment: Equatable, Sendable {
        package var from: Double
        package var to: Double
        package init(from: Double, to: Double) { self.from = from; self.to = to }
    }

    package static func day(_ date: Date, calendar: Calendar) -> DateInterval {
        calendar.dateInterval(of: .day, for: date) ?? DateInterval(start: calendar.startOfDay(for: date), duration: 86_400)
    }

    /// Что из промежутков попадает в эти сутки. Открытый промежуток идёт до `now`.
    package static func segments(_ spans: [PowerSpan], in day: DateInterval, now: Date) -> [Segment] {
        spans.compactMap { span in
            let a = max(span.start, day.start), b = min(span.end ?? now, day.end)
            guard b > a else { return nil }
            return Segment(from: a.timeIntervalSince(day.start) / day.duration, to: b.timeIntervalSince(day.start) / day.duration)
        }
    }

    /// Отключения по графику, задевающие сутки Mac, — целиком: через полночь одной записью.
    package static func outages(_ schedule: PowerSchedule, in day: DateInterval) -> [PowerSpan] {
        schedule.outages.filter { $0.start < day.end && ($0.end ?? .distantFuture) > day.start }.sorted { $0.start < $1.start }
    }

    /// Есть ли график на все эти сутки: сутки Mac могут захватывать два дня дома.
    package static func isPublished(_ schedule: PowerSchedule, day: DateInterval) -> Bool {
        let covered = schedule.days.filter { $0.status == "applies" }
            .map { DateInterval(start: $0.dayStart, duration: 86_400) }
            .filter { $0.start < day.end && $0.end > day.start }
        guard let first = covered.map(\.start).min(), let last = covered.map(\.end).max() else { return false }
        // Час запаса — сутки перевода часов.
        return first <= day.start.addingTimeInterval(3_600) && last >= day.end.addingTimeInterval(-3_600)
    }

    package static func nextOutage(_ schedule: PowerSchedule?, after now: Date) -> PowerSpan? {
        schedule?.outages.filter { $0.start > now }.min { $0.start < $1.start }
    }

    package static func currentOutage(_ schedule: PowerSchedule?, at now: Date) -> PowerSpan? {
        schedule?.outages.first { $0.start <= now && ($0.end ?? .distantFuture) > now }
    }

    private static func overlap(_ spans: [PowerSpan], _ interval: DateInterval, now: Date) -> TimeInterval {
        spans.reduce(0) { total, span in
            total + max(0, min(span.end ?? now, interval.end).timeIntervalSince(max(span.start, interval.start)))
        }
    }

    /// Сколько без света в этих сутках; nil — об этих сутках ничего не известно.
    package static func offTime(_ history: PowerHistory, in day: DateInterval, now: Date) -> TimeInterval? {
        let start = max(day.start, history.trackingSince, history.from), end = min(day.end, now)
        guard end > start else { return nil }
        let known = DateInterval(start: start, end: end)
        if known.duration - overlap(history.gaps, known, now: now) < 60 { return nil }
        var off = 0.0
        for outage in history.outages {
            let a = max(outage.start, known.start), b = min(outage.end ?? now, known.end)
            guard b > a else { continue }
            off += b.timeIntervalSince(a) - overlap(history.gaps, DateInterval(start: a, end: b), now: now)
        }
        return max(0, off)
    }

    package struct WeekDay: Equatable, Sendable {
        package var date: Date
        package var off: TimeInterval?
    }

    /// Семь суток Mac, последние — сегодня.
    package static func week(_ history: PowerHistory, now: Date, calendar: Calendar) -> [WeekDay] {
        (0..<7).reversed().compactMap { back in
            guard let date = calendar.date(byAdding: .day, value: -back, to: now) else { return nil }
            let interval = day(date, calendar: calendar)
            return WeekDay(date: interval.start, off: offTime(history, in: interval, now: now))
        }
    }
}

/// Тексты. Время — в поясе переданного календаря (в приложении — пояс Mac).
package struct PowerText: Sendable {
    package var calendar: Calendar

    package init(calendar: Calendar = .autoupdatingCurrent) { self.calendar = calendar }

    /// `pattern` — русский вид; `template` — набор полей, порядок которых в uk и en берётся из локали.
    private func format(_ date: Date, _ pattern: String, template: String? = nil) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        if let template {
            MUL10n.setDateFormat(f, russian: pattern, template: template)
        } else {
            f.locale = MUL10n.locale
            f.dateFormat = pattern
        }
        return f.string(from: date)
    }

    /// «3 нояб.» / «Nov 3».
    private func day(_ date: Date) -> String { format(date, "d MMM", template: "dMMM") }

    package func clock(_ date: Date) -> String { format(date, "HH:mm") }
    package func weekday(_ date: Date) -> String { format(date, "EEEEEE").lowercased() }
    package func span(_ s: PowerSpan) -> String { "\(clock(s.start))–\(s.end.map(clock) ?? "…")" }

    /// «в 18:00», «завтра в 08:00», «вчера в 23:10», «3 нояб. в 05:00».
    package func when(_ date: Date, now: Date) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return L("в %@", clock(date))
        case 1: return L("завтра в %@", clock(date))
        case -1: return L("вчера в %@", clock(date))
        default: return L("%@ в %@", day(date), clock(date))
        }
    }

    /// То же без предлога: «18:00», «завтра 08:00», «3 нояб. 05:00» — для подписей в столбик.
    package func whenCompact(_ date: Date, now: Date) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return clock(date)
        case 1: return L("завтра %@", clock(date))
        case -1: return L("вчера %@", clock(date))
        default: return "\(day(date)) \(clock(date))"
        }
    }

    package static func duration(_ seconds: TimeInterval) -> String {
        let m = max(1, Int((seconds / 60).rounded()))
        let h = m / 60
        if h == 0 { return L("%lld мин", m) }
        return m % 60 == 0 ? L("%lld ч", h) : L("%lld ч %lld мин", h, m % 60)
    }

    /// «8,5», «6».
    package static func hours(_ seconds: TimeInterval) -> String {
        let h = (seconds / 360).rounded() / 10
        return h == h.rounded() ? String(Int(h)) : String(format: "%.1f", locale: MUL10n.locale, h)
    }

    package func title(_ phase: PowerPhase, now: Date) -> String {
        switch phase {
        case .unconfigured: return L("Свет дома не настроен")
        case .connecting: return L("Узнаю, есть ли свет…")
        case let .on(since): return L("Свет есть %@", Self.duration(now.timeIntervalSince(since)))
        case let .off(since): return L("Света нет %@", Self.duration(now.timeIntervalSince(since)))
        case .unknown: return L("Состояние неизвестно")
        }
    }

    package func subtitle(_ phase: PowerPhase, reading: PowerReading?, now: Date) -> String {
        let source = switch reading?.status.source {
        case "router": L("по роутеру · точность ниже")
        case "ups": L("по ДБЖ ПК")
        default: L("по лампочке")
        }
        // «Было» — только как прошлое, со временем.
        let last: String? = reading.flatMap { r in
            guard r.status.power != .unknown else { return nil }
            return r.status.power == .on ? L("в %@ свет был", clock(r.receivedAt)) : L("в %@ свет отсутствовал", clock(r.receivedAt))
        }
        switch phase {
        case .unconfigured: return L("Задайте адрес Pi и токен в настройках")
        case .connecting: return L("Жду ответ Pi")
        case let .on(since), let .off(since):
            let cloud = reading?.status.cloud == "error" ? " · " + L("облако Tapo не отвечает") : ""
            return L("с %@", clock(since)) + " · \(source)\(cloud)"
        case .unknown(.piSilent):
            return [last, L("Pi не отвечает")].compactMap { $0 }.joined(separator: " · ")
        case .unknown(.unauthorized): return L("Токен не подошёл — задайте его заново")
        case .unknown(.stale): return [last, L("бот давно не проверял свет")].compactMap { $0 }.joined(separator: " · ")
        case .unknown(.starting): return L("Бот только запустился")
        }
    }

    /// Подпись рядом со значком ПК.
    package func barLabel(_ phase: PowerPhase, schedule: PowerSchedule?, mode: PowerBarMode, soon: TimeInterval, now: Date) -> PowerBarLabel? {
        guard mode != .never else { return nil }
        switch phase {
        case .unconfigured, .connecting: return nil
        case let .off(since): return PowerBarLabel(text: L("нет %@", Self.duration(now.timeIntervalSince(since))), tone: .off)
        case let .on(since):
            if let next = PowerModel.nextOutage(schedule, after: now), next.start.timeIntervalSince(now) <= soon {
                return PowerBarLabel(text: L("через %@", Self.duration(next.start.timeIntervalSince(now))), tone: .soon)
            }
            return mode == .always ? PowerBarLabel(text: Self.duration(now.timeIntervalSince(since)), tone: .plain) : nil
        case .unknown: return PowerBarLabel(text: L("свет —"), tone: .unknown)
        }
    }
}

package enum PowerBarMode: String, CaseIterable, Sendable { case notable, always, never }

package struct PowerBarLabel: Equatable, Sendable {
    package enum Tone: Sendable { case plain, soon, off, unknown }
    package var text: String
    package var tone: Tone
    package init(text: String, tone: Tone) { self.text = text; self.tone = tone }
}

/// События ДБЖ рабочего ПК, замеченные этим Mac (в ПК-части истории нет). Поля приносит приложение — без зависимости
/// от модуля ДБЖ.
package struct PowerUPS: Equatable, Sendable {
    package var name: String
    /// nil — ПК не на связи; тогда `note` — что известно (последние данные или «выключился»).
    package var onBattery: Bool?
    package var percent: Int?
    package var minutesLeft: Int?
    package var onBatterySec: Int?
    package var note: String?

    package init(name: String, onBattery: Bool?, percent: Int? = nil, minutesLeft: Int? = nil, onBatterySec: Int? = nil, note: String? = nil) {
        self.name = name; self.onBattery = onBattery; self.percent = percent; self.minutesLeft = minutesLeft
        self.onBatterySec = onBatterySec; self.note = note
    }

    package var title: String {
        switch onBattery {
        case .none: return name
        case .some(false): return L("%@ · от сети", name)
        case .some(true): return L("%@ · от батареи", name) + (onBatterySec.map { " \(PowerText.duration(TimeInterval($0)))" } ?? "")
        }
    }

    package var subtitle: String {
        guard onBattery != nil else { return note ?? L("ПК не в сети") }
        var parts = [percent.map { L("заряд %lld %%", $0) } ?? L("заряд: ДБЖ не сообщает"),
                     minutesLeft.map { L("осталось %lld мин", $0) } ?? L("осталось: —")]
        if let note { parts.append(note) }
        return parts.joined(separator: " · ")
    }
}

package struct PowerUPSEvent: Codable, Equatable, Sendable {
    package var at: Date
    package var onBattery: Bool
    package init(at: Date, onBattery: Bool) { self.at = at; self.onBattery = onBattery }
    package var text: String { onBattery ? L("переход на батарею") : L("сеть вернулась") }
}

package struct PowerUPSLog: Codable, Equatable, Sendable {
    package static let limit = 5
    /// Свежие — первыми.
    package private(set) var events: [PowerUPSEvent] = []
    private var last: Bool?

    package init() {}

    /// Только смена, увиденная на связи: первое показание — не событие.
    package mutating func note(onBattery: Bool?, at: Date) {
        guard let onBattery else { return }
        if let last, last != onBattery {
            events = Array(([PowerUPSEvent(at: at, onBattery: onBattery)] + events).prefix(Self.limit))
        }
        last = onBattery
    }
}
