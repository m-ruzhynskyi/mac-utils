import Foundation

/// Видят ли панель зрители трансляции Mac Utils. Показываем её только «чистой»: сначала убрать лишнее, потом открыть зрителям;
/// обратно — сначала убрать панель из картинки, потом вернуть на неё всё. Не вышло убрать — панель остаётся чистой, пробуем ещё.
package struct DockExposure: Equatable, Sendable {
    package enum Phase: Equatable, Sendable {
        case hidden, shown
        /// Просили убрать из картинки, ещё не убрали.
        case hiding
    }

    /// Пауза перед новой попыткой после отказа.
    package static let retry: TimeInterval = 1

    package private(set) var phase = Phase.hidden
    /// Номер последней просьбы: ответ на прежнюю ничего не значит.
    private var request = 0
    private var isWaiting = false
    private var retryAt: TimeInterval = 0

    package init() {}

    /// Панель сейчас нельзя рисовать целиком. `wants` — идёт эфир, и человек разрешил показывать Dock.
    package func isClean(wants: Bool) -> Bool { wants || phase == .hiding }

    /// До перерисовки панелей. Номер — пора просить трансляцию убрать панель; ответ — в `answered`.
    package mutating func before(wants: Bool, isLive: Bool, now: TimeInterval) -> Int? {
        guard !wants, phase != .hidden else { return nil }
        guard isLive else {
            phase = .hidden
            isWaiting = false
            return nil
        }
        if phase == .shown {
            phase = .hiding
        } else if isWaiting || now < retryAt { return nil }
        request += 1
        isWaiting = true
        return request
    }

    /// Панели перерисованы.
    package mutating func after(wants: Bool) {
        guard wants else { return }
        phase = .shown
        isWaiting = false
    }

    /// Трансляция ответила на просьбу `number`. true — панели в картинке точно нет, можно рисовать целиком.
    package mutating func answered(_ number: Int, isHidden: Bool, now: TimeInterval) -> Bool {
        guard phase == .hiding, isWaiting, number == request else { return false }
        isWaiting = false
        if isHidden { phase = .hidden } else { retryAt = now + Self.retry }
        return isHidden
    }

    /// Окна, которые трансляция прячет: выбор окна, подписи и карточки — всегда, панели — пока не открыты зрителям.
    package func hiddenNumbers(panels: [Int], others: [Int]) -> Set<Int> {
        Set((phase == .shown ? [] : panels) + others).filter { $0 > 0 }
    }
}

extension DockPanelState {
    /// Для зрителей: без программ, выбранных в «Скрытом экране» (`isChosen` nil — неизвестно, тоже убираем), и без всей полосы виджетов:
    /// на мини-окнах и в «Музыке» — содержимое чужих окон, «Монитор» называет самую тяжёлую программу.
    package func cleaned(_ isChosen: (String?) -> Bool?) -> DockPanelState {
        var state = self
        state.widgets = .none
        state.items = items.filter { isChosen($0.bundleID) == false }
        state.background = background.map { DockBackgroundTile(apps: $0.apps.filter { isChosen($0.bundleID) == false }, suggested: $0.suggested) }
        return state
    }
}
