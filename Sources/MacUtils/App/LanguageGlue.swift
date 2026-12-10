import AppKit
import MUCore
import MUL10n

/// Язык интерфейса в приложении: решение при запуске, окно выбора для обновившихся, перезапуск для текстов macOS.
/// Выбор скрыт до выпуска (`LanguageFeature`): без `--languages` и ключа `MULanguages` всё по-русски, как раньше.
@MainActor
enum LanguageGlue {
    /// При запуске, сразу после `Pref.register()` — до каталога функций, первого окна и `seedChangelog` (он отмечает
    /// «Что нового» виденным на чистой установке, и та стала бы выглядеть как обновление).
    static func start(defaults: UserDefaults = .standard) {
        let fresh = !FeatureGlue.existingInstall(defaults) || defaults.object(forKey: Pref.onboardingDone) as? Bool == false
        let perApp = Bundle.main.bundleIdentifier
            .flatMap { defaults.persistentDomain(forName: $0) }?[LanguageModel.appleLanguagesKey] as? [String]
        let startup = LanguageModel.shared.start(visible: LanguageFeature.isVisible(), freshInstall: fresh, perApp: perApp)
        Log.window.info("language: \(String(describing: startup), privacy: .public)")
        NotificationCenter.default.addObserver(forName: .appLanguageChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MainMenu.install() }
        }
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
