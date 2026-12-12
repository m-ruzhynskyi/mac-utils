import Foundation

/// Окно Windows App, как его видит Accessibility: только то, что нужно для решений.
package struct WindowsAppWindow: Equatable, Sendable {
    package enum Kind: Equatable, Sendable {
        /// Connection Center — главное окно со списком ПК.
        case connectionCenter
        /// Окно RDP-сеанса (заголовок — имя ПК или подключения).
        case session
        /// Всё остальное: настройки, диалоги, окна без заголовка.
        case other
    }

    /// Номер окна в снимке (порядок `AXWindows`): по нему слой AX находит окно, чтобы закрыть или поднять.
    package var index: Int
    package var kind: Kind
    /// Обычное окно (`AXStandardWindow`), а не диалог или панель.
    package var isStandard: Bool
    /// На окне висит лист (пароль, сертификат, ошибка): такое окно не закрываем никогда.
    package var hasSheet: Bool
    package var isMinimized: Bool

    package init(index: Int, kind: Kind, isStandard: Bool = true, hasSheet: Bool = false, isMinimized: Bool = false) {
        self.index = index
        self.kind = kind
        self.isStandard = isStandard
        self.hasSheet = hasSheet
        self.isMinimized = isMinimized
    }

    /// Connection Center, которое можно закрыть: обычное окно без листа.
    var isClosableConnectionCenter: Bool { kind == .connectionCenter && isStandard && !hasSheet }
}

/// Что сделать слою AX и NSWorkspace.
package enum WindowsAppQuietAction: Equatable, Sendable {
    /// Нажать кнопку закрытия окна (`AXCloseButton` → `AXPress`).
    case close(index: Int)
    /// Показать Windows App (`unhide`), поднять окно сеанса (если есть) и вывести вперёд.
    case reveal(session: Int?)
    /// Выйти из Windows App обычным «Выйти» (`terminate`).
    case quit
    /// Больше не следить.
    case finish
}

/// «Подключаться без окна Windows App» — решения без системы (для тестов): по снимкам окон Windows App.
///
/// 1. Ждём окно сеанса. Появилось — закрываем Connection Center (если его не было на экране до «Подключиться») и
///    показываем Windows App с окном сеанса.
/// 2. Появилось что-то другое (лист пароля или сертификата, диалог, окно без заголовка) — сразу показываем всё, как
///    есть, ничего не закрывая; дальше ждём сеанс как обычно.
/// 3. Окна сеанса нет `revealTimeout` — показываем всё, как есть, и больше не вмешиваемся.
/// 4. Сеанс закрыт и окон сеанса нет `quitGrace` — если Windows App запускали мы, на экране кроме Connection Center
///    ничего нет и человек сам не открывал Connection Center во время сеанса, выходим из Windows App.
package struct WindowsAppQuietMachine: Equatable, Sendable {
    package enum Phase: Equatable, Sendable {
        case waiting(since: TimeInterval)
        case session
        case ending(since: TimeInterval)
        case done
    }

    /// Сколько ждать окно сеанса скрытым: дольше — показываем всё, как есть (ПК не отвечает, Windows App что-то спросил).
    package static let revealTimeout: TimeInterval = 15
    /// Сколько ждать после закрытия последнего окна сеанса до выхода (Windows App может открыть сеанс заново).
    package static let quitGrace: TimeInterval = 2

    /// Windows App запустили мы (до «Подключиться» он не работал) — только тогда выходим из него после сеанса.
    package let launchedByUs: Bool
    /// Connection Center был на экране до «Подключиться» — его не закрываем.
    package let keepsConnectionCenter: Bool
    package private(set) var phase: Phase
    /// Windows App уже показан (окно сеанса, лист, диалог или таймаут).
    package private(set) var revealed = false
    /// Во время сеанса на экране было Connection Center — его открыл человек: после сеанса не выходим.
    package private(set) var connectionCenterUsed = false

    package init(launchedByUs: Bool, keepsConnectionCenter: Bool, now: TimeInterval) {
        self.launchedByUs = launchedByUs
        self.keepsConnectionCenter = keepsConnectionCenter
        phase = .waiting(since: now)
    }

    package var isDone: Bool { phase == .done }

    /// Новый снимок окон (или просто тик таймера с тем же снимком). `running` — Windows App ещё работает.
    package mutating func step(_ windows: [WindowsAppWindow], running: Bool, now: TimeInterval) -> [WindowsAppQuietAction] {
        guard running else {
            phase = .done
            return [.finish]
        }
        let sessions = windows.filter { $0.kind == .session }
        switch phase {
        case .done:
            return []
        case .waiting(let since):
            if let session = sessions.first {
                var actions: [WindowsAppQuietAction] = []
                if !keepsConnectionCenter {
                    actions += windows.filter(\.isClosableConnectionCenter).map { .close(index: $0.index) }
                }
                actions.append(.reveal(session: session.index))
                revealed = true
                phase = .session
                return actions
            }
            if now - since >= Self.revealTimeout {
                phase = .done
                return revealed ? [.finish] : [.reveal(session: nil), .finish]
            }
            // Windows App что-то спрашивает (лист, диалог) — показать сразу, ничего не закрывая.
            let asks = windows.contains { $0.kind == .other || $0.hasSheet }
            if asks, !revealed {
                revealed = true
                return [.reveal(session: nil)]
            }
            return []
        case .session:
            if sessions.isEmpty {
                phase = .ending(since: now)
                return []
            }
            if windows.contains(where: { $0.kind == .connectionCenter && !$0.isMinimized }) { connectionCenterUsed = true }
            return []
        case .ending(let since):
            if !sessions.isEmpty {
                phase = .session
                return []
            }
            guard now - since >= Self.quitGrace else { return [] }
            phase = .done
            let onlyConnectionCenter = windows.allSatisfy(\.isClosableConnectionCenter)
            return launchedByUs && !connectionCenterUsed && onlyConnectionCenter ? [.quit, .finish] : [.finish]
        }
    }

    /// Новое «Подключиться», пока прошлое ещё отслеживается: Windows App уже работает, но если его запускали мы, после
    /// всех сеансов из него всё равно выходим.
    package func next(keepsConnectionCenter: Bool, now: TimeInterval) -> WindowsAppQuietMachine {
        var machine = WindowsAppQuietMachine(launchedByUs: launchedByUs && !isDone, keepsConnectionCenter: keepsConnectionCenter, now: now)
        machine.connectionCenterUsed = connectionCenterUsed
        return machine
    }
}

/// Какое окно чьё — по заголовку. Заголовки окон самого Windows App даёт приложение (`WindowsAppKeys.ownWindowTitles`):
/// модули функций друг от друга не зависят.
package struct WindowsAppWindowClassifier: Sendable {
    /// Заголовки Connection Center: так называется сама программа.
    package static let connectionCenterTitles: Set<String> = ["Windows App", "Microsoft Remote Desktop", "Connection Center"]

    /// Все заголовки окон самого Windows App (Connection Center, настройки) — не сеанс.
    package let ownTitles: Set<String>

    package init(ownTitles: Set<String>) { self.ownTitles = ownTitles }

    package func kind(title: String?, appName: String?) -> WindowsAppWindow.Kind {
        guard let title = title?.trimmingCharacters(in: .whitespaces), !title.isEmpty else { return .other }
        if Self.connectionCenterTitles.contains(title) || title == appName { return .connectionCenter }
        if ownTitles.contains(title) { return .other }
        return .session
    }
}
