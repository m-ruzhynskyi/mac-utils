import Foundation
import MUCore

/// Что показать при запуске (чистая логика): на чистой установке — одно окно вместо трёх.
enum FirstRun {
    struct Plan: Equatable {
        var showSettings: Bool
        var offerMove: Bool
    }

    /// Окно настроек: на первом запуске и пока нет «Универсального доступа», если он нужен включённым функциям
    /// (`needsAccessibility`; разрешения — по запросу, каталог «Функции»). Вопрос «Перенести в Программы?» не показываем
    /// поверх окна настроек: он задаётся в запуске, где настройки не открываются (иначе на чистой установке сразу два окна).
    static func plan(firstLaunch: Bool, accessibility: Bool, needsAccessibility: Bool = true, wantsMoveOffer: Bool) -> Plan {
        let showSettings = firstLaunch || (needsAccessibility && !accessibility)
        return Plan(showSettings: showSettings, offerMove: wantsMoveOffer && !showSettings)
    }

    /// Чистая установка не получает «Что нового» (это не обновление): текущая линейка записывается как уже виденная.
    /// Тот, кто обновился со старой версии (приветствие уже показывали), «Что нового» увидит.
    static func seedChangelog(defaults: UserDefaults, current: String, welcomeShown: Bool) {
        guard !welcomeShown, defaults.string(forKey: Pref.lastSeenChangelog) == nil else { return }
        defaults.set(current, forKey: Pref.lastSeenChangelog)
    }

    /// Вводные шаги нужны только на чистой установке: ключ явно `false`. У обновившегося пользователя его нет.
    static func needsOnboarding(done: Bool?) -> Bool { done == false }

    /// Обновление на версию с каталогом «Функции» (до переноса): вводные шаги теперь — наборы первого запуска, они
    /// обновившемуся не нужны (у него всё, что было, остаётся). Кто когда-то закрыл старые вводные шаги, не дойдя до конца
    /// (`onboardingDone == false`), их больше не видит.
    static func skipOnboardingOnUpdate(defaults: UserDefaults, existingInstall: Bool, catalogMigrated: Bool) {
        guard existingInstall, !catalogMigrated, defaults.object(forKey: Pref.onboardingDone) as? Bool == false else { return }
        defaults.set(true, forKey: Pref.onboardingDone)
    }

    /// На чистой установке отмечает, что вводные шаги ещё не пройдены (один раз; пройденные не сбрасываются).
    static func beginOnboardingIfFirstLaunch(defaults: UserDefaults, firstLaunch: Bool) {
        guard firstLaunch, defaults.object(forKey: Pref.onboardingDone) == nil else { return }
        defaults.set(false, forKey: Pref.onboardingDone)
    }
}
