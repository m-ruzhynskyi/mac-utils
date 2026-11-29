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

    package init(reading: UPSReading, receivedAt: Date, online: Bool, canShutdown: Bool, pcName: String) {
        self.reading = reading; self.receivedAt = receivedAt; self.online = online; self.canShutdown = canShutdown
        self.pcName = pcName.isEmpty ? "ПК" : pcName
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

    package init() {}

    package mutating func step(_ s: UPSSnapshot, now: Date) -> [UPSNotice] {
        let phase = UPSPhase.of(s.reading)
        var out: [UPSNotice] = []
        switch phase {
        case .unknown:
            // Данных нет (ДБЖ отключили или ViewPower закрыли) — ничего не говорим и не сбрасываем.
            return []
        case .ac:
            if inOutage {
                let detail = shareCountdown ? "\(s.pcName) снова от сети, выключение отменено" : "\(s.pcName) снова от сети"
                out.append(.restored(title: "Свет вернулся", detail: detail))
            }
            inOutage = false; warnedSoon = false; shareCountdown = false
            return out
        case .battery, .low, .shuttingDown:
            if !inOutage {
                inOutage = true
                out.append(.onBattery(title: "\(s.pcName) на батарее — пропал свет", detail: UPSText.whoShutsDown(s, now: now)))
            }
            if s.reading.shutdownBy == .share { shareCountdown = true }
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
