import Foundation

/// Какой язык взять при запуске и надо ли спросить (чистая логика, без интерфейса).
package enum LanguageStartup: Equatable, Sendable {
    /// Язык уже выбран: в Mac Utils или в «Системных настройках → Язык и регион → Программы».
    case use(AppLanguage)
    /// Чистая установка: сразу язык системы; первый шаг вводных шагов — «Язык» с ним же.
    case onboarding(AppLanguage)
    /// Обновился и ещё не выбирал: пока русский, как было; один раз — окно выбора с отмеченным языком.
    case askOnce(preselect: AppLanguage)

    /// Язык, с которым приложение стартует.
    package var language: AppLanguage {
        switch self {
        case .askOnce: return .ru
        case .use(let language), .onboarding(let language): return language
        }
    }

    /// - Parameters:
    ///   - stored: выбор в Mac Utils (`LanguageModel.storageKey`).
    ///   - perApp: `AppleLanguages` в домене приложения — его пишет Mac Utils при выборе и «Системные настройки».
    ///   - system: языки системы по порядку.
    ///   - freshInstall: чистая установка или вводные шаги ещё не пройдены.
    ///   - earlier: язык, выбранный раньше в «Удалённых подключениях» (у них был свой переключатель).
    package static func decide(stored: String?, perApp: [String]?, system: [String], freshInstall: Bool,
                               earlier: String? = nil) -> LanguageStartup {
        let chosen = stored.flatMap(AppLanguage.init(rawValue:))
        let override = perApp?.first.flatMap(AppLanguage.init(code:))
        // Язык программы, поменянный в «Системных настройках», побеждает: человек выбрал его позже.
        if let override { return .use(override) }
        if let chosen { return .use(chosen) }
        if freshInstall { return .onboarding(AppLanguage.system(preferred: system)) }
        // Обновившийся: прежний выбор в «Удалённых», иначе основной язык системы, если это наш, иначе русский.
        let primary = system.first.flatMap(AppLanguage.init(code:))
        return .askOnce(preselect: earlier.flatMap(AppLanguage.init(rawValue:)) ?? primary ?? .ru)
    }
}
