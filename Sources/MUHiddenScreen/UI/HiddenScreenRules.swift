import Foundation

/// Чистые правила интерфейса «Скрытого экрана»: тексты и решения без обращения к системе. Всё проверяется тестами.
package enum HiddenScreenRules {
    // MARK: Программы по умолчанию

    package static let defaultApps: [(bundleID: String, name: String)] = [
        ("com.anthropic.claudefordesktop", "Claude"),
        ("com.openai.chat", "ChatGPT"),
        // Новый ChatGPT для Mac (26.x) — тот же продукт под другим идентификатором.
        ("com.openai.codex", "ChatGPT"),
    ]

    // MARK: Тексты

    /// «1 окно», «2 окна», «5 окон», «11 окон».
    package static func windows(_ n: Int) -> String {
        L("%lld окон", n)
    }

    /// Подпись программы на странице настроек: «2 окна на скрытом экране».
    package static func appSubtitle(_ app: HiddenScreenApp, enabled: Bool) -> String {
        guard enabled else { return L("Скрытый экран выключен") }
        return app.windowCount == 0 ? L("Нет открытых окон") : L("%@ на скрытом экране", windows(app.windowCount))
    }

    /// Строка состояния в меню и под переключателем: «Claude и ChatGPT скрыты».
    package static func statusLine(_ state: HiddenScreenState) -> String {
        guard state.isEnabled else { return L("Скрытый экран выключен") }
        let names = state.apps.map(\.name)
        switch names.count {
        case 0: return L("Нет программ для скрытия")
        case 1: return L("%@ скрыт", names[0])
        case 2: return L("%@ и %@ скрыты", names[0], names[1])
        default: return L("%lld программ скрыто", names.count)
        }
    }

    // MARK: Полоска зеркала

    package enum Badge: Equatable {
        case hidden      // зелёная «не видно в звонке»
        case visible     // красная «видно в звонке!»
        case unchecked   // проверка ещё не делалась — нейтральная
    }

    package static func badge(_ state: HiddenScreenState) -> Badge {
        switch state.hidingVerified {
        case .some(true): return .hidden
        case .some(false): return .visible
        case .none: return .unchecked
        }
    }

    package static func badgeText(_ badge: Badge) -> String {
        switch badge {
        case .hidden: return L("не видно в звонке")
        case .visible: return L("видно в звонке!")
        case .unchecked: return L("проверяется…")
        }
    }

    // MARK: Меню

    package enum MenuEntry: Equatable {
        case header(String)
        case toggle(title: String, on: Bool, key: String)
        case showWindow(title: String, key: String, enabled: Bool)
        /// «Окно ИИ поверх всех окон» (по умолчанию выключено).
        case alwaysOnTop(on: Bool)
        case app(bundleID: String, name: String, on: Bool)
        case addApp
        case returnAll(enabled: Bool)
        case separator
    }

    /// Раздел «Скрытый экран» в меню Mac Utils. `toggleKey`/`windowKey` — подписи сочетаний (⌥⇧H, ⌥Space).
    package static func menu(_ state: HiddenScreenState, toggleKey: String, windowKey: String, onTop: Bool = false) -> [MenuEntry] {
        var list: [MenuEntry] = [
            .header(L("Скрытый экран")),
            .toggle(title: L("Скрытый экран включён"), on: state.isEnabled, key: toggleKey),
            .showWindow(title: state.mirrorShown ? L("Спрятать окно ИИ") : L("Показать окно ИИ"), key: windowKey, enabled: state.isEnabled),
            .alwaysOnTop(on: onTop),
            .separator,
        ]
        list += state.apps.map { .app(bundleID: $0.bundleID, name: $0.name, on: true) }
        list.append(.addApp)
        list.append(.separator)
        list.append(.returnAll(enabled: state.isEnabled || state.totalWindows > 0))
        return list
    }
}

// MARK: - «Перед звонком»

/// Одна проверка: что видно человеку и нужно ли действие.
package struct PreCallCheck: Identifiable, Equatable {
    package enum Level: Equatable { case ok, attention }
    package enum Action: Equatable { case openNotificationSettings, openSoundSettings }
    package let id: String
    package let level: Level
    package let title: String
    package let detail: String
    package let action: Action?
}

package enum PreCallRules {
    // MARK: Dock

    /// `autohide` из `com.apple.dock` (nil — ключа нет, Dock не прячется) и `away` — не даст ли скрытый экран Dock выехать
    /// (курсор не доходит до края с Dock на всех мониторах, HSCR-45). Автоскрытие само по себе не «ок»: Dock выезжает
    /// у края, и значки ИИ видны в звонке.
    package static func dock(autohide: Bool?, away: DockAway.Readiness) -> PreCallCheck {
        switch away {
        case .ready:
            return PreCallCheck(id: "dock", level: .ok, title: L("Dock не выезжает в звонке"),
                                detail: L("Пока скрытый экран включён, курсор не доходит до края с Dock ни на одном мониторе. Значков Claude и ChatGPT не видно"),
                                action: nil)
        case let .unavailable(reason):
            return PreCallCheck(id: "dock", level: .attention, title: L("Dock виден в звонке"),
                                detail: L("%@. В Dock видны значки Claude и ChatGPT", "\(reason)"),
                                action: nil)
        case .disabled:
            if autohide == true {
                return PreCallCheck(id: "dock", level: .attention, title: L("Dock выезжает у края экрана"),
                                    detail: L("В нём видны значки Claude и ChatGPT. Включите «Убирать Dock с экрана в звонке» или показывайте в звонке окно"),
                                    action: nil)
            }
            return PreCallCheck(id: "dock", level: .attention, title: L("Dock виден"),
                                detail: L("В нём видны значки Claude и ChatGPT. Включите «Убирать Dock с экрана в звонке»"), action: nil)
        }
    }

    // MARK: Уведомления

    package enum NotificationsState: Equatable {
        case off(apps: [String])      // у всех выключены
        case on(apps: [String])       // у этих включены
        case unknown                  // прочитать нельзя
    }

    /// Флаги записи программы в `com.apple.ncprefs`: бит 25 — «Разрешить уведомления» выключено.
    /// Это недокументированный формат, поэтому при любом сомнении возвращается `nil` (неизвестно), а не «выключено».
    package static func notificationsEnabled(flags: Int?) -> Bool? {
        guard let flags else { return nil }
        return flags & (1 << 25) == 0
    }

    package static func notifications(_ state: NotificationsState) -> PreCallCheck {
        switch state {
        case .off:
            return PreCallCheck(id: "notifications", level: .ok, title: L("Уведомления Claude и ChatGPT выключены"),
                                detail: L("Ничто не всплывёт в углу экрана"), action: nil)
        case .on(let apps):
            let names = apps.isEmpty ? L("Claude и ChatGPT") : (apps.count == 2 ? L("%@ и %@", apps[0], apps[1]) : apps.joined(separator: ", "))
            return PreCallCheck(id: "notifications", level: .attention, title: L("Уведомления %@ включены", "\(names)"),
                                detail: L("Всплывут в углу экрана, и их увидят"), action: .openNotificationSettings)
        case .unknown:
            return PreCallCheck(id: "notifications", level: .attention, title: L("Проверьте уведомления Claude и ChatGPT"),
                                detail: L("Mac Utils не смог их прочитать. Выключите, чтобы они не всплывали в углу экрана"),
                                action: .openNotificationSettings)
        }
    }

    // MARK: Наушники

    package enum OutputKind: Equatable {
        case builtInSpeakers
        case builtInHeadphones      // разъём 3,5 мм с подключёнными наушниками
        case external               // Bluetooth, USB, HDMI, AirPlay и т. д.
        case unknown
    }

    /// По транспорту и источнику данных текущего устройства вывода (CoreAudio).
    package static func outputKind(isBuiltIn: Bool?, dataSourceIsHeadphones: Bool) -> OutputKind {
        guard let isBuiltIn else { return .unknown }
        if !isBuiltIn { return .external }
        return dataSourceIsHeadphones ? .builtInHeadphones : .builtInSpeakers
    }

    package static func headphones(_ kind: OutputKind) -> PreCallCheck {
        switch kind {
        case .builtInHeadphones, .external:
            return PreCallCheck(id: "headphones", level: .ok, title: L("Наушники подключены"),
                                detail: L("Голос ответа ИИ не услышит микрофон звонка"), action: nil)
        case .builtInSpeakers:
            return PreCallCheck(id: "headphones", level: .attention, title: L("Нет наушников"),
                                detail: L("Голос ответа ИИ из динамиков услышит микрофон звонка"), action: .openSoundSettings)
        case .unknown:
            return PreCallCheck(id: "headphones", level: .attention, title: L("Не удалось определить устройство вывода"),
                                detail: L("Убедитесь, что ответы ИИ не звучат из динамиков"), action: .openSoundSettings)
        }
    }

    // MARK: Экран в звонке

    package static func shareHint(mainDisplayName: String?) -> PreCallCheck {
        let name = mainDisplayName.map { "«\($0)»" } ?? L("основной")
        return PreCallCheck(id: "share", level: .ok, title: L("В звонке показывайте экран %@", "\(name)"),
                            detail: L("Не выбирайте «Все экраны» и не выбирайте скрытый экран"), action: nil)
    }

    /// Все проверки по порядку из макета.
    package static func all(dockAutohide: Bool?, dockAway: DockAway.Readiness = .ready, notifications: NotificationsState,
                            output: OutputKind, mainDisplayName: String?) -> [PreCallCheck] {
        [dock(autohide: dockAutohide, away: dockAway), self.notifications(notifications), headphones(output), shareHint(mainDisplayName: mainDisplayName)]
    }

    /// Все ли проверки пройдены (подсказка про экран не считается).
    package static func allClear(_ checks: [PreCallCheck]) -> Bool {
        checks.filter { $0.id != "share" }.allSatisfy { $0.level == .ok }
    }
}
