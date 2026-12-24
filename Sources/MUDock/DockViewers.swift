import Foundation

/// Видят ли панель зрители трансляции Mac Utils. Показываем её только «чистой»: сначала убрать лишнее, потом открыть зрителям;
/// обратно — сначала убрать панель из картинки, потом вернуть на неё всё.
package enum DockExposure: Equatable, Sendable {
    case hidden, shown
    /// Просили убрать из картинки, ещё не убрали.
    case hiding

    /// Панель сейчас нельзя рисовать целиком. `wants` — идёт эфир, и человек разрешил показывать Dock.
    package func isClean(wants: Bool) -> Bool { wants || self == .hiding }

    /// До перерисовки панелей. true — пора просить трансляцию убрать панель, потом `hidden`.
    package mutating func before(wants: Bool, isLive: Bool) -> Bool {
        guard !wants, self != .hidden else { return false }
        guard isLive else { self = .hidden; return false }
        defer { self = .hiding }
        return self == .shown
    }

    /// Панели перерисованы.
    package mutating func after(wants: Bool) { if wants { self = .shown } }

    /// Трансляция убрала панель из картинки. false — человек успел включить показ снова.
    package mutating func hid() -> Bool {
        guard self == .hiding else { return false }
        self = .hidden
        return true
    }

    /// Окна, которые трансляция прячет: выбор окна, подписи и карточки — всегда, панели — пока не открыты зрителям.
    package func hiddenNumbers(panels: [Int], others: [Int]) -> Set<Int> {
        Set((self == .shown ? [] : panels) + others).filter { $0 > 0 }
    }
}

extension DockPanelState {
    /// Для зрителей: без программ, выбранных в «Скрытом экране». `isChosen` nil — неизвестно, тоже убираем.
    package func cleaned(_ isChosen: (String?) -> Bool?) -> DockPanelState {
        var state = self
        state.items = items.filter { isChosen($0.bundleID) == false }
        state.background = background.map { DockBackgroundTile(apps: $0.apps.filter { isChosen($0.bundleID) == false }, suggested: $0.suggested) }
        return state
    }
}
