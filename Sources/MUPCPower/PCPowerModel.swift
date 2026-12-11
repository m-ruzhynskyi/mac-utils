import Foundation
import MUL10n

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
        self.pcName = pcName.isEmpty ? L("ПК") : pcName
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

    /// Когда ПК перешёл на батарею (по `onBatterySec` кадра). nil — Share время не сообщил.
    package static func outageStart(_ s: UPSSnapshot) -> Date? {
        s.reading.onBatterySec.map { s.receivedAt.addingTimeInterval(-TimeInterval(max(0, $0))) }
    }

    /// Длительность словами: «меньше минуты», «42 мин», «2 ч», «6 ч 10 мин».
    package static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds)) / 60
        if minutes < 1 { return L("меньше минуты") }
        if minutes < 60 { return L("%lld мин", minutes) }
        return minutes % 60 == 0 ? L("%lld ч", minutes / 60) : L("%lld ч %lld мин", minutes / 60, minutes % 60)
    }

    /// «HH:mm» в поясе Mac. Окно перерисовывается раз в секунду — форматтер один (ревью #263), под замком.
    package static func hm(_ date: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        hmLock.lock()
        defer { hmLock.unlock() }
        hmFormatter.calendar = calendar
        hmFormatter.timeZone = calendar.timeZone
        return hmFormatter.string(from: date)
    }

    private static let hmLock = NSLock()
    private static let hmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "HH:mm"
        return f
    }()

    /// Подзаголовок окна «Пропал свет»: садится — главное «сохраните работу»; иначе с какого времени на батарее.
    package static func outageLine(_ s: UPSSnapshot, calendar: Calendar = .autoupdatingCurrent) -> String {
        if s.reading.low { return L("Батарея ДБЖ садится — сохраните работу") }
        guard let start = outageStart(s) else { return L("%@ работает от ДБЖ — сохраните работу в стриме.", s.pcName) }
        return L("%@ на ДБЖ с %@ — сохраните работу в стриме.", s.pcName, hm(start, calendar: calendar))
    }

    /// Плитка «осталось»: «≈ 25 мин» по оценке ДБЖ. nil — ДБЖ не сообщает (плитки нет).
    package static func remainingTile(_ r: UPSReading) -> (value: String, caption: String)? {
        guard let m = r.minutesLeft, m > 0 else { return nil }
        return ("≈ " + duration(TimeInterval(m * 60)), L("осталось"))
    }

    /// Строка источника внизу окна: «По ДБЖ ПК (ViewPower)»; садится — чем кончится.
    package static func sourceLine(_ r: UPSReading) -> String {
        let name: String? = switch r.via {
        case .viewpower: "ViewPower"
        case .nut: "NUT"
        case .windows: "Windows"
        case nil: nil
        }
        let base = name.map { L("По ДБЖ ПК (%@)", $0) } ?? L("По ДБЖ ПК")
        guard r.low else { return base }
        return base + " · " + (r.via == .viewpower ? L("ПК выключится по настройкам ViewPower") : L("ПК выключится по настройкам приложения ДБЖ"))
    }

    /// Плитка заряда: «80 %» или «—» с подписью.
    package static func chargeTile(_ r: UPSReading) -> (value: String, caption: String) {
        if let p = r.percent { return (L("%lld %%", p), r.low ? L("заряд · садится") : L("заряд")) }
        return ("—", r.low ? L("батарея садится") : L("заряд: ДБЖ не сообщает"))
    }

    /// Короткая строка: «от сети», «на батарее 1:15», «на батарее · садится». nil — ДБЖ не найден.
    package static func summary(_ s: UPSSnapshot, now: Date) -> String? {
        switch UPSPhase.of(s.reading) {
        case .unknown: return nil
        case .ac: return L("от сети")
        case .battery, .low:
            var parts = [onBattery(s, now: now).map { L("на батарее %@", clock($0)) } ?? L("на батарее")]
            if s.reading.low { parts.append(L("садится")) }
            return parts.joined(separator: " · ")
        }
    }

    /// ПК не на связи: «ПК выключился в 14:05» или «ПК не в сети · последние данные ДБЖ в 14:05 (заряд 64 %)».
    package static func offline(_ last: UPSLast?, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        guard let last else { return L("ПК не в сети") }
        if let offAt = last.offAt { return L("ПК выключился в %@", time(offAt, now: now, calendar: calendar)) }
        let at = time(last.at, now: now, calendar: calendar)
        if let percent = last.percent { return L("ПК не в сети · последние данные ДБЖ в %@ (заряд %lld %%)", at, percent) }
        return L("ПК не в сети · последние данные ДБЖ в %@", at)
    }

    /// Время в поясе Mac; не сегодняшнее — с датой.
    private static func time(_ date: Date, now: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.locale = MUL10n.locale
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        let sameDay = calendar.isDate(date, inSameDayAs: now)
        // ru — прежний вид («15 янв. 08:00»); uk/en — порядок и 12/24 ч по локали языка интерфейса.
        if MUL10n.language == .ru { f.dateFormat = sameDay ? "HH:mm" : "d MMM HH:mm" }
        else { f.setLocalizedDateFormatFromTemplate(sameDay ? "jmm" : "dMMMjmm") }
        return f.string(from: date)
    }

    /// Откуда Share берёт данные — для настроек.
    package static func via(_ v: UPSReading.Via?) -> String {
        switch v {
        case .viewpower: return L("Данные — монитор ViewPower на ПК (только чтение, настройки не читаются)")
        case .nut: return L("Данные — из NUT на ПК")
        case .windows: return L("Данные — из Windows (ДБЖ как батарея)")
        case nil: return L("Источник данных ДБЖ неизвестен")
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
    /// Когда начался перерыв (с первого кадра «на батарее»): для «Без света было …».
    package private(set) var outageSince: Date?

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
        return .pcOff(title: L("%@ не на связи — вероятно, выключился", last.pcName), detail: "")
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
            if inOutage, !pcRestarted(s) {
                let detail = outageSince.map { L("Без света было %@", UPSText.duration(s.receivedAt.timeIntervalSince($0))) } ?? L("%@ снова от сети", s.pcName)
                out.append(.restored(title: L("Свет вернулся"), detail: detail))
            }
            inOutage = false; lostDuringOutage = false; lostAt = nil; saidOff = false; outageSince = nil
            return out
        case .battery, .low:
            guard !inOutage else { return [] }
            inOutage = true
            outageSince = UPSText.outageStart(s) ?? s.receivedAt
            let title = s.reading.percent.map { L("%@ на батарее, заряд %lld %%", s.pcName, $0) } ?? L("%@ на батарее", s.pcName)
            return [.onBattery(title: title, detail: "")]
        }
    }
}
