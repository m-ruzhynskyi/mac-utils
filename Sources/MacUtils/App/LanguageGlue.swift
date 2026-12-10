import AppKit
import MUCore
import MUFeatureCatalog
import MUL10n

/// Язык интерфейса в приложении: решение при запуске, окно выбора для обновившихся, перезапуск для текстов macOS.
/// Выбор скрыт до выпуска (`LanguageFeature`): без `--languages` и ключа `MULanguages` всё по-русски, как раньше.
@MainActor
enum LanguageGlue {
    /// При запуске, сразу после `Pref.register()` — до каталога функций, первого окна и `seedChangelog` (он отмечает
    /// «Что нового» виденным на чистой установке, и та стала бы выглядеть как обновление).
    static func start(defaults: UserDefaults = .standard) {
        FeatureText.localize = LT
        let perApp = Bundle.main.bundleIdentifier
            .flatMap { defaults.persistentDomain(forName: $0) }?[LanguageModel.appleLanguagesKey] as? [String]
        let startup = startup(defaults: defaults, model: .shared, visible: LanguageFeature.isVisible(), perApp: perApp)
        Log.window.info("language: \(String(describing: startup), privacy: .public)")
        NotificationCenter.default.addObserver(forName: .appLanguageChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MainMenu.install() }
        }
    }

    /// Решение при запуске (для тестов — со своими настройками и моделью). Чистая установка — это и вводные шаги, ещё
    /// не пройденные. Обновившийся с версии до каталога «Функции», который когда-то закрыл старые вводные шаги, их больше
    /// не увидит (`FirstRun.skipOnboardingOnUpdate`, иначе он молча получил бы язык системы без вопроса) — поэтому та же
    /// поправка делается здесь, до подсчёта; в `FeatureGlue.prepare` она повторится без последствий.
    @discardableResult
    static func startup(defaults: UserDefaults, model: LanguageModel, visible: Bool, perApp: [String]?,
                        system: [String] = Locale.preferredLanguages) -> LanguageStartup {
        let existing = FeatureGlue.existingInstall(defaults)
        FirstRun.skipOnboardingOnUpdate(defaults: defaults, existingInstall: existing,
                                        catalogMigrated: defaults.bool(forKey: FeatureCatalog.migratedKey))
        let fresh = !existing || FirstRun.needsOnboarding(done: defaults.object(forKey: Pref.onboardingDone) as? Bool)
        return model.start(visible: visible, freshInstall: fresh, perApp: perApp, system: system)
    }

    /// Перед «Что нового»: обновившийся, который ещё не выбирал язык, один раз видит окно выбора; «Что нового» —
    /// после него, уже на выбранном языке.
    static func beforeWhatsNew(_ then: @escaping @MainActor () -> Void) {
        guard case .askOnce(let preselect) = LanguageModel.shared.startup, !LanguageModel.shared.hasChoice else {
            then()
            return
        }
        LanguageChoiceWindowController.shared.show(preselect: preselect, then: then)
    }

    /// «Перезапустить» в «Общих»: тексты macOS (разрешения, «Команды», выбор файла) — на новом языке после перезапуска.
    static func restart() {
        let keep = CommandLine.arguments.contains(LanguageFeature.launchArgument) ? [LanguageFeature.launchArgument] : []
        Permissions.relaunch(arguments: keep)
    }
}
