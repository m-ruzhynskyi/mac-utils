import Foundation

/// Выбор языка скрыт до выпуска (этап 7 плана `.audit/lang-1210/plan.md`): виден с ключом запуска `--languages`
/// или в сборке с ключом `MULanguages` в Info.plist (тестовая сборка, `MU_LANGUAGES=1 ./build.sh`).
package enum LanguageFeature {
    package static let launchArgument = "--languages"
    package static let infoKey = "MULanguages"

    package static func isVisible(arguments: [String] = CommandLine.arguments,
                                  info: [String: Any]? = Bundle.main.infoDictionary) -> Bool {
        arguments.contains(launchArgument) || (info?[infoKey] as? Bool ?? false)
    }
}

/// Какой язык взять при запуске и надо ли спросить (чистая логика, без интерфейса).
package enum LanguageStartup: Equatable, Sendable {
    /// Выбор скрыт — русский, как до языков.
    case hidden
    /// Язык уже выбран: в Mac Utils или в «Системных настройках → Язык и регион → Программы».
    case use(AppLanguage)
    /// Чистая установка: сразу язык системы; первый шаг вводных шагов — «Язык» с ним же.
    case onboarding(AppLanguage)
    /// Обновился и ещё не выбирал: пока русский, как было; один раз — окно выбора с отмеченным языком системы.
    case askOnce(preselect: AppLanguage)

    /// Язык, с которым приложение стартует.
    package var language: AppLanguage {
        switch self {
        case .hidden, .askOnce: return .ru
        case .use(let language), .onboarding(let language): return language
        }
    }

    /// - Parameters:
    ///   - stored: выбор в Mac Utils (`LanguageModel.storageKey`).
    ///   - perApp: `AppleLanguages` в домене приложения — его пишет Mac Utils при выборе и «Системные настройки».
    ///   - system: языки системы по порядку.
    ///   - freshInstall: чистая установка или вводные шаги ещё не пройдены.
    package static func decide(visible: Bool, stored: String?, perApp: [String]?, system: [String],
                               freshInstall: Bool) -> LanguageStartup {
        guard visible else { return .hidden }
        let chosen = stored.flatMap(AppLanguage.init(rawValue:))
        let override = perApp?.first.flatMap(AppLanguage.init(code:))
        // Язык программы, поменянный в «Системных настройках», побеждает: человек выбрал его позже.
        if let override { return .use(override) }
        if let chosen { return .use(chosen) }
        let preferred = AppLanguage.system(preferred: system)
        return freshInstall ? .onboarding(preferred) : .askOnce(preselect: preferred)
    }
}
