import XCTest
@testable import MacUtils
@testable import MUCore
@testable import MUDesign
@testable import MUFeatureCatalog

/// Каталог «Функции», этап 2: наборы первого запуска, разрешения по запросу, «Включить и выполнить», «Открыть файл».
/// Системных окон нет: запрос разрешений и проверка TCC подменены.
@MainActor
final class FeatureStage2Tests: XCTestCase {
    private var savedIsGranted: ((FeaturePermission) -> Bool)!
    private var savedRequest: (([FeaturePermission]) -> Void)!
    private var requested: [[FeaturePermission]] = []
    /// Ключи функций, которые тест мог переключить в стандартных настройках, — убираются после теста.
    private var touchedKeys: [String] = []

    override func setUp() {
        savedIsGranted = FeatureGlue.isGranted
        savedRequest = FeatureGlue.requestPermissions
        FeatureGlue.isGranted = { _ in false }
        FeatureGlue.requestPermissions = { [unowned self] in requested.append($0) }
    }

    override func tearDown() {
        FeatureGlue.isGranted = savedIsGranted
        FeatureGlue.requestPermissions = savedRequest
        for key in touchedKeys + [FeatureCatalog.savedKey, FeatureCatalog.cascadedKey] { UserDefaults.standard.removeObject(forKey: key) }
        FeatureGlue.model.refresh()
    }

    private func touch(_ id: String) {
        guard let feature = FeatureGlue.catalog.feature(id) else { return XCTFail(id) }
        touchedKeys += feature.keys + feature.serviceKeys
        for key in feature.keys { UserDefaults.standard.set(false, forKey: key) }
        FeatureGlue.model.refresh()
    }

    // MARK: Наборы

    func testPresetsAreNonPersonalExistingFeatures() {
        XCTAssertEqual(FeatureList.presets.map(\.title), ["Основное", "Перешёл с Windows", "Звонки и встречи", "Файлы и система"])
        XCTAssertEqual(FeatureList.presets.filter(\.recommended).map(\.id), ["basic"])
        XCTAssertEqual(FeatureList.recommendedFeatures, ["screenshot", "windows", "layout", "uninstaller"])
        for preset in FeatureList.presets {
            for id in preset.featureIDs {
                let feature = FeatureGlue.catalog.feature(id)
                XCTAssertNotNil(feature, "\(preset.id): нет функции \(id)")
                XCTAssertEqual(feature?.personal, false, "\(preset.id): личное \(id) в наборе")
            }
        }
    }

    /// Чистая установка на настоящем списке: до выбора включено только «Основное», личное выключено.
    func testFreshInstallStartsWithRecommendedPreset() {
        let name = "FeatureStage2Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        Pref.register()
        defaults.register(defaults: UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain))
        let catalog = FeatureCatalog(features: FeatureList.all, defaults: defaults)
        catalog.registerDefaults()
        catalog.migrateIfNeeded(existingInstall: false, persistedKeys: [], legacyDefaults: FeatureList.legacyDefaults,
                                freshPreset: FeatureList.recommendedFeatures)
        XCTAssertEqual(catalog.enabledIDs, FeatureList.recommendedFeatures)
        XCTAssertFalse(catalog.enabledPermissions.contains(.microphone), "на чистой установке микрофон не нужен")
        // Выбор в окне: «Основное» + «Звонки и встречи».
        let chosen = OnboardingPlan.features(FeatureList.presets, selected: ["basic", "calls"])
        catalog.applyPresets(chosen)
        XCTAssertEqual(catalog.enabledIDs, chosen)
        XCTAssertFalse(catalog.isOn("pc"))
    }

    func testOnboardingSummary() {
        XCTAssertEqual(OnboardingPlan.summary(features: 4, missing: [.accessibility]),
                       "Будет включено 4 функции · macOS спросит 1 разрешение: Универсальный доступ")
        XCTAssertEqual(OnboardingPlan.summary(features: 7, missing: []), "Будет включено 7 функций · разрешения не нужны")
        XCTAssertEqual(OnboardingPlan.summary(features: 1, missing: [.accessibility, .screenRecording]),
                       "Будет включено 1 функция · macOS спросит 2 разрешения: Универсальный доступ, Запись экрана")
        XCTAssertEqual(OnboardingPlan.summary(features: 0, missing: []), "Ничего не выбрано — функции можно включить в каталоге")
    }

    func testOnboardingAsksOnlyMissingAskablePermissions() {
        let files = OnboardingPlan.features(FeatureList.presets, selected: ["files"])
        XCTAssertEqual(OnboardingPlan.missing(files, isGranted: { _ in false }), [],
                       "«Файлы и система»: полный доступ к диску и автоматизацию macOS спросит сама, при использовании")
        let basic = FeatureList.recommendedFeatures
        XCTAssertEqual(OnboardingPlan.missing(basic, isGranted: { _ in false }), [.accessibility, .screenRecording])
        XCTAssertEqual(OnboardingPlan.missing(basic, isGranted: { $0 == .accessibility }), [.screenRecording])
    }

    // MARK: Первый запуск без «трёх разрешений»

    func testUpdateSkipsUnfinishedOldOnboarding() throws {
        let name = "FeatureStage2Tests.onb.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: Pref.onboardingDone)
        FirstRun.skipOnboardingOnUpdate(defaults: defaults, existingInstall: false, catalogMigrated: false)
        XCTAssertEqual(defaults.object(forKey: Pref.onboardingDone) as? Bool, false, "чистая установка — наборы покажутся")
        FirstRun.skipOnboardingOnUpdate(defaults: defaults, existingInstall: true, catalogMigrated: true)
        XCTAssertEqual(defaults.object(forKey: Pref.onboardingDone) as? Bool, false, "каталог уже был — не трогаем")
        FirstRun.skipOnboardingOnUpdate(defaults: defaults, existingInstall: true, catalogMigrated: false)
        XCTAssertEqual(defaults.object(forKey: Pref.onboardingDone) as? Bool, true, "обновился до каталога — наборы не показываются")
        XCTAssertFalse(FirstRun.needsOnboarding(done: defaults.object(forKey: Pref.onboardingDone) as? Bool))
    }

    func testSettingsReopenForAccessibilityOnlyIfEnabledFeaturesNeedIt() {
        XCTAssertEqual(FirstRun.plan(firstLaunch: false, accessibility: false, needsAccessibility: false, wantsMoveOffer: true),
                       .init(showSettings: false, offerMove: true), "включённым не нужен доступ — окно настроек не навязываем")
        XCTAssertTrue(FirstRun.plan(firstLaunch: false, accessibility: false, needsAccessibility: true, wantsMoveOffer: true).showSettings)
        XCTAssertTrue(FirstRun.plan(firstLaunch: true, accessibility: true, needsAccessibility: false, wantsMoveOffer: true).showSettings)
    }

    // MARK: Разрешения по запросу

    func testEnableAsksOnlyMissingPermissionsOfThatFeature() {
        touch("annotate")
        FeatureGlue.isGranted = { $0 == .accessibility }
        XCTAssertEqual(FeatureGlue.missingPermissions("annotate"), [.screenRecording])
        FeatureGlue.enable("annotate")
        XCTAssertTrue(FeatureGlue.isOn("annotate"))
        XCTAssertEqual(requested, [[.screenRecording]])
    }

    func testEnableWithoutMissingPermissionsAsksNothing() {
        touch("shelf")
        FeatureGlue.enable("shelf")
        XCTAssertTrue(FeatureGlue.isOn("shelf"))
        XCTAssertEqual(requested, [], "полке разрешения не нужны")
        touch("cleanup")
        FeatureGlue.enable("cleanup")
        XCTAssertEqual(requested, [], "полный доступ к диску macOS спросит при использовании")
    }

    func testEnablingDependentAsksPermissionsOfRequiredToo() {
        touch("pc")
        touch("moonlightKeys")
        XCTAssertEqual(FeatureGlue.missingPermissions("moonlightKeys"), [.accessibility])
    }

    // MARK: «Включить и выполнить»

    func testEveryActionBelongsToExistingFeature() {
        let samples: [AppAction] = [
            .settings, .tools, .featureSearch, .openFinder, .editor(path: nil), .screenshot, .recognizeText, .screenshotsFolder, .qr, .qrScreen, .annotate,
            .snap(.left), .pinWindow, .focus, .shelf, .appVolume, .layoutFix, .fixText, .meeting(.toggle), .breakNow,
            .warmPreview, .warmToggle, .keepAwake(.on), .sortDownloads, .openDownloads, .shareStart(screen: true), .shareStop,
            .shareToggle(screen: false), .shareBar, .watch(code: "1"), .viewerMonitor(1), .player, .playerOpen(path: "/a"),
            .playerTogglePlay, .playerContinue, .remoteConnections, .adminPassword, .pcDesktop, .hiddenScreenToggle, .hiddenScreenWindow,
            .openOnPC, .connectPC, .copilotToggle, .copilotAnswer, .copilotScreen, .copilotPanel, .dockMiniWindow, .dockWatchArea, .dockRemoveArea,
            .dollarsRemove(path: "/a", skipFirst: nil), .dollarsFind(path: "/a"),
        ]
        for action in samples {
            guard let id = action.featureID else {
                XCTAssertTrue([.settings, .tools, .featureSearch, .openFinder].contains(action), "\(action)")
                continue
            }
            XCTAssertNotNil(FeatureGlue.catalog.feature(id), "\(action) → \(id)")
        }
        // Действие горячей клавиши — функции той же клавиши.
        for hotKey in HotKeyAction.allCases where hotKey.section != .general {
            XCTAssertEqual(AppAction(hotKey: hotKey).featureID, FeatureGlue.catalog.feature(forHotKey: hotKey.hotKeyID)?.id, "\(hotKey)")
        }
    }

    func testDisabledFeatureOffersEnableInsteadOfSilence() {
        let off: (String) -> Bool = { $0 != "meetings" && $0 != "share" }
        XCTAssertEqual(AppAction.meeting(.start).gate(isOn: off), .offerEnable("meetings"))
        XCTAssertEqual(AppAction.meeting(.stop).gate(isOn: off), .ignore, "остановить нечего — окно не нужно")
        XCTAssertEqual(AppAction.shareStop.gate(isOn: off), .ignore)
        XCTAssertEqual(AppAction.keepAwake(.off).gate(isOn: { _ in false }), .ignore)
        XCTAssertEqual(AppAction.screenshot.gate(isOn: off), .run)
        XCTAssertEqual(AppAction.settings.gate(isOn: { _ in false }), .run, "настройки и панель — всегда")
    }

    func testRunOfDisabledFeatureShowsEnableWindowNotAction() {
        touch("shelf")
        let saved = AppAction.offerEnable
        defer { AppAction.offerEnable = saved }
        var offered: [(AppAction, String)] = []
        var thens: [() -> Void] = []
        AppAction.offerEnable = { offered.append(($0, $1)); thens.append($2) }
        AppAction.shelf.run()
        XCTAssertEqual(offered.map(\.1), ["shelf"])
        XCTAssertEqual(offered.first?.0, .shelf)
        // Ссылка выключенной функции: окно включения — до вопроса ссылки, вопрос — после включения.
        let savedConfirmer = AppAction.linkConfirmer
        defer { AppAction.linkConfirmer = savedConfirmer }
        var asked = 0
        AppAction.linkConfirmer = { _, _ in asked += 1; return false }
        touch("share")
        AppAction.shareStart(screen: false).runFromLink()
        XCTAssertEqual(offered.map(\.1), ["shelf", "share"])
        XCTAssertEqual(asked, 0, "сначала — только окно включения")
        FeatureGlue.model.setOn("share", true)
        thens.last?()
        XCTAssertEqual(asked, 1, "после включения — вопрос ссылки, как обычно")
    }

    // MARK: «Открыть файл»

    func testOpeningFileQuietlyEnablesPlayerAndEditor() {
        touch("videoPlayer")
        touch("textEditor")
        var notes: [String] = []
        let on = FeatureGlue.enableForOpenedFiles(player: true, editor: false) { notes.append($0) }
        XCTAssertEqual(on, ["videoPlayer"])
        XCTAssertTrue(FeatureGlue.isOn("videoPlayer"))
        XCTAssertFalse(FeatureGlue.isOn("textEditor"), "редактору файлов не досталось — не включаем")
        XCTAssertEqual(notes, ["Видеоплеер"])
        XCTAssertEqual(requested, [], "без вопросов о разрешениях")
        XCTAssertEqual(FeatureGlue.enableForOpenedFiles(player: true, editor: true) { notes.append($0) }, ["textEditor"],
                       "включённый плеер второй раз не объявляется")
    }
}
