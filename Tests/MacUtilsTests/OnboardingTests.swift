import XCTest
@testable import MacUtils
@testable import MUCore
@testable import MUAudio
import MUFeatureCatalog
import MUL10n

final class OnboardingTests: XCTestCase {
    /// Своё хранилище у каждого теста: при `swift test --parallel` тесты идут в разных процессах одновременно.
    private var suites: [String] = []

    override func tearDown() {
        for name in suites { UserDefaults.standard.removePersistentDomain(forName: name) }
        suites = []
        super.tearDown()
    }

    private func defaults() -> UserDefaults {
        let name = "mac-utils.onboarding-tests." + UUID().uuidString
        suites.append(name)
        UserDefaults.standard.removePersistentDomain(forName: name)
        return UserDefaults(suiteName: name)!
    }

    func testOnlyExplicitFalseNeedsOnboarding() {
        XCTAssertTrue(FirstRun.needsOnboarding(done: false))
        XCTAssertFalse(FirstRun.needsOnboarding(done: true))
        XCTAssertFalse(FirstRun.needsOnboarding(done: nil), "обновившийся пользователь вводных шагов не видит")
    }

    func testCleanInstallMarksOnboardingPending() {
        let defaults = defaults()
        FirstRun.beginOnboardingIfFirstLaunch(defaults: defaults, firstLaunch: true)
        XCTAssertEqual(defaults.object(forKey: Pref.onboardingDone) as? Bool, false)
    }

    func testExistingUserIsNotOnboarded() {
        let defaults = defaults()
        FirstRun.beginOnboardingIfFirstLaunch(defaults: defaults, firstLaunch: false)
        XCTAssertNil(defaults.object(forKey: Pref.onboardingDone))
    }

    func testFinishedOnboardingIsNotReset() {
        let defaults = defaults()
        defaults.set(true, forKey: Pref.onboardingDone)
        FirstRun.beginOnboardingIfFirstLaunch(defaults: defaults, firstLaunch: true)
        XCTAssertEqual(defaults.object(forKey: Pref.onboardingDone) as? Bool, true)
    }

    /// Каталог «Функции», этап 2: наборы → разрешения только для выбранного (без шага «три разрешения сразу»).
    func testOnboardingHasPresetsThenPermissions() {
        XCTAssertEqual(OnboardingContent.Step.steps(languages: false), [.presets, .permissions])
    }

    /// Языки (этап 0): шаг «Язык» первым — только когда выбор языка не скрыт.
    func testLanguageStepComesFirstWhenLanguagesVisible() {
        XCTAssertEqual(OnboardingContent.Step.steps(languages: true), [.language, .presets, .permissions])
    }

    // MARK: Языки при запуске (LanguageGlue.startup)

    @MainActor
    private func languageStartup(_ defaults: UserDefaults, system: [String] = ["en-US"]) -> LanguageStartup {
        let saved = MUL10n.language
        defer { MUL10n.language = saved }
        return LanguageGlue.startup(defaults: defaults, model: LanguageModel(defaults: defaults), visible: true,
                                    perApp: nil, system: system)
    }

    @MainActor
    func testFreshInstallGetsLanguageStep() {
        XCTAssertEqual(languageStartup(defaults()), .onboarding(.en))
    }

    /// Ревью этапа 0: обновился с версии до каталога «Функции», когда-то закрыв старые вводные шаги
    /// (`onboardingDone == false`). Вводных шагов он больше не увидит — значит, русский до выбора и окно один раз,
    /// а не молча язык системы.
    @MainActor
    func testUpdaterWithUnfinishedOldOnboardingIsAskedOnce() {
        let defaults = defaults()
        defaults.set(true, forKey: Pref.didShowWelcome)
        defaults.set(false, forKey: Pref.onboardingDone)
        XCTAssertEqual(languageStartup(defaults), .askOnce(preselect: .en))
        XCTAssertEqual(defaults.object(forKey: Pref.onboardingDone) as? Bool, true)
    }

    /// После переноса в каталог незаконченные вводные шаги (новые) показываются снова — и шаг «Язык» в них.
    @MainActor
    func testUnfinishedCatalogOnboardingKeepsLanguageStep() {
        let defaults = defaults()
        defaults.set(true, forKey: Pref.didShowWelcome)
        defaults.set(true, forKey: FeatureCatalog.migratedKey)
        defaults.set(false, forKey: Pref.onboardingDone)
        XCTAssertEqual(languageStartup(defaults, system: ["uk-UA"]), .onboarding(.uk))
    }

    @MainActor
    func testUpdaterWithoutChoiceIsAskedOnce() {
        let defaults = defaults()
        defaults.set("1.14", forKey: Pref.lastSeenChangelog)
        XCTAssertEqual(languageStartup(defaults, system: ["de-DE"]), .askOnce(preselect: .en))
    }
}
