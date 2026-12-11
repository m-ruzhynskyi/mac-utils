import XCTest
@testable import MUL10n

/// Перевод без перезапуска на тестовом каталоге (Fixtures/Localizable.xcstrings → бандл MacUtils_MUL10nTests).
final class MUL10nTests: XCTestCase {
    private let bundle = "MacUtils_MUL10nTests"
    private var saved = AppLanguage.ru

    override func setUp() { saved = MUL10n.language }
    override func tearDown() { MUL10n.language = saved }

    private func t(_ key: String, _ language: AppLanguage, _ args: CVarArg...) -> String {
        MUL10n.language = language
        return MUL10n.text(key, bundle: bundle, args: args)
    }

    func testCatalogBundleIsFound() {
        XCTAssertNotNil(MUL10n.resourceBundle(named: bundle), "SwiftPM должен собрать каталог в \(bundle).bundle")
    }

    func testEachLanguageGetsItsString() {
        XCTAssertEqual(t("Включить", .ru), "Включить")
        XCTAssertEqual(t("Включить", .uk), "Увімкнути")
        XCTAssertEqual(t("Включить", .en), "Turn On")
    }

    /// Язык меняется на лету: тот же ключ сразу даёт другую строку.
    func testSwitchingLanguageChangesTextImmediately() {
        XCTAssertEqual(t("Включить", .uk), "Увімкнути")
        XCTAssertEqual(t("Включить", .en), "Turn On")
        XCTAssertEqual(t("Включить", .uk), "Увімкнути")
    }

    func testArgumentsAreSubstituted() {
        XCTAssertEqual(t("Функция «%@» включена", .ru, "Снимки"), "Функция «Снимки» включена")
        XCTAssertEqual(t("Функция «%@» включена", .uk, "Знімки"), "Функцію «Знімки» увімкнено")
        XCTAssertEqual(t("Функция «%@» включена", .en, "Screenshots"), "“Screenshots” is on")
    }

    func testPluralFormsFollowLanguageRules() {
        XCTAssertEqual([1, 3, 5, 21, 11].map { t("%lld функций", .ru, $0) },
                       ["1 функция", "3 функции", "5 функций", "21 функция", "11 функций"])
        XCTAssertEqual([1, 3, 5, 21].map { t("%lld функций", .uk, $0) },
                       ["1 функція", "3 функції", "5 функцій", "21 функція"])
        XCTAssertEqual([1, 3, 21].map { t("%lld функций", .en, $0) }, ["1 feature", "3 features", "21 features"])
    }

    /// Нет перевода — русский (ключ), а не пустая строка; нет ключа или бандла — тоже ключ, без падения.
    func testMissingTranslationFallsBackToRussian() {
        XCTAssertEqual(t("Только по-украински", .uk), "Лише українською")
        XCTAssertEqual(t("Только по-украински", .en), "Только по-украински")
        XCTAssertEqual(t("Такого ключа нет", .en), "Такого ключа нет")
        MUL10n.language = .uk
        XCTAssertEqual(MUL10n.text("Включить", bundle: "MacUtils_НетТакого"), "Включить")
        XCTAssertEqual(MUL10n.text("Шаг %lld из %lld", bundle: "MacUtils_НетТакого", args: [1, 3]), "Шаг 1 из 3")
    }

    func testLocaleFollowsLanguage() {
        MUL10n.language = .uk
        XCTAssertEqual(MUL10n.locale.identifier, "uk_UA")
        MUL10n.language = .en
        XCTAssertEqual(MUL10n.locale.identifier, "en_US")
    }
}

/// Язык системы, решение при запуске и видимость выбора (без интерфейса).
final class LanguageStartupTests: XCTestCase {
    func testLanguageCodes() {
        XCTAssertEqual(AppLanguage(code: "uk-UA"), .uk)
        XCTAssertEqual(AppLanguage(code: "en_GB"), .en)
        XCTAssertEqual(AppLanguage(code: "ru-Cyrl-RU"), .ru)
        XCTAssertEqual(AppLanguage(code: "UK"), .uk)
        XCTAssertNil(AppLanguage(code: "de-DE"))
        XCTAssertNil(AppLanguage(code: ""))
    }

    /// Язык системы — первый наш из предпочитаемых; ни одного нашего — английский (решение владельца, вопрос 2).
    func testSystemLanguage() {
        XCTAssertEqual(AppLanguage.system(preferred: ["de-DE", "uk-UA", "en-US"]), .uk)
        XCTAssertEqual(AppLanguage.system(preferred: ["ru-RU"]), .ru)
        XCTAssertEqual(AppLanguage.system(preferred: ["de-DE", "fr-FR"]), .en)
        XCTAssertEqual(AppLanguage.system(preferred: []), .en)
    }

    func testHiddenUntilReleaseKeepsRussian() {
        let s = LanguageStartup.decide(visible: false, stored: "uk", perApp: ["en"], system: ["uk"], freshInstall: true)
        XCTAssertEqual(s, .hidden)
        XCTAssertEqual(s.language, .ru)
    }

    func testFreshInstallStartsInSystemLanguage() {
        let s = LanguageStartup.decide(visible: true, stored: nil, perApp: nil, system: ["uk-UA", "ru-RU"], freshInstall: true)
        XCTAssertEqual(s, .onboarding(.uk))
        XCTAssertEqual(s.language, .uk)
    }

    /// Обновился и не выбирал: русский до выбора, окно один раз с отмеченным языком системы (решение владельца, вопрос 1).
    func testUpdaterKeepsRussianAndIsAskedOnce() {
        let s = LanguageStartup.decide(visible: true, stored: nil, perApp: nil, system: ["en-US"], freshInstall: false)
        XCTAssertEqual(s, .askOnce(preselect: .en))
        XCTAssertEqual(s.language, .ru)
    }

    func testStoredChoiceWins() {
        XCTAssertEqual(LanguageStartup.decide(visible: true, stored: "en", perApp: nil, system: ["uk"], freshInstall: false), .use(.en))
        XCTAssertEqual(LanguageStartup.decide(visible: true, stored: "en", perApp: ["en"], system: ["uk"], freshInstall: true), .use(.en))
    }

    /// Язык программы, выбранный в «Системных настройках → Язык и регион → Программы», побеждает свой.
    func testPerAppLanguageFromSystemSettingsWins() {
        XCTAssertEqual(LanguageStartup.decide(visible: true, stored: "en", perApp: ["uk-UA"], system: ["en"], freshInstall: false), .use(.uk))
        XCTAssertEqual(LanguageStartup.decide(visible: true, stored: nil, perApp: ["ru"], system: ["en"], freshInstall: false), .use(.ru))
        // Чужой язык программы не в счёт.
        XCTAssertEqual(LanguageStartup.decide(visible: true, stored: "uk", perApp: ["de"], system: ["en"], freshInstall: false), .use(.uk))
    }

    func testVisibility() {
        XCTAssertFalse(LanguageFeature.isVisible(arguments: ["MacUtils"], info: [:]))
        XCTAssertTrue(LanguageFeature.isVisible(arguments: ["MacUtils", "--languages"], info: [:]))
        XCTAssertTrue(LanguageFeature.isVisible(arguments: ["MacUtils"], info: ["MULanguages": true]))
        XCTAssertFalse(LanguageFeature.isVisible(arguments: ["MacUtils"], info: ["MULanguages": false]))
    }
}

/// Модель для окон: выбор пишется в настройки и в AppleLanguages, превью — нет; плашка перезапуска — из Параметров.
@MainActor
final class LanguageModelTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""
    private var saved = AppLanguage.ru

    override func setUp() {
        suite = "MUL10nTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        saved = MUL10n.language
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        MUL10n.language = saved
    }

    func testHiddenModelStaysRussianAndInactive() {
        let model = LanguageModel(defaults: defaults)
        XCTAssertEqual(model.start(visible: false, freshInstall: true, perApp: nil, system: ["uk"]), .hidden)
        XCTAssertFalse(model.isActive)
        XCTAssertEqual(model.current, .ru)
        XCTAssertEqual(MUL10n.language, .ru)
        XCTAssertNil(defaults.object(forKey: LanguageModel.storageKey))
    }

    func testFreshInstallPreviewThenChoose() {
        let model = LanguageModel(defaults: defaults)
        XCTAssertEqual(model.start(visible: true, freshInstall: true, perApp: nil, system: ["uk-UA"]), .onboarding(.uk))
        XCTAssertTrue(model.isActive)
        XCTAssertEqual(MUL10n.language, .uk)
        XCTAssertFalse(model.hasChoice)

        model.preview(.en)
        XCTAssertEqual(model.current, .en)
        XCTAssertEqual(MUL10n.language, .en)
        XCTAssertFalse(model.hasChoice, "превью карточки не сохраняет выбор")

        model.choose(.en)
        XCTAssertEqual(defaults.string(forKey: LanguageModel.storageKey), "en")
        XCTAssertEqual(defaults.stringArray(forKey: LanguageModel.appleLanguagesKey), ["en"])
        XCTAssertFalse(model.restartSuggested, "на первом запуске перезапуск не предлагаем")
    }

    func testChangingLanguageInSettingsSuggestsRestartAndNotifies() {
        defaults.set("ru", forKey: LanguageModel.storageKey)
        let model = LanguageModel(defaults: defaults)
        model.start(visible: true, freshInstall: false, perApp: ["ru"], system: ["uk"])
        XCTAssertEqual(model.launchLanguage, .ru)

        let changed = expectation(forNotification: .appLanguageChanged, object: nil) { ($0.object as? AppLanguage) == .uk }
        model.choose(.uk, fromSettings: true)
        wait(for: [changed], timeout: 1)
        XCTAssertTrue(model.restartSuggested)
        XCTAssertEqual(MUL10n.language, .uk)

        // Вернули язык запуска — тексты macOS и так на нём, плашка не нужна.
        model.choose(.ru, fromSettings: true)
        XCTAssertFalse(model.restartSuggested)
    }

    /// Обновившийся без выбора: русский, пока не ответил; выбор из «Системных настроек» сохраняется как свой.
    func testUpdaterAndPerAppOverride() {
        let updater = LanguageModel(defaults: defaults)
        XCTAssertEqual(updater.start(visible: true, freshInstall: false, perApp: nil, system: ["en"]), .askOnce(preselect: .en))
        XCTAssertEqual(MUL10n.language, .ru)
        XCTAssertFalse(updater.hasChoice)

        let overridden = LanguageModel(defaults: defaults)
        XCTAssertEqual(overridden.start(visible: true, freshInstall: false, perApp: ["uk"], system: ["en"]), .use(.uk))
        XCTAssertEqual(defaults.string(forKey: LanguageModel.storageKey), "uk")
        XCTAssertEqual(MUL10n.language, .uk)
    }
}

/// Формы числа по CLDR: MUL10n выбирает их сам (каталог читается как JSON, без .stringsdict).
final class PluralCategoryTests: XCTestCase {
    func testRussianAndUkrainian() {
        for language in [AppLanguage.ru, .uk] {
            XCTAssertEqual([0, 1, 2, 4, 5, 11, 12, 14, 21, 22, 25, 101, 111, 112, 1001].map { MUL10n.pluralCategory($0, language: language) },
                           ["many", "one", "few", "few", "many", "many", "many", "many", "one", "few", "many", "one", "many", "many", "one"])
        }
        XCTAssertEqual(MUL10n.pluralCategory(-1, language: .uk), "one")
    }

    func testEnglish() {
        XCTAssertEqual([0, 1, 2, 11, 21].map { MUL10n.pluralCategory($0, language: .en) }, ["other", "one", "other", "other", "other"])
    }
}
