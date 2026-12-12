import Foundation

/// Почему зима сейчас стоит.
package enum WinterPauseReason: String, Equatable, Sendable {
    case user, screenLocked, appInFront, broadcast
    package var title: String {
        switch self {
        case .user: return L("Пауза")
        case .screenLocked: return L("Экран заблокирован")
        case .appInFront: return L("Пауза: программа из списка впереди")
        case .broadcast: return L("Пауза на время трансляции")
        }
    }
}

/// Внешние обстоятельства (заполняет адаптер; в тестах — руками).
package struct WinterConditions: Equatable, Sendable {
    package var onBattery = false
    package var lowPowerMode = false
    package var reduceMotion = false
    package var screenLocked = false
    package var frontmostBundleID: String?
    package var broadcasting = false
    package init(onBattery: Bool = false, lowPowerMode: Bool = false, reduceMotion: Bool = false, screenLocked: Bool = false,
                 frontmostBundleID: String? = nil, broadcasting: Bool = false) {
        self.onBattery = onBattery; self.lowPowerMode = lowPowerMode; self.reduceMotion = reduceMotion
        self.screenLocked = screenLocked; self.frontmostBundleID = frontmostBundleID; self.broadcasting = broadcasting
    }
}

/// Что делать прямо сейчас.
package enum WinterRunState: Equatable, Sendable {
    /// Выключено: ни окон, ни таймеров.
    case off
    /// Стоит: падающий снег убран, лежащий и гирлянда видны неподвижно; кадров нет.
    case paused(WinterPauseReason)
    /// Идёт: частота кадров, спокойный режим.
    case running(WinterPerformance, calm: Bool)

    package var isRunning: Bool { if case .running = self { return true } else { return false } }
}

package enum WinterPolicy {
    package static func state(settings: WinterSettings, conditions c: WinterConditions) -> WinterRunState {
        guard settings.enabled else { return .off }
        if settings.paused { return .paused(.user) }
        if c.screenLocked { return .paused(.screenLocked) }
        if let front = c.frontmostBundleID, settings.pauseApps.contains(front) { return .paused(.appInFront) }
        if c.broadcasting, settings.pauseDuringBroadcast { return .paused(.broadcast) }
        return .running(effectivePerformance(settings: settings, conditions: c), calm: c.reduceMotion)
    }

    /// На батарее и в энергосбережении — всегда Эко (ТЗ 5).
    package static func effectivePerformance(settings: WinterSettings, conditions c: WinterConditions) -> WinterPerformance {
        (c.onBattery || c.lowPowerMode) ? .eco : settings.performance
    }
}
