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
    /// Заголовок: по нему отличаем новое окно сеанса от тех, что были до «Подключиться».
    package var title: String?
    /// Обычное окно (`AXStandardWindow`), а не диалог или панель.
    package var isStandard: Bool
    /// На окне висит лист (пароль, сертификат, ошибка): такое окно не закрываем никогда.
    package var hasSheet: Bool
    package var isMinimized: Bool

    package init(index: Int, kind: Kind, title: String? = nil, isStandard: Bool = true, hasSheet: Bool = false, isMinimized: Bool = false) {
        self.index = index
        self.kind = kind
        self.title = title
        self.isStandard = isStandard
        self.hasSheet = hasSheet
        self.isMinimized = isMinimized
    }

    /// Connection Center, которое можно закрыть: обычное окно без листа.
    var isClosableConnectionCenter: Bool { kind == .connectionCenter && isStandard && !hasSheet }
    /// Окно сеанса — только обычное окно: диалог с заголовком (ошибка, сертификат) сеансом не считается.
    var isSession: Bool { kind == .session && isStandard }
    /// Windows App что-то спрашивает или показывает: лист, диалог, окно без заголовка.
    var asks: Bool { kind == .other || hasSheet || (kind == .session && !isStandard) }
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
/// 1. Ждём **новое** окно сеанса: окна сеансов, открытые до «Подключиться», не в счёт (их заголовки — `existingSessions`).
///    Среди новых — сначала то, чей заголовок похож на подключение (`expectedTitles`). Нового нет, а старое окно того же
///    подключения есть (Windows App просто поднял его) — берём его через `reuseDelay`.
///    Нашлось — закрываем Connection Center (если его не было на экране до «Подключиться») и показываем окно сеанса.
///    Connection Center, появившийся в первые `settle` секунд после показа, тоже закрываем — это ещё наш запуск.
/// 2. Windows App что-то спрашивает (лист пароля или сертификата, диалог) — сразу показываем всё, как есть, ничего не
///    закрывая; пока вопрос на экране, таймаут не идёт (но не дольше `askLimit` от «Подключиться»).
/// 3. Окна сеанса нет `revealTimeout` — показываем всё, как есть, и больше не вмешиваемся.
/// 4. Сеанс закрыт и окон сеанса нет `quitGrace` — если Windows App запускали мы, на экране кроме Connection Center
///    ничего нет и человек сам не открывал Connection Center во время сеанса, выходим из Windows App.
package struct WindowsAppQuietMachine: Equatable, Sendable {
    package enum Phase: Equatable, Sendable {
        /// `since` — с какого момента идёт таймаут (вопрос Windows App его сдвигает), `started` — «Подключиться».
        case waiting(since: TimeInterval, started: TimeInterval)
        case session(since: TimeInterval)
        case ending(since: TimeInterval)
        case done
    }

    /// Сколько ждать окно сеанса скрытым: дольше — показываем всё, как есть (ПК не отвечает).
    package static let revealTimeout: TimeInterval = 15
    /// Дольше этого от «Подключиться» не ждём, даже пока Windows App что-то спрашивает.
    package static let askLimit: TimeInterval = 120
    /// Через сколько брать уже открытое окно того же подключения, если нового нет.
    package static let reuseDelay: TimeInterval = 1
    /// Сколько после показа сеанса закрывать запоздавший Connection Center.
    package static let settle: TimeInterval = 3
    /// Сколько ждать после закрытия последнего окна сеанса до выхода (Windows App может открыть сеанс заново).
    package static let quitGrace: TimeInterval = 2

    /// Windows App запустили мы (до «Подключиться» он не работал) — только тогда выходим из него после сеанса.
    package let launchedByUs: Bool
    /// Connection Center был на экране до «Подключиться» — его не закрываем.
    package let keepsConnectionCenter: Bool
    /// Заголовки окон сеансов, открытых до «Подключиться» (с повторами).
    package let existingSessions: [String]
    /// На что похож заголовок окна этого подключения: имя файла `.rdp`, адрес ПК.
    package let expectedTitles: [String]
    package private(set) var phase: Phase
    /// Windows App уже показан (окно сеанса, лист, диалог или таймаут).
    package private(set) var revealed = false
    /// Во время сеанса на экране было Connection Center — его открыл человек: после сеанса не выходим.
    package private(set) var connectionCenterUsed = false

    package init(launchedByUs: Bool, keepsConnectionCenter: Bool, existingSessions: [String] = [], expectedTitles: [String] = [],
                 now: TimeInterval) {
        self.launchedByUs = launchedByUs
        self.keepsConnectionCenter = keepsConnectionCenter
        self.existingSessions = existingSessions
        self.expectedTitles = expectedTitles.filter { !$0.isEmpty }
        phase = .waiting(since: now, started: now)
    }

    package var isDone: Bool { phase == .done }

    /// Новый снимок окон (или просто тик таймера с тем же снимком). `running` — Windows App ещё работает.
    package mutating func step(_ windows: [WindowsAppWindow], running: Bool, now: TimeInterval) -> [WindowsAppQuietAction] {
        guard running else {
            phase = .done
            return [.finish]
        }
        let sessions = windows.filter(\.isSession)
        switch phase {
        case .done:
            return []
        case .waiting(var since, let started):
            if let session = target(sessions, waited: now - started) {
                var actions: [WindowsAppQuietAction] = []
                if !keepsConnectionCenter {
                    actions += windows.filter(\.isClosableConnectionCenter).map { .close(index: $0.index) }
                }
                actions.append(.reveal(session: session.index))
                revealed = true
                phase = .session(since: now)
                return actions
            }
            // Windows App что-то спрашивает — показать сразу, ничего не закрывая; пока спрашивает, таймаут стоит.
            let asks = windows.contains(where: \.asks)
            if asks { since = now }
            if now - since >= Self.revealTimeout || now - started >= Self.askLimit {
                phase = .done
                return revealed ? [.finish] : [.reveal(session: nil), .finish]
            }
            phase = .waiting(since: since, started: started)
            if asks, !revealed {
                revealed = true
                return [.reveal(session: nil)]
            }
            return []
        case .session(let since):
            if sessions.isEmpty {
                phase = .ending(since: now)
                return []
            }
            if now - since < Self.settle {
                // Запоздавший Connection Center нашего запуска — закрыть, а не считать открытым человеком.
                return keepsConnectionCenter ? [] : windows.filter(\.isClosableConnectionCenter).map { .close(index: $0.index) }
            }
            if windows.contains(where: { $0.kind == .connectionCenter && !$0.isMinimized }) { connectionCenterUsed = true }
            return []
        case .ending(let since):
            if !sessions.isEmpty {
                phase = .session(since: -.infinity)
                return []
            }
            guard now - since >= Self.quitGrace else { return [] }
            phase = .done
            let onlyConnectionCenter = windows.allSatisfy(\.isClosableConnectionCenter)
            return launchedByUs && !connectionCenterUsed && onlyConnectionCenter ? [.quit, .finish] : [.finish]
        }
    }

    /// Окно сеанса этого подключения: новое (сначала похожее по заголовку), иначе — через `reuseDelay` — старое окно того же
    /// подключения. Старые окна других подключений не в счёт.
    private func target(_ sessions: [WindowsAppWindow], waited: TimeInterval) -> WindowsAppWindow? {
        var old = Dictionary(existingSessions.map { ($0, 1) }, uniquingKeysWith: +)
        var fresh: [WindowsAppWindow] = []
        for session in sessions {
            let title = session.title ?? ""
            if let count = old[title], count > 0 { old[title] = count - 1 } else { fresh.append(session) }
        }
        if let match = fresh.first(where: matchesExpected) ?? fresh.first { return match }
        return waited >= Self.reuseDelay ? sessions.first(where: matchesExpected) : nil
    }

    private func matchesExpected(_ window: WindowsAppWindow) -> Bool {
        guard let title = window.title else { return false }
        return expectedTitles.contains { title.localizedCaseInsensitiveContains($0) }
    }

    /// Новое «Подключиться», пока прошлое ещё отслеживается: Windows App уже работает, но если его запускали мы, после
    /// всех сеансов из него всё равно выходим.
    package func next(keepsConnectionCenter: Bool, existingSessions: [String] = [], expectedTitles: [String] = [],
                      now: TimeInterval) -> WindowsAppQuietMachine {
        var machine = WindowsAppQuietMachine(launchedByUs: launchedByUs && !isDone, keepsConnectionCenter: keepsConnectionCenter,
                                             existingSessions: existingSessions, expectedTitles: expectedTitles, now: now)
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
