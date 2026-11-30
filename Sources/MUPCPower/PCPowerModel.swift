import Foundation

/// ДБЖ ПК (MOON-7): состояние из MU Link `status.power` (`docs/mu-link-protocol.md` §6.3), без зависимости от MU Link —
/// приложение переносит поля сюда. ПК при пропаже света выключает приложение ДБЖ (ViewPower) по своим настройкам;
/// Mac только показывает состояние и уведомляет.
package struct UPSReading: Equatable, Sendable {
    package enum Source: String, Sendable { case ac, battery, unknown }
    package enum Via: String, Sendable { case viewpower, nut, windows }

    package var source: Source
    package var percent: Int?
    package var minutesLeft: Int?
    package var via: Via?
    package var onBatterySec: Int?
    package var low: Bool

    package init(source: Source = .unknown, percent: Int? = nil, minutesLeft: Int? = nil, via: Via? = nil, onBatterySec: Int? = nil,
                 low: Bool = false) {
        self.source = source; self.percent = percent; self.minutesLeft = minutesLeft; self.via = via
        self.onBatterySec = onBatterySec; self.low = low
    }
}

/// Что известно о ДБЖ сейчас: показание, когда пришло и на связи ли ПК.
package struct UPSSnapshot: Equatable, Sendable {
    package var reading: UPSReading
    /// Время получения `status` (время на батарее между кадрами Mac ведёт сам).
    package var receivedAt: Date
    package var online: Bool
    package var pcName: String
    /// Сколько работает Windows на момент кадра, с (`status.uptime`): по нему видно, что ПК перезапускался.
    package var uptime: Int?

    package init(reading: UPSReading, receivedAt: Date, online: Bool, pcName: String, uptime: Int? = nil) {
        self.reading = reading; self.receivedAt = receivedAt; self.online = online
        self.pcName = pcName.isEmpty ? "ПК" : pcName
        self.uptime = uptime
    }

    /// На батарее ПК шлёт `status` раз в 10 с (§6.3). Кадр «пропал свет» старше 25 с — устарел (сон Mac, переподключение,
    /// ПК пропал): по нему ни уведомлений, ни окна.
    package static let staleAfter: TimeInterval = 25

    package func isStale(now: Date) -> Bool {
        UPSPhase.of(reading).isOutage && now.timeIntervalSince(receivedAt) > Self.staleAfter
    }
}

/// Последнее, что ПК сообщил о ДБЖ: без связи показываем это, а не «ДБЖ не найден».
package struct UPSLast: Codable, Equatable, Sendable {
    package var pcName: String
    /// Время кадра.
    package var at: Date
    package var onBattery: Bool
    package var percent: Int?
    /// Связь пропала, пока ПК был на батарее.
    package var offAt: Date?

    /// Обрыв позже этого после кадра «на батарее» (на батарее кадр раз в 10 с, тишина — 15 с) — уже не про выключение.
    package static let offWithin: TimeInterval = 60

    package init(pcName: String, at: Date, onBattery: Bool, percent: Int? = nil, offAt: Date? = nil) {
        self.pcName = pcName; self.at = at; self.onBattery = onBattery; self.percent = percent; self.offAt = offAt
    }

    /// nil — кадр без сведений о ДБЖ (не найден, ViewPower закрылся раньше выключения): прежнее не затирается.
    package init?(_ s: UPSSnapshot) {
        let phase = UPSPhase.of(s.reading)
        guard phase != .unknown else { return nil }
        self.init(pcName: s.pcName, at: s.receivedAt, onBattery: phase.isOutage, percent: s.reading.percent)
    }

    package mutating func linkDropped(at now: Date) {
        guard onBattery, offAt == nil, now.timeIntervalSince(at) <= Self.offWithin else { return }
        offAt = now
    }
}

/// Фаза ДБЖ — чистая функция показания.
package enum UPSPhase: Equatable, Sendable {
    /// ДБЖ не найден или нет данных.
    case unknown
    case ac
    case battery
    /// На батарее, ДБЖ сообщил «батарея садится».
    case low

    package static func of(_ r: UPSReading) -> UPSPhase {
        switch r.source {
        case .ac: return .ac
        case .unknown: return .unknown
        case .battery: return r.low ? .low : .battery
        }
    }

    package var isOutage: Bool { self == .battery || self == .low }
}

/// Тексты для окна, строки меню и настроек (макет «Пропал свет», «ДБЖ на ПК»).
package enum UPSText {
    /// «1:15», «12:04», «1:02:30».
    package static func clock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Сколько ПК без света на момент `now` (от `onBatterySec` в кадре плюс время с его получения).
    package static func onBattery(_ s: UPSSnapshot, now: Date) -> Int? {
        s.reading.onBatterySec.map { $0 + max(0, Int(now.timeIntervalSince(s.receivedAt))) }
    }

    /// Плитка заряда: «80 %» или «—» с подписью.
    package static func chargeTile(_ r: UPSReading) -> (value: String, caption: String) {
        if let p = r.percent { return ("\(p) %", r.low ? "заряд · садится" : "заряд") }
        return ("—", r.low ? "батарея садится" : "заряд: ДБЖ не сообщает")
    }

    /// Короткая строка: «от сети», «на батарее 1:15», «на батарее · садится». nil — ДБЖ не найден.
    package static func summary(_ s: UPSSnapshot, now: Date) -> String? {
        switch UPSPhase.of(s.reading) {
        case .unknown: return nil
        case .ac: return "от сети"
        case .battery, .low:
            var parts = ["на батарее" + (onBattery(s, now: now).map { " " + clock($0) } ?? "")]
            if s.reading.low { parts.append("садится") }
            return parts.joined(separator: " · ")
        }
    }

    /// ПК не на связи: «ПК выключился в 14:05» или «ПК не в сети · последние данные ДБЖ в 14:05 (заряд 64 %)».
    package static func offline(_ last: UPSLast?, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        guard let last else { return "ПК не в сети" }
        if let offAt = last.offAt { return "ПК выключился в \(time(offAt, now: now, calendar: calendar))" }
        let charge = last.percent.map { " (заряд \($0) %)" } ?? ""
        return "ПК не в сети · последние данные ДБЖ в \(time(last.at, now: now, calendar: calendar))\(charge)"
    }

    /// Время в поясе Mac; не сегодняшнее — с датой.
    private static func time(_ date: Date, now: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "d MMM HH:mm"
        return f.string(from: date)
    }

    /// Откуда Share берёт данные — для настроек.
    package static func via(_ v: UPSReading.Via?) -> String {
        switch v {
        case .viewpower: return "Данные — по ViewPower на ПК (его настройки Mac Utils не читает)"
        case .nut: return "Данные — из NUT на ПК"
        case .windows: return "Данные — из Windows (ДБЖ как батарея)"
        case nil: return "Источник данных ДБЖ неизвестен"
        }
    }
}

/// Свежесть данных ДБЖ на Mac (ревью #234): после сна Mac старому кадру не верим, пока ПК не пришлёт новый.
/// Сон ловится и по `didWake`, и по разрыву между секундными шагами больше ~3 интервалов (как в MUPCStatus, #233):
/// тёмное пробуждение приходит без `didWake`.
package struct UPSFreshness: Equatable, Sendable {
    /// Часы на стене ушли вперёд больше, чем время работы Mac (`systemUptime` во сне стоит) — Mac спал.
    /// Задержки таймера (App Nap, объединение таймеров) идут и по тем, и по другим часам — сном не считаются.
    package static let sleepSkew: TimeInterval = 3
    package private(set) var lastTick: (wall: Date, uptime: TimeInterval)?
    /// Кадры, полученные раньше, — до сна: не годятся.
    package private(set) var wokeAt: Date?

    package init() {}

    /// Секундный шаг. Не nil — между шагами Mac спал (в том числе тёмное пробуждение без `didWake`): время засыпания
    /// (последний шаг до сна).
    package mutating func tick(now: Date, uptime: TimeInterval) -> Date? {
        defer { lastTick = (now, uptime) }
        guard let last = lastTick else { return nil }
        let slept = now.timeIntervalSince(last.wall) - (uptime - last.uptime)
        guard slept > Self.sleepSkew else { return nil }
        wokeAt = now
        return last.wall
    }

    /// `willSleep`: шаги на паузе.
    package mutating func sleep() { lastTick = nil }

    /// `didWake`.
    package mutating func wake(now: Date) { wokeAt = now; lastTick = nil }

    package static func == (a: UPSFreshness, b: UPSFreshness) -> Bool {
        a.wokeAt == b.wokeAt && a.lastTick?.wall == b.lastTick?.wall && a.lastTick?.uptime == b.lastTick?.uptime
    }

    /// Можно ли верить кадру сейчас: не старше 25 с на батарее и получен после пробуждения.
    package func usable(_ s: UPSSnapshot, now: Date) -> Bool {
        if s.isStale(now: now) { return false }
        if let wokeAt, s.receivedAt < wokeAt { return false }
        return true
    }
}

/// Уведомление Mac (свои окна Mac Utils, без звука) — только показ, без кнопок и действий.
package enum UPSNotice: Equatable, Sendable {
    /// «Рабочий ПК на батарее, заряд 80 %» (без заряда, если ДБЖ его не сообщает).
    case onBattery(title: String, detail: String)
    /// Связь с ПК пропала, пока он был на батарее: «Рабочий ПК не на связи — вероятно, выключился».
    case pcOff(title: String, detail: String)
    /// «Свет вернулся».
    case restored(title: String, detail: String)

    package var title: String {
        switch self { case let .onBattery(t, _), let .pcOff(t, _), let .restored(t, _): return t }
    }
    package var detail: String {
        switch self { case let .onBattery(_, d), let .pcOff(_, d), let .restored(_, d): return d }
    }
    /// Одной строкой для Toast: «Заголовок. Подробности» или только заголовок.
    package var text: String { detail.isEmpty ? title : "\(title). \(detail)" }
}

/// Машина уведомлений ДБЖ: по смене показаний — что сказать. Каждое уведомление — один раз за пропажу света.
/// «ПК пропал» без пропажи света — не здесь: это «ПК в строке меню» (MUPCStatus).
package struct UPSNotifier: Equatable, Sendable {
    package private(set) var inOutage = false
    /// Связь с ПК пропадала посреди пропажи света (или Mac уснул): выключился ли ПК — неизвестно.
    package private(set) var lostDuringOutage = false
    /// Когда в эту пропажу пропала связь (первый раз): ПК с `uptime` меньше времени с обрыва — перезапускался.
    package private(set) var lostAt: Date?
    /// «Вероятно, выключился» уже сказано в эту пропажу.
    package private(set) var saidOff = false

    package init() {}

    /// Связь с ПК пропала (или Mac уснул). Пропажа света не заканчивается.
    package mutating func linkLost(at now: Date) {
        guard inOutage else { return }
        lostDuringOutage = true
        if lostAt == nil { lostAt = now }
    }

    /// Связь с ПК пропала, а последний свежий кадр (`last`; nil — свежего не было) — «на батарее»: один раз за пропажу
    /// «<ПК> не на связи — вероятно, выключился». Сон Mac сюда не идёт: после него кадр не свежий (`UPSFreshness`).
    package mutating func linkDropped(last: UPSSnapshot?, at now: Date) -> UPSNotice? {
        linkLost(at: now)
        guard inOutage, !saidOff, let last, UPSPhase.of(last.reading).isOutage, !last.isStale(now: now) else { return nil }
        saidOff = true
        return .pcOff(title: "\(last.pcName) не на связи — вероятно, выключился", detail: "")
    }

    /// ПК выключался в эту пропажу: после обрыва Windows работает меньше, чем длился обрыв (ПК выключило приложение
    /// ДБЖ, пока не было связи или Mac спал). Погас только роутер — `uptime` большой, ПК не выключался.
    private func pcRestarted(_ s: UPSSnapshot) -> Bool {
        guard lostDuringOutage, let lostAt, let uptime = s.uptime else { return false }
        return TimeInterval(uptime) < s.receivedAt.timeIntervalSince(lostAt)
    }

    package mutating func step(_ s: UPSSnapshot, now: Date) -> [UPSNotice] {
        // Старый кадр «пропал свет» (сон Mac, переподключение) — молчать.
        if s.isStale(now: now) { return [] }
        switch UPSPhase.of(s.reading) {
        case .unknown:
            // Данных нет (ДБЖ отключили или ViewPower закрыли) — ничего не говорим и не сбрасываем.
            return []
        case .ac:
            var out: [UPSNotice] = []
            // ПК выключился и включился снова: про «снова в сети» говорит «ПК в строке меню» (MUPCStatus).
            if inOutage, !pcRestarted(s) { out.append(.restored(title: "Свет вернулся", detail: "\(s.pcName) снова от сети")) }
            inOutage = false; lostDuringOutage = false; lostAt = nil; saidOff = false
            return out
        case .battery, .low:
            guard !inOutage else { return [] }
            inOutage = true
            let charge = s.reading.percent.map { ", заряд \($0) %" } ?? ""
            return [.onBattery(title: "\(s.pcName) на батарее\(charge)", detail: "")]
        }
    }
}
