import Foundation

/// ДБЖ ПК (MOON-7): состояние из MU Link `status.power` (`docs/mu-link-protocol.md` §6.3), без зависимости от MU Link —
/// приложение переносит поля сюда. Защиту ПК делает сам ПК (ViewPower или Mac Utils Share); Mac только показывает,
/// уведомляет и даёт кнопку «Выключить ПК сейчас».
package struct UPSReading: Equatable, Sendable {
    package enum Source: String, Sendable { case ac, battery, unknown }
    package enum Via: String, Sendable { case viewpower, nut, windows }
    package enum ShutdownBy: String, Sendable { case viewpower, share, off }

    package var source: Source
    package var percent: Int?
    package var minutesLeft: Int?
    package var via: Via?
    package var onBatterySec: Int?
    package var low: Bool
    package var shutdownBy: ShutdownBy?
    package var shutdownInSec: Int?
    package var shuttingDown: Bool

    package init(source: Source = .unknown, percent: Int? = nil, minutesLeft: Int? = nil, via: Via? = nil, onBatterySec: Int? = nil,
                 low: Bool = false, shutdownBy: ShutdownBy? = nil, shutdownInSec: Int? = nil, shuttingDown: Bool = false) {
        self.source = source; self.percent = percent; self.minutesLeft = minutesLeft; self.via = via
        self.onBatterySec = onBatterySec; self.low = low; self.shutdownBy = shutdownBy
        self.shutdownInSec = shutdownInSec; self.shuttingDown = shuttingDown
    }
}

/// Что известно о ДБЖ сейчас: показание, когда пришло, на связи ли ПК и можно ли его выключить.
package struct UPSSnapshot: Equatable, Sendable {
    package var reading: UPSReading
    /// Время получения `status` (отсчёт между кадрами Mac ведёт сам).
    package var receivedAt: Date
    package var online: Bool
    /// На связи, ПК связан и умеет `shutdown`.
    package var canShutdown: Bool
    package var pcName: String
    /// Сколько работает Windows на момент кадра, с (`status.uptime`): по нему видно, что ПК перезапускался.
    package var uptime: Int?

    package init(reading: UPSReading, receivedAt: Date, online: Bool, canShutdown: Bool, pcName: String, uptime: Int? = nil) {
        self.reading = reading; self.receivedAt = receivedAt; self.online = online; self.canShutdown = canShutdown
        self.pcName = pcName.isEmpty ? "ПК" : pcName
        self.uptime = uptime
    }

    /// На батарее ПК шлёт `status` раз в 10 с (§6.3). Кадр «пропал свет» старше 25 с — устарел (сон Mac, переподключение,
    /// ПК пропал): по нему ни уведомлений, ни окна, ни отсчёта.
    package static let staleAfter: TimeInterval = 25

    package func isStale(now: Date) -> Bool {
        UPSPhase.of(reading).isOutage && now.timeIntervalSince(receivedAt) > Self.staleAfter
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
    /// Windows уже выключается (окно 60 с на ПК или выключение запущено).
    case shuttingDown

    package static func of(_ r: UPSReading) -> UPSPhase {
        if r.shuttingDown { return .shuttingDown }
        switch r.source {
        case .ac: return .ac
        case .unknown: return .unknown
        case .battery: return r.low ? .low : .battery
        }
    }

    package var isOutage: Bool { self == .battery || self == .low || self == .shuttingDown }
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

    /// Сколько осталось до выключения Share (только `shutdownBy == share`).
    package static func shutdownIn(_ s: UPSSnapshot, now: Date) -> Int? {
        guard s.reading.shutdownBy == .share, s.reading.source == .battery else { return nil }
        return s.reading.shutdownInSec.map { max(0, $0 - Int(now.timeIntervalSince(s.receivedAt))) }
    }

    /// Кто выключит ПК — подпись уведомления «на батарее».
    package static func whoShutsDown(_ s: UPSSnapshot, now: Date) -> String {
        if s.reading.shuttingDown { return "Windows выключается" }
        switch s.reading.shutdownBy {
        case .viewpower: return "ПК выключит ViewPower по своей настройке"
        case .share:
            if let left = shutdownIn(s, now: now) { return "Mac Utils Share выключит ПК через \(clock(left))" }
            return "ПК выключит Mac Utils Share"
        case .off: return "Автовыключение на ПК выключено — сохраните работу"
        case nil: return "Сохраните работу в стриме"
        }
    }

    /// Плитка «кто выключит»: крупная строка и подпись.
    package static func guardTile(_ s: UPSSnapshot, now: Date) -> (value: String, caption: String) {
        if s.reading.shuttingDown { return ("Выключается", "Windows") }
        switch s.reading.shutdownBy {
        case .viewpower: return ("ViewPower", "выключит ПК")
        case .share: return (shutdownIn(s, now: now).map(clock) ?? "Share", "до выключения")
        case .off: return ("Никто", "автовыключение выключено")
        case nil: return ("—", "кто выключит — неизвестно")
        }
    }

    /// Плитка заряда: «80 %» или «—» с подписью.
    package static func chargeTile(_ r: UPSReading) -> (value: String, caption: String) {
        if let p = r.percent { return ("\(p) %", r.low ? "заряд · садится" : "заряд") }
        return ("—", r.low ? "батарея садится" : "заряд: ДБЖ не сообщает")
    }

    /// Короткая строка: «от сети», «на батарее 1:15 · выключит ViewPower», «выключается». nil — ДБЖ не найден.
    package static func summary(_ s: UPSSnapshot, now: Date) -> String? {
        switch UPSPhase.of(s.reading) {
        case .unknown: return nil
        case .ac: return "от сети"
        case .shuttingDown: return "выключается"
        case .battery, .low:
            var parts = ["на батарее" + (onBattery(s, now: now).map { " " + clock($0) } ?? "")]
            if s.reading.low { parts.append("садится") }
            switch s.reading.shutdownBy {
            case .viewpower: parts.append("выключит ViewPower")
            case .share: parts.append(shutdownIn(s, now: now).map { "выключение через " + clock($0) } ?? "выключит Share")
            case .off, nil: break
            }
            return parts.joined(separator: " · ")
        }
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

/// Уведомление Mac (свои окна Mac Utils, без звука).
package enum UPSNotice: Equatable, Sendable {
    /// «Рабочий ПК на батарее — пропал свет».
    case onBattery(title: String, detail: String)
    /// «Рабочий ПК выключится через 0:47» / «Рабочий ПК выключается».
    case shutdownSoon(title: String, detail: String)
    /// «Свет вернулся».
    case restored(title: String, detail: String)

    package var title: String {
        switch self { case let .onBattery(t, _), let .shutdownSoon(t, _), let .restored(t, _): return t }
    }
    package var detail: String {
        switch self { case let .onBattery(_, d), let .shutdownSoon(_, d), let .restored(_, d): return d }
    }
}

/// Машина уведомлений ДБЖ: по смене показаний — что сказать. Каждое уведомление — один раз за пропажу света.
/// «ПК пропал» (нет связи) — не здесь: это «ПК в строке меню» (MUPCStatus).
package struct UPSNotifier: Equatable, Sendable {
    /// Порог «выключится через …» для отсчёта Share.
    package static let soonThreshold = 60

    package private(set) var inOutage = false
    package private(set) var warnedSoon = false
    /// В эту пропажу выключать собирался Share (отсчёт) — при возвращении света «выключение отменено».
    package private(set) var shareCountdown = false
    /// В эту пропажу Windows начала выключаться.
    package private(set) var sawShuttingDown = false
    /// Связь с ПК пропадала посреди пропажи света: выключился ли ПК — неизвестно, «выключение отменено» не говорим.
    package private(set) var lostDuringOutage = false
    /// Когда в эту пропажу пропала связь (первый раз): ПК с `uptime` меньше времени с обрыва — перезапускался.
    package private(set) var lostAt: Date?

    package init() {}

    /// Связь с ПК пропала (или Mac уснул). Пропажа света не заканчивается, но «отменено» больше не верно.
    package mutating func linkLost(at now: Date) {
        guard inOutage else { return }
        lostDuringOutage = true
        if lostAt == nil { lostAt = now }
    }

    /// ПК выключался в эту пропажу: Mac видел выключение, или после обрыва Windows работает меньше, чем длился обрыв
    /// (выключил ViewPower или Share, пока Mac спал). Погас только роутер — `uptime` большой, ПК не выключался.
    private func pcRestarted(_ s: UPSSnapshot) -> Bool {
        guard lostDuringOutage else { return false }
        if sawShuttingDown { return true }
        guard let lostAt, let uptime = s.uptime else { return false }
        return TimeInterval(uptime) < s.receivedAt.timeIntervalSince(lostAt)
    }

    package mutating func step(_ s: UPSSnapshot, now: Date) -> [UPSNotice] {
        // Старый кадр «пропал свет» (сон Mac, переподключение) — молчать: ни «выключится через 0:00», ни окна.
        if s.isStale(now: now) { return [] }
        let phase = UPSPhase.of(s.reading)
        var out: [UPSNotice] = []
        switch phase {
        case .unknown:
            // Данных нет (ДБЖ отключили или ViewPower закрыли) — ничего не говорим и не сбрасываем.
            return []
        case .ac:
            if inOutage {
                if pcRestarted(s) {
                    // ПК выключился и включился снова: про «снова в сети» говорит «ПК в строке меню» (MUPCStatus).
                } else {
                    let cancelled = shareCountdown && !lostDuringOutage && !sawShuttingDown
                    out.append(.restored(title: "Свет вернулся",
                                         detail: cancelled ? "\(s.pcName) снова от сети, выключение отменено" : "\(s.pcName) снова от сети"))
                }
            }
            inOutage = false; warnedSoon = false; shareCountdown = false; sawShuttingDown = false; lostDuringOutage = false; lostAt = nil
            return out
        case .battery, .low, .shuttingDown:
            if !inOutage {
                inOutage = true
                out.append(.onBattery(title: "\(s.pcName) на батарее — пропал свет", detail: UPSText.whoShutsDown(s, now: now)))
            }
            if s.reading.shutdownBy == .share { shareCountdown = true }
            if phase == .shuttingDown { sawShuttingDown = true }
            if !warnedSoon, let soon = soonNotice(s, phase: phase, now: now) {
                warnedSoon = true
                out.append(soon)
            }
            return out
        }
    }

    private func soonNotice(_ s: UPSSnapshot, phase: UPSPhase, now: Date) -> UPSNotice? {
        if phase == .shuttingDown {
            return .shutdownSoon(title: "\(s.pcName) выключается", detail: "Несохранённое в стриме пропадёт")
        }
        if let left = UPSText.shutdownIn(s, now: now), left <= Self.soonThreshold {
            return .shutdownSoon(title: "\(s.pcName) выключится через \(UPSText.clock(left))", detail: "Сохраните работу в стриме")
        }
        if phase == .low {
            return .shutdownSoon(title: "\(s.pcName) скоро выключится", detail: "Батарея ДБЖ садится — сохраните работу в стриме")
        }
        return nil
    }
}
