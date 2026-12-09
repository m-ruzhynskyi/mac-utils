import XCTest
@testable import MacUtils
@testable import MUCore
@testable import MUDesign
@testable import MUFeatureCatalog

/// Каталог «Функции», этап 3: меню 🔧 по категориям, «★ Избранное», «Поиск функций ⌃⌥⌘K», «Больше функций…».
/// Окон нет: меню только строится, палитра — модель; запрос разрешений подменён.
@MainActor
final class FeatureStage3Tests: XCTestCase {
    private var touchedKeys: [String] = []
    private var savedIsGranted: ((FeaturePermission) -> Bool)!
    private var savedRequest: (([FeaturePermission]) -> Void)!
    private var savedOpen: ((SettingsSection) -> Void)!
    private var requested: [[FeaturePermission]] = []
    private var opened: [SettingsSection] = []

    override func setUp() {
        savedIsGranted = FeatureGlue.isGranted
        savedRequest = FeatureGlue.requestPermissions
        savedOpen = FeaturePaletteModel.openSection
        FeatureGlue.isGranted = { _ in false }
        FeatureGlue.requestPermissions = { [unowned self] in requested.append($0) }
        FeaturePaletteModel.openSection = { [unowned self] in opened.append($0) }
        UserDefaults.standard.removeObject(forKey: FeatureCatalog.favoritesKey)
        // Личное с настоящими службами — выключено: меню строит только пункты-действия.
        set(["hiddenScreen", "copilot"], on: false)
    }

    override func tearDown() {
        FeatureGlue.isGranted = savedIsGranted
        FeatureGlue.requestPermissions = savedRequest
        FeaturePaletteModel.openSection = savedOpen
        AppAction.interceptor = nil
        for key in touchedKeys + [FeatureCatalog.savedKey, FeatureCatalog.cascadedKey, FeatureCatalog.favoritesKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        FeatureGlue.model.refresh()
    }

    private func set(_ ids: [String], on: Bool) {
        for id in ids {
            guard let feature = FeatureGlue.catalog.feature(id) else { return XCTFail(id) }
            touchedKeys += feature.keys + feature.serviceKeys
            for key in feature.keys { UserDefaults.standard.set(on, forKey: key) }
        }
        FeatureGlue.model.refresh()
    }

    private func titles(_ menu: NSMenu) -> [String] {
        menu.items.map { $0.isSeparatorItem ? "—" : $0.isSectionHeader ? "[\($0.title)]" : $0.title }
    }

    // MARK: Меню 🔧

    func testMenuHasOnlyEnabledByCategoryWithFavoritesOnTop() {
        set(["screenshot", "shelf", "textEditor", "windows"], on: true)
        set(["qr", "pc", "meetings", "winter", "wellbeing", "annotate", "focus", "remote", "share", "volume", "videoPlayer", "downloads"], on: false)
        let list = titles(StatusMenu.build())
        XCTAssertEqual(list, ["[★ Избранное]", "Снимок экрана", "Полка", "—",
                              "[Снимки и запись]", "Распознать текст", "—",
                              "[Окна и клавиатура]", "Окно поверх всех", "—",
                              "[Файлы]", "Текстовый редактор", "—",
                              "Открыть панель", "Поиск функций…", "Больше функций…", "Параметры…"])
    }

    func testFavoriteMovesMainItemToTop() {
        set(["screenshot", "shelf", "textEditor"], on: true)
        StatusMenu.setFavorite("textEditor", true)
        StatusMenu.setFavorite("shelf", false)
        let list = titles(StatusMenu.build())
        let favorites = Array(list[1..<list.firstIndex(of: "—")!])
        XCTAssertEqual(favorites, ["Снимок экрана", "Текстовый редактор"])
        XCTAssertEqual(list.filter { $0 == "Текстовый редактор" }.count, 1, "в категории — не повторяется")
        XCTAssertTrue(list.contains("[Файлы]"), "полка — снова в своей категории")
    }

    func testMenuItemRunsTheSameAction() {
        set(["shelf"], on: true)
        var ran: [AppAction] = []
        AppAction.interceptor = { ran.append($0) }
        let menu = StatusMenu.build()
        let shelf = menu.items.first { $0.title == "Полка" }
        XCTAssertNotNil(shelf)
        if let shelf { StatusMenu.Target.shared.perform(shelf) }
        let search = menu.items.first { $0.title == "Поиск функций…" }
        if let search { StatusMenu.Target.shared.perform(search) }
        XCTAssertEqual(ran, [.shelf, .featureSearch])
        XCTAssertEqual(shelf?.keyEquivalentModifierMask, [.control, .option], "подпись сочетания ⌃⌥D")
    }

    /// Подпись есть у всех сочетаний по умолчанию — и у «⌃⌥P (З)», и у «⌃⌥⌘,».
    func testEveryDefaultHotKeyHasMenuLabel() {
        for action in HotKeyAction.allCases {
            XCTAssertNotNil(StatusMenu.keyEquivalent(action.defaultCombo), action.rawValue)
        }
        XCTAssertEqual(StatusMenu.keyEquivalent(HotKeyAction.windowPin.defaultCombo)?.character, "p")
        XCTAssertEqual(StatusMenu.keyEquivalent(HotKeyAction.settings.defaultCombo)?.character, ",")
    }

    func testMenuEntriesBelongToExistingFeatures() {
        for entry in StatusMenu.entries { XCTAssertNotNil(FeatureGlue.catalog.feature(entry.feature), entry.feature) }
        XCTAssertTrue(Set(StatusMenu.defaultFavorites).isSubset(of: StatusMenu.featuresInMenu))
    }

    // MARK: «Поиск функций ⌃⌥⌘K»

    func testFeatureSearchHotKeyAndLink() {
        XCTAssertEqual(HotKeyAction.featureSearch.defaultCombo.keys, HotKeyRegistry.combo(for: .featureSearch).keys)
        XCTAssertEqual(HotKeyAction.featureSearch.hotKeyID, HotKeyID.featureSearch)
        XCTAssertTrue(FeatureGlue.catalog.allowsHotKey(HotKeyID.featureSearch), "общее — не выключается каталогом")
        XCTAssertEqual(AppAction(hotKey: .featureSearch), .featureSearch)
        XCTAssertEqual(AppAction(url: URL(string: "macutils://find-feature")!), .featureSearch)
        XCTAssertNil(AppAction.featureSearch.featureID)
        let defaults = HotKeyAction.allCases.map(\.defaultCombo)
        XCTAssertEqual(defaults.filter { $0 == HotKeyAction.featureSearch.defaultCombo }.count, 1, "⌃⌥⌘K ни с чем не совпадает")
        XCTAssertNil(HotKeyConflicts.system(HotKeyAction.featureSearch.defaultCombo))
    }

    /// Важное ревью: кто до обновления отдал ⌃⌥⌘K своему действию — палитра уступает, его клавиша работает как раньше.
    func testFeatureSearchYieldsToUsersOwnShortcut() throws {
        let name = "FeatureStage3Tests.hk.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertNil(HotKeyRegistry.featureSearchOwner(defaults: defaults), "по умолчанию ⌃⌥⌘K свободно")
        let k = HotKeyAction.featureSearch.defaultCombo
        HotKeyRegistry.setCombo(k, for: .textEditor, defaults: defaults)
        XCTAssertEqual(HotKeyRegistry.featureSearchOwner(defaults: defaults), .textEditor)
        XCTAssertEqual(HotKeyRegistry.combo(for: .textEditor, defaults: defaults), k, "его сочетание не тронуто")
        // Прежние ключи раскладки — тоже.
        HotKeyRegistry.reset(.textEditor, defaults: defaults)
        HotKeyRegistry.setCombo(k, for: .layoutFix, defaults: defaults)
        XCTAssertEqual(HotKeyRegistry.featureSearchOwner(defaults: defaults), .layoutFix)
        // Палитре выбрали другое — уступать больше некому.
        HotKeyRegistry.setCombo(LayoutHotKey(keyCode: 11, modifiers: 0x0100 | 0x0800 | 0x1000), for: .featureSearch, defaults: defaults)
        XCTAssertNil(HotKeyRegistry.featureSearchOwner(defaults: defaults))
    }

    func testPaletteFocusesFieldOnEveryShow() {
        let model = FeaturePaletteModel()
        let before = model.focusRequest
        model.reset()
        model.reset()
        XCTAssertEqual(model.focusRequest, before + 2)
    }

    func testPaletteOpensEnabledSection() {
        set(["windows"], on: true)
        let model = FeaturePaletteModel(query: "окна")
        XCTAssertEqual(model.selection, 0, "первая строка выбрана сразу")
        model.selection = model.rows.firstIndex(of: .section(.windows))
        XCTAssertNotNil(model.selection)
        model.activateSelection(command: false)
        XCTAssertEqual(opened, [.windows])
        XCTAssertTrue(requested.isEmpty)
    }

    func testPaletteEnablesWithoutPermissionsAtOnce() {
        set(["shelf"], on: false)
        let model = FeaturePaletteModel(query: "полка")
        let index = model.rows.firstIndex(of: .feature("shelf"))
        XCTAssertNotNil(index)
        model.selection = index
        model.activateSelection(command: false)
        XCTAssertTrue(FeatureGlue.isOn("shelf"))
        XCTAssertEqual(opened, [.shelf], "и сразу её страница")
        XCTAssertTrue(requested.isEmpty)
    }

    func testPaletteAsksPermissionsInPlaceThenEnables() {
        set(["meetings"], on: false)
        let model = FeaturePaletteModel(query: "записи встреч")
        guard let index = model.rows.firstIndex(of: .feature("meetings")) else { return XCTFail("нет записей встреч") }
        model.selection = index
        model.activateSelection(command: false)
        XCTAssertEqual(model.expanded, "meetings", "сначала — что спросит macOS")
        XCTAssertFalse(FeatureGlue.isOn("meetings"))
        XCTAssertTrue(requested.isEmpty)
        model.move(0)
        XCTAssertNil(model.expanded, "стрелки сворачивают")
        model.activateSelection(command: false)
        model.activateSelection(command: false)
        XCTAssertTrue(FeatureGlue.isOn("meetings"))
        XCTAssertEqual(requested.count, 1)
        XCTAssertEqual(opened, [.meetings])
    }

    func testPaletteCommandReturnOnlyDescribes() {
        set(["meetings"], on: false)
        let model = FeaturePaletteModel(query: "записи встреч")
        model.selection = model.rows.firstIndex(of: .feature("meetings"))
        model.activateSelection(command: true)
        XCTAssertFalse(FeatureGlue.isOn("meetings"))
        XCTAssertEqual(opened, [.meetings], "страница выключенной — описание и «Включить»")
    }

    /// Замечание человека (palette-search): на «запись» первыми — функции, где совпало, «Общие» — после них.
    func testPaletteRanksFeaturesAboveServiceSections() {
        set(["screenshot", "windows", "switcher"], on: true)
        let model = FeaturePaletteModel(query: "запись")
        guard case .section(let first) = model.rows.first else { return XCTFail("нет включённых строк") }
        XCTAssertEqual(first, .screenshot, "«запись» — в описании «Снимков экрана»")
        let sections = model.result.sections
        if let general = sections.firstIndex(of: .general), let shot = sections.firstIndex(of: .screenshot) {
            XCTAssertLessThan(shot, general, "служебные разделы — ниже функций")
        }
        let service: Set<SettingsSection> = [.general, .features, .hotKeys, .exclusions, .panel]
        let firstService = sections.firstIndex { service.contains($0) } ?? sections.count
        XCTAssertTrue(sections[firstService...].allSatisfy(service.contains), "после первого служебного — только служебные")
        // Название важнее описания: «окна» — сначала «Окна», потом переключатель (окна у него в описании).
        let windows = FeaturePaletteModel(query: "окна").result.sections
        XCTAssertEqual(windows.first, .windows)
    }

    func testPaletteEmptyQueryShowsNothing() {
        let model = FeaturePaletteModel()
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertNil(model.selection)
        model.activateSelection(command: false)
        XCTAssertTrue(opened.isEmpty)
    }

    // MARK: Избранное в каталоге

    func testFavoriteStarUpdatesModel() {
        let focus = FeatureFocus.shared
        focus.setFavorite("qr", true)
        XCTAssertTrue(focus.favorites.contains("qr"))
        XCTAssertTrue(StatusMenu.isFavorite("qr"))
        focus.setFavorite("qr", false)
        XCTAssertFalse(focus.favorites.contains("qr"))
    }
}
