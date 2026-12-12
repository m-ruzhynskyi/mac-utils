import Combine
import Foundation

/// Язык интерфейса для окон: SwiftUI наблюдает `current` (корни окон — `.followsAppLanguage()` в MUDesign),
/// AppKit — уведомление `.appLanguageChanged`. Выбор пишется в настройки и в `AppleLanguages` приложения: по нему
/// macOS после перезапуска переводит свои тексты (разрешения, «Команды», окна выбора файла).
@MainActor
package final class LanguageModel: ObservableObject {
    package static let shared = LanguageModel(defaults: .standard)
    package static let storageKey = "appLanguage"
    package static let appleLanguagesKey = "AppleLanguages"
    /// Свой переключатель языка «Удалённых подключений» в прежних версиях: его выбор отмечается в окне обновившегося.
    package static let remoteLanguageKey = "remoteConnectionsLanguage"

    @Published package private(set) var current: AppLanguage
    /// Плашка «Перезапустить» в «Общих»: язык поменяли в Параметрах, а тексты macOS — ещё на языке запуска.
    @Published package var restartSuggested = false
    /// Решение при запуске; `nil` — приложение не запускалось (тесты).
    package private(set) var startup: LanguageStartup?
    /// Язык, с которым приложение запущено (на нём тексты macOS до перезапуска).
    package private(set) var launchLanguage: AppLanguage

    private let defaults: UserDefaults

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        current = MUL10n.language
        launchLanguage = MUL10n.language
    }

    /// Выбор сохранён (в Mac Utils или в «Системных настройках»).
    package var hasChoice: Bool { defaults.string(forKey: Self.storageKey) != nil }

    /// При запуске, до первого окна. `perApp` — `AppleLanguages` из домена приложения (без аргументов запуска).
    @discardableResult
    package func start(freshInstall: Bool, perApp: [String]?,
                       system: [String] = Locale.preferredLanguages) -> LanguageStartup {
        let startup = LanguageStartup.decide(stored: defaults.string(forKey: Self.storageKey), perApp: perApp,
                                             system: system, freshInstall: freshInstall,
                                             earlier: defaults.string(forKey: Self.remoteLanguageKey))
        self.startup = startup
        if case .use(let language) = startup, defaults.string(forKey: Self.storageKey) != language.code {
            defaults.set(language.code, forKey: Self.storageKey)
        }
        launchLanguage = startup.language
        apply(startup.language)
        return startup
    }

    /// Показать язык сразу, не сохраняя (карточки шага «Язык»: экран переходит на язык до «Продолжить»).
    package func preview(_ language: AppLanguage) { apply(language) }

    /// Выбор человека: применить сразу и сохранить. Из Параметров — с плашкой перезапуска для текстов macOS.
    package func choose(_ language: AppLanguage, fromSettings: Bool = false) {
        defaults.set(language.code, forKey: Self.storageKey)
        defaults.set([language.code], forKey: Self.appleLanguagesKey)
        apply(language)
        restartSuggested = fromSettings && language != launchLanguage
    }

    private func apply(_ language: AppLanguage) {
        MUL10n.language = language
        guard current != language else { return }
        current = language
        NotificationCenter.default.post(name: .appLanguageChanged, object: language)
    }
}
