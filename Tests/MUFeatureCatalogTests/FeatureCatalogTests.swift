import XCTest
import MUDesign
@testable import MUFeatureCatalog

final class FeatureCatalogTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "FeatureCatalogTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    // Как в приложении: функции с прежним ключом (`*Enabled`), составная («Окна»), свои ключи (общая и личная),
    // фоновые ключи.
    private let features: [FeatureDescriptor] = [
        FeatureDescriptor(id: "scroll", section: .smoothScroll, title: "Плавная прокрутка", summary: "Колесо мыши плавно",
                          symbol: "computermouse", category: .windowsInput, keys: ["smoothScrollEnabled"], hotKeyIDs: [7]),
        FeatureDescriptor(id: "winKeys", section: .winKeys, title: "Клавиши Windows", summary: "Ctrl+C",
                          symbol: "keyboard", category: .windowsInput, keys: ["winKeysEnabled"]),
        FeatureDescriptor(id: "windows", section: .windows, title: "Окна", summary: "К краю — половина",
                          symbol: "rectangle.split.2x2", category: .windowsInput,
                          keys: ["windowSnapEnabled", "windowPinEnabled", "windowMemoryEnabled"], hotKeyIDs: [9]),
        FeatureDescriptor(id: "textEditor", section: .textEditor, title: "Текстовый редактор", summary: "Вкладки и кодировки",
                          symbol: "doc.plaintext", category: .files, keys: ["feature.textEditor"], ownsKey: true, hotKeyIDs: [5]),
        FeatureDescriptor(id: "wellbeing", section: .wellbeing, title: "Перерывы", summary: "Тёплый экран вечером",
                          symbol: "sun.horizon", category: .focus, keys: ["feature.wellbeing"], ownsKey: true,
                          serviceKeys: ["breakReminderEnabled", "warmScreenEnabled"]),
        FeatureDescriptor(id: "pc", section: .pc, title: "Windows-ПК", summary: "Связь с ПК через Tailscale, запись",
                          symbol: "pc", category: .remote, keys: ["feature.pc"], ownsKey: true, freshDefault: false,
                          hotKeyIDs: [11, 12], personal: true),
        FeatureDescriptor(id: "keys", section: nil, title: "Клавиатура Mac в Moonlight", summary: "⌘C на ПК",
                          symbol: "keyboard", category: .remote, keys: ["moonlightKeysEnabled"], freshDefault: false,
                          requires: ["pc"], personal: true),
    ]

    /// Умолчания нынешней версии (`Pref.register`).
    private func registerAppDefaults(_ values: [String: Any] = ["smoothScrollEnabled": true, "winKeysEnabled": false,
                                                                 "windowSnapEnabled": true, "windowPinEnabled": true,
                                                                 "windowMemoryEnabled": true, "breakReminderEnabled": false,
                                                                 "warmScreenEnabled": false, "moonlightKeysEnabled": true]) {
        defaults.register(defaults: values)
    }

    private func makeCatalog() -> FeatureCatalog {
        let catalog = FeatureCatalog(features: features, defaults: defaults)
        catalog.registerDefaults()
        return catalog
    }

    // MARK: Выключатели

    func testFeatureWithExistingKeyIsSwitchedByThatKey() {
        registerAppDefaults()
        let catalog = makeCatalog()
        let scroll = catalog.feature("scroll")!
        XCTAssertTrue(catalog.isOn(scroll))
        catalog.setOn(scroll, false)
        XCTAssertEqual(defaults.object(forKey: "smoothScrollEnabled") as? Bool, false, "тот же ключ, что на странице")
        XCTAssertFalse(catalog.isOn(scroll))
        defaults.set(true, forKey: "smoothScrollEnabled")
        XCTAssertTrue(catalog.isOn(scroll), "выключатель на странице включает и в каталоге")
    }

    func testCompositeFeatureIsOnWhileAnyPartIsOnAndRestoresParts() {
        registerAppDefaults()
        let catalog = makeCatalog()
        let windows = catalog.feature("windows")!
        defaults.set(false, forKey: "windowSnapEnabled")
        XCTAssertTrue(catalog.isOn(windows), "раскладка выключена, но «поверх всех» работает — функция включена")
        catalog.setOn(windows, false)
        for key in windows.keys { XCTAssertFalse(defaults.bool(forKey: key), key) }
        catalog.setOn(windows, true)
        XCTAssertFalse(defaults.bool(forKey: "windowSnapEnabled"), "вернулось как было, а не «всё включить»")
        XCTAssertTrue(defaults.bool(forKey: "windowPinEnabled"))
        XCTAssertTrue(defaults.bool(forKey: "windowMemoryEnabled"))
        XCTAssertNil(defaults.object(forKey: FeatureCatalog.savedKey), "запомненное убрано")
    }

    func testEnablingWithoutSavedStateTurnsOnFirstKey() {
        registerAppDefaults(["windowSnapEnabled": false, "windowPinEnabled": false, "windowMemoryEnabled": false])
        let catalog = makeCatalog()
        let windows = catalog.feature("windows")!
        XCTAssertFalse(catalog.isOn(windows))
        catalog.setOn(windows, true)
        XCTAssertTrue(defaults.bool(forKey: "windowSnapEnabled"))
        XCTAssertFalse(defaults.bool(forKey: "windowPinEnabled"))
    }

    func testServiceKeysAreOffWhileFeatureIsOffAndComeBack() {
        registerAppDefaults()
        let catalog = makeCatalog()
        let wellbeing = catalog.feature("wellbeing")!
        defaults.set(true, forKey: "warmScreenEnabled")
        catalog.setOn(wellbeing, false)
        XCTAssertFalse(defaults.bool(forKey: "warmScreenEnabled"), "тёплый экран останавливается своим же ключом")
        XCTAssertFalse(catalog.isOn(wellbeing))
        catalog.setOn(wellbeing, true)
        XCTAssertTrue(defaults.bool(forKey: "warmScreenEnabled"), "после включения — как было")
        XCTAssertFalse(defaults.bool(forKey: "breakReminderEnabled"))
    }

    func testSectionsAndHotKeysOfDisabledFeatureAreHidden() {
        registerAppDefaults()
        let catalog = makeCatalog()
        XCTAssertTrue(catalog.isVisible(.general), "общие разделы всегда видны")
        XCTAssertTrue(catalog.isVisible(.hotKeys))
        XCTAssertFalse(catalog.isVisible(.winKeys))
        XCTAssertTrue(catalog.isVisible(.smoothScroll))
        XCTAssertFalse(catalog.isVisible(.pc), "личное на чистой установке выключено")
        XCTAssertTrue(catalog.allowsHotKey(5))
        XCTAssertFalse(catalog.allowsHotKey(11))
        XCTAssertTrue(catalog.allowsHotKey(1), "сочетание без функции (настройки, панель) — всегда")
        catalog.setOn(catalog.feature("scroll")!, false)
        XCTAssertFalse(catalog.allowsHotKey(7))
        XCTAssertFalse(catalog.isVisible(.smoothScroll))
    }

    // MARK: Перенос

    /// Что было включено до каталога: функции «всегда есть» (свои ключи) были всегда, прежние — по своим ключам.
    private func enabledBeforeCatalog(_ catalog: FeatureCatalog) -> Set<String> {
        Set(features.filter { $0.ownsKey || $0.keys.contains { defaults.bool(forKey: $0) } }.map(\.id))
    }

    private func persisted() -> Set<String> { Set(defaults.persistentDomain(forName: suite).map { Array($0.keys) } ?? []) }

    func testUpdateKeepsEnabledSetEvenIfDefaultsChangeLater() {
        registerAppDefaults()
        // Пользователь до обновления: выключил прокрутку, включил клавиши Windows, перерывы; остальное не трогал.
        defaults.set(false, forKey: "smoothScrollEnabled")
        defaults.set(true, forKey: "winKeysEnabled")
        defaults.set(true, forKey: "breakReminderEnabled")
        let catalog = makeCatalog()
        let before = enabledBeforeCatalog(catalog)
        let breaks = defaults.bool(forKey: "breakReminderEnabled")

        catalog.migrateIfNeeded(existingInstall: true, persistedKeys: persisted())
        XCTAssertEqual(catalog.enabledIDs, before, "после обновления набор включённого не изменился")
        XCTAssertTrue(catalog.isOn("pc"), "личное, что было на виду, не пропало")
        XCTAssertEqual(defaults.bool(forKey: "breakReminderEnabled"), breaks, "настройки функций не тронуты")

        // Следующая версия меняет умолчания (чистая установка — минимум): у обновившегося ничего не меняется.
        registerAppDefaults(["smoothScrollEnabled": false, "windowSnapEnabled": false, "windowPinEnabled": false,
                             "windowMemoryEnabled": false, "feature.textEditor": false, "feature.wellbeing": false])
        XCTAssertEqual(catalog.enabledIDs, before)
    }

    func testFreshInstallGetsDefaultsAndTurnsOffOnlyFreshOffLegacyKeys() {
        registerAppDefaults()
        let catalog = makeCatalog()
        let written = catalog.migrateIfNeeded(existingInstall: false, persistedKeys: [])
        XCTAssertEqual(written, ["moonlightKeysEnabled"], "личное с прежним ключом выключается записью, умолчание не меняется")
        XCTAssertTrue(defaults.bool(forKey: FeatureCatalog.migratedKey))
        XCTAssertEqual(catalog.enabledIDs, ["scroll", "windows", "textEditor", "wellbeing"])
    }

    /// Умолчания поменялись в той же версии, где впервые идёт перенос (наборы этапа 2): у обновившегося — прежние.
    func testUpdateUsesLegacyDefaultsNotCurrentOnes() {
        registerAppDefaults()
        let legacy = ["smoothScrollEnabled": true, "winKeysEnabled": false, "windowSnapEnabled": true,
                      "windowPinEnabled": true, "windowMemoryEnabled": true, "moonlightKeysEnabled": true]
        let catalog = makeCatalog()
        let before = enabledBeforeCatalog(catalog)
        registerAppDefaults(["smoothScrollEnabled": false, "windowSnapEnabled": false, "windowPinEnabled": false,
                             "windowMemoryEnabled": false, "winKeysEnabled": true, "moonlightKeysEnabled": false])
        catalog.migrateIfNeeded(existingInstall: true, persistedKeys: persisted(), legacyDefaults: legacy)
        XCTAssertEqual(catalog.enabledIDs, before, "набор включённого — как до обновления")
        XCTAssertFalse(catalog.isOn("winKeys"), "и не включилось то, что было выключено")
    }

    func testDependentTurnsOffWithRequiredAndComesBack() {
        registerAppDefaults()
        let catalog = makeCatalog()
        catalog.migrateIfNeeded(existingInstall: true, persistedKeys: persisted())
        XCTAssertTrue(catalog.isOn("keys"))
        catalog.setOn(catalog.feature("pc")!, false)
        XCTAssertFalse(defaults.bool(forKey: "moonlightKeysEnabled"), "без ПК клавиатура Moonlight выключена своим ключом")
        XCTAssertFalse(catalog.isOn("keys"))
        catalog.setOn(catalog.feature("pc")!, true)
        XCTAssertTrue(catalog.isOn("keys"), "включили ПК — вернулась и она")
        XCTAssertNil(defaults.object(forKey: FeatureCatalog.cascadedKey))

        catalog.setOn(catalog.feature("keys")!, false)
        catalog.setOn(catalog.feature("pc")!, false)
        catalog.setOn(catalog.feature("pc")!, true)
        XCTAssertFalse(catalog.isOn("keys"), "выключенная человеком не возвращается")
        catalog.setOn(catalog.feature("pc")!, false)
        catalog.setOn(catalog.feature("keys")!, true)
        XCTAssertTrue(catalog.isOn("pc"), "включить зависимую — включить и то, без чего она не работает")
        XCTAssertTrue(catalog.isOn("keys"))
    }

    func testDependentIsOffWhileRequiredIsOffEvenIfItsKeyIsOn() {
        registerAppDefaults()
        let catalog = makeCatalog()
        XCTAssertTrue(defaults.bool(forKey: "moonlightKeysEnabled"))
        XCTAssertFalse(catalog.isOn("keys"), "ПК выключен — клавиатура Moonlight не считается включённой")
    }

    func testMigrationRunsOnceAndDoesNotOverrideUserChoice() {
        registerAppDefaults()
        let catalog = makeCatalog()
        defaults.set(false, forKey: "feature.textEditor")
        let written = catalog.migrateIfNeeded(existingInstall: true, persistedKeys: persisted())
        XCTAssertFalse(written.contains("feature.textEditor"), "уже записанное не перезаписывается")
        XCTAssertFalse(catalog.isOn("textEditor"))
        catalog.setOn(catalog.feature("pc")!, false)
        XCTAssertEqual(catalog.migrateIfNeeded(existingInstall: true, persistedKeys: persisted()), [], "второй раз — ничего")
        XCTAssertFalse(catalog.isOn("pc"))
    }

    // MARK: Наборы и разрешения

    /// Блокер ревью этапа 2: обновившийся (старые вводные шаги не пройдены) нажал «Продолжить» — ничего не выключилось.
    func testPresetsOnUpdateOnlyAddNeverTurnOff() {
        registerAppDefaults()
        let catalog = makeCatalog()
        catalog.migrateIfNeeded(existingInstall: true, persistedKeys: persisted())
        let before = catalog.enabledIDs
        XCTAssertFalse(catalog.applyPresets(["winKeys"]))
        XCTAssertEqual(catalog.enabledIDs, before.union(["winKeys"]), "после «Продолжить» набор включённого тот же, плюс выбранное")
    }

    func testPresetsAreExactOnlyOnceOnFreshInstallBeforeManualChanges() {
        registerAppDefaults()
        let catalog = makeCatalog()
        catalog.migrateIfNeeded(existingInstall: false, persistedKeys: [], freshPreset: ["scroll"])
        XCTAssertTrue(catalog.applyPresets(["textEditor", "pc"]), "первый выбор на чистой установке — ровно он")
        XCTAssertEqual(catalog.enabledIDs, ["textEditor"], "личное (ПК) наборы не включают")
        XCTAssertFalse(catalog.applyPresets(["windows"]), "второй раз — только добавить")
        XCTAssertEqual(catalog.enabledIDs, ["textEditor", "windows"])
    }

    func testManualChangeBeforePresetsKeepsIt() {
        registerAppDefaults()
        let catalog = makeCatalog()
        catalog.migrateIfNeeded(existingInstall: false, persistedKeys: [], freshPreset: ["scroll"])
        catalog.setOn(catalog.feature("wellbeing")!, true)
        catalog.applyPresets(["windows"])
        XCTAssertEqual(catalog.enabledIDs, ["scroll", "wellbeing", "windows"], "включённое вручную вводные шаги не выключают")
    }

    func testFreshInstallGetsRecommendedPreset() {
        registerAppDefaults()
        let catalog = makeCatalog()
        catalog.migrateIfNeeded(existingInstall: false, persistedKeys: [], freshPreset: ["scroll"])
        XCTAssertEqual(catalog.enabledIDs, ["scroll"], "до выбора в окне первого запуска — только рекомендуемое")
        XCTAssertEqual(catalog.migrateIfNeeded(existingInstall: false, persistedKeys: [], freshPreset: ["windows"]), [])
        XCTAssertEqual(catalog.enabledIDs, ["scroll"], "второй запуск набор не переписывает")
    }

    func testUpdateIgnoresFreshPreset() {
        registerAppDefaults()
        let catalog = makeCatalog()
        let before = enabledBeforeCatalog(catalog)
        catalog.migrateIfNeeded(existingInstall: true, persistedKeys: persisted(), freshPreset: ["scroll"])
        XCTAssertEqual(catalog.enabledIDs, before)
    }

    func testPermissionsAreUniqueAndOrdered() {
        let catalog = FeatureCatalog(features: [
            FeatureDescriptor(id: "a", section: nil, title: "А", summary: "", symbol: "a", category: .capture, keys: ["a"],
                              permissions: [.screenRecording, .accessibility]),
            FeatureDescriptor(id: "b", section: nil, title: "Б", summary: "", symbol: "b", category: .capture, keys: ["b"],
                              permissions: [.accessibility, .microphone]),
        ], defaults: defaults)
        XCTAssertEqual(catalog.permissions(of: ["b", "a"]), [.accessibility, .screenRecording, .microphone])
        XCTAssertEqual(catalog.permissions(of: ["missing"]), [])
        defaults.set(true, forKey: "b")
        XCTAssertEqual(catalog.enabledPermissions, [.accessibility, .microphone])
        XCTAssertEqual(catalog.enabledFeatures(needing: .accessibility).map(\.id), ["b"])
    }

    // MARK: Поиск

    private func text(_ section: SettingsSection) -> String {
        switch section {
        case .smoothScroll: return "Плавная прокрутка колесо мыши"
        case .winKeys: return "Клавиши Windows ctrl копировать"
        case .general: return "Общие запуск"
        case .pc: return "Windows-ПК moonlight запись"
        default: return section.title
        }
    }

    func testSearchShowsEnabledFirstAndOffersDisabled() {
        registerAppDefaults()
        let catalog = makeCatalog()
        let found = FeatureSearch.search("клавиши", catalog: catalog, order: SettingsSection.allCases, sectionText: text)
        XCTAssertEqual(found.sections, [.hotKeys], "общий раздел — да, выключенные «Клавиши Windows» — нет")
        XCTAssertEqual(found.available, ["winKeys"], "а в группе «Можно включить»")
        let wheel = FeatureSearch.search("колесо", catalog: catalog, order: SettingsSection.allCases, sectionText: text)
        XCTAssertEqual(wheel.sections, [.smoothScroll])
        XCTAssertEqual(wheel.available, [])
    }

    func testPersonalFeatureIsOfferedOnlyByName() {
        registerAppDefaults()
        let catalog = makeCatalog()
        let byWord = FeatureSearch.search("запись", catalog: catalog, order: SettingsSection.allCases, sectionText: text)
        XCTAssertFalse(byWord.available.contains("pc"), "личное не всплывает по общему слову")
        let byName = FeatureSearch.search("пк", catalog: catalog, order: SettingsSection.allCases, sectionText: text)
        XCTAssertEqual(byName.available, ["pc"])
    }

    func testSearchIgnoresCaseAndYo() {
        XCTAssertTrue(FeatureSearch.matches("Тёплый экран", query: "теплый ЭКР"))
        XCTAssertFalse(FeatureSearch.matches("Тёплый экран", query: "холодный"))
    }

    // MARK: Модель

    @MainActor
    func testModelReportsTurnedOffAndOn() {
        registerAppDefaults()
        let model = FeatureCatalogModel(catalog: makeCatalog())
        var events: [(Set<String>, Set<String>)] = []
        model.onChange.append { events.append(($0, $1)) }
        model.setOn("scroll", false)
        model.setOn("pc", true)
        XCTAssertEqual(events.map(\.0), [["scroll"], []])
        XCTAssertEqual(events.map(\.1), [[], ["pc", "keys"]], "с ПК включилась и зависящая от него клавиатура")
        XCTAssertFalse(model.isOn("scroll"))
        model.refresh()
        XCTAssertEqual(events.count, 2, "без изменений — без событий")
    }

    // MARK: Меню 🔧 и избранное (этап 3)

    private struct Item: Equatable { let feature: String; let title: String; var primary = true }

    func testMenuHasOnlyEnabledGroupedByCategoryWithFavoritesOnTop() {
        registerAppDefaults()
        let catalog = makeCatalog()
        let items = [Item(feature: "textEditor", title: "Редактор"), Item(feature: "scroll", title: "Прокрутка"),
                     Item(feature: "windows", title: "Поверх всех"), Item(feature: "windows", title: "Окна: память", primary: false),
                     Item(feature: "winKeys", title: "Клавиши"), Item(feature: "pc", title: "Рабочий стол ПК"),
                     Item(feature: "wellbeing", title: "Не засыпать")]
        let plan = FeatureMenu.plan(items, catalog: catalog, favorites: ["windows", "pc", "nope"], feature: \.feature, primary: \.primary)
        XCTAssertEqual(plan.map(\.title), [FeatureMenu.favoritesTitle, "Окна и клавиатура", "Файлы", "Сосредоточение"])
        XCTAssertEqual(plan.map { $0.entries.map(\.title) },
                       [["Поверх всех"], ["Прокрутка", "Окна: память"], ["Редактор"], ["Не засыпать"]],
                       "выключенного (клавиши, ПК) нет; главный пункт избранной — только в избранном")
        XCTAssertTrue(plan[0].isFavorites)
    }

    func testMenuWithoutEnabledFavoritesHasNoFavoritesSection() {
        registerAppDefaults()
        let catalog = makeCatalog()
        let plan = FeatureMenu.plan([Item(feature: "scroll", title: "Прокрутка")], catalog: catalog, favorites: ["pc"],
                                    feature: \.feature, primary: \.primary)
        XCTAssertEqual(plan.map(\.title), ["Окна и клавиатура"])
    }

    func testFavoritesDefaultThenStored() {
        registerAppDefaults()
        let catalog = makeCatalog()
        XCTAssertEqual(catalog.favorites(default: ["scroll"]), ["scroll"])
        catalog.setFavorite("windows", true, default: ["scroll"])
        catalog.setFavorite("scroll", false, default: ["scroll"])
        XCTAssertEqual(catalog.favorites(default: ["scroll"]), ["windows"])
        XCTAssertFalse(catalog.isFavorite("scroll", default: ["scroll"]))
        catalog.setFavorite("windows", false, default: ["scroll"])
        XCTAssertEqual(catalog.favorites(default: ["scroll"]), [], "убрали всё — пусто, а не снова умолчание")
    }

    // MARK: Палитра ⌃⌥⌘K

    func testPaletteRowsAndArrows() {
        registerAppDefaults()
        let catalog = makeCatalog()
        let result = FeatureSearch.search("клавиш", catalog: catalog, order: [.smoothScroll, .winKeys, .pc],
                                          sectionText: { $0 == .winKeys ? "Клавиши Windows" : $0.rawValue })
        let rows = FeaturePalette.rows(result)
        XCTAssertEqual(rows, [.feature("winKeys")], "выключенная — в «Можно включить»")
        XCTAssertEqual(FeaturePalette.move(nil, by: 1, count: 3), 0)
        XCTAssertEqual(FeaturePalette.move(nil, by: -1, count: 3), 2)
        XCTAssertEqual(FeaturePalette.move(2, by: 1, count: 3), 2, "по кругу не ходит")
        XCTAssertEqual(FeaturePalette.move(0, by: -1, count: 3), 0)
        XCTAssertNil(FeaturePalette.move(nil, by: 1, count: 0))
    }

    func testPaletteActivation() {
        XCTAssertEqual(FeaturePalette.activation(.section(.windows), command: false, missing: []), .open(.windows))
        XCTAssertEqual(FeaturePalette.activation(.section(.windows), command: true, missing: []), .open(.windows))
        XCTAssertEqual(FeaturePalette.activation(.feature("shelf"), command: false, missing: []), .enable("shelf"))
        XCTAssertEqual(FeaturePalette.activation(.feature("meetings"), command: false, missing: [.microphone]),
                       .confirmPermissions("meetings"), "нужны разрешения — сначала показать какие")
        XCTAssertEqual(FeaturePalette.activation(.feature("meetings"), command: false, missing: [.microphone], confirmed: true),
                       .enable("meetings"))
        XCTAssertEqual(FeaturePalette.activation(.feature("meetings"), command: true, missing: [.microphone]), .describe("meetings"))
    }

    /// Этап ③: строки-действия («Подключиться к «Мини-ПК»») — по словам запроса, первыми; ↩ — выполнить.
    func testPaletteActionsMatchWordsAndComeFirst() {
        let mini = FeaturePalette.Action(id: "pc.main", title: "Подключиться к «Мини-ПК»", subtitle: "RDP", symbol: "pc",
                                         keywords: ["rdp", "windows app", "Мини-ПК"], keys: ["⌃", "⌥", "⌘", "R"])
        let work = FeaturePalette.Action(id: "pc.2", title: "Подключиться к «Рабочий ПК»", subtitle: "RDP", symbol: "pc",
                                         keywords: ["rdp", "Рабочий ПК"])
        XCTAssertEqual(FeaturePalette.actions([mini, work], query: "RDP"), [mini, work])
        XCTAssertEqual(FeaturePalette.actions([mini, work], query: "подкл мини"), [mini], "каждое слово — начало слова")
        XCTAssertEqual(FeaturePalette.actions([mini, work], query: "раб"), [work])
        XCTAssertEqual(FeaturePalette.actions([mini, work], query: "ини"), [], "середина слова не считается")
        XCTAssertEqual(FeaturePalette.actions([mini, work], query: "  "), [])
        let result = FeatureSearch.Result(sections: [.pc], available: ["winKeys"])
        XCTAssertEqual(FeaturePalette.rows(result, actions: [mini]), [.action(mini), .section(.pc), .feature("winKeys")])
        XCTAssertEqual(FeaturePalette.activation(.action(mini), command: false, missing: []), .run("pc.main"))
        XCTAssertEqual(FeaturePalette.activation(.action(mini), command: true, missing: []), .run("pc.main"))
    }

    /// Палитра: название → описание → остальное; служебные разделы — после функций; в каждой группе отдельно.
    func testPaletteRankingTitleThenSummaryThenKeywordsThenService() {
        registerAppDefaults()
        // Все три включены, «Общие» — служебный; совпадение: прокрутка — в описании, окна — в названии, редактор — в словах.
        let input = FeatureSearch.Result(sections: [.general, .smoothScroll, .textEditor, .windows], available: ["winKeys", "pc"])
        let ranked = FeatureSearch.ranked(input, query: "окна", catalog: makeRankCatalog())
        XCTAssertEqual(ranked.sections, [.windows, .smoothScroll, .textEditor, .general])
        XCTAssertEqual(ranked.available, ["pc", "winKeys"], "выключенные — тоже по порядку совпадения, но в своей группе")
    }

    private func makeRankCatalog() -> FeatureCatalog {
        let list = [
            FeatureDescriptor(id: "scroll", section: .smoothScroll, title: "Плавная прокрутка", summary: "Колесо мыши плавно во все окна",
                              symbol: "computermouse", category: .windowsInput, keys: ["smoothScrollEnabled"]),
            FeatureDescriptor(id: "textEditor", section: .textEditor, title: "Текстовый редактор", summary: "Вкладки и кодировки",
                              symbol: "doc.plaintext", category: .files, keys: ["feature.textEditor"], ownsKey: true, keywords: "окна вкладки"),
            FeatureDescriptor(id: "windows", section: .windows, title: "Окна", summary: "К краю — половина",
                              symbol: "rectangle.split.2x2", category: .windowsInput, keys: ["windowSnapEnabled"]),
            FeatureDescriptor(id: "winKeys", section: .winKeys, title: "Клавиши Windows", summary: "Ctrl+C",
                              symbol: "keyboard", category: .windowsInput, keys: ["winKeysEnabled"], keywords: "окна"),
            FeatureDescriptor(id: "pc", section: .pc, title: "Окна ПК", summary: "Связь с ПК",
                              symbol: "pc", category: .remote, keys: ["feature.pc"], ownsKey: true, personal: true),
        ]
        return FeatureCatalog(features: list, defaults: defaults)
    }
}
