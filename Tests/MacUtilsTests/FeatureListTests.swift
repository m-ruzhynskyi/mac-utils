import XCTest
@testable import MacUtils
@testable import MUCore
@testable import MUDesign
@testable import MUFeatureCatalog

/// Каталог «Функции» в приложении: полнота списка, сочетания, вкладки панели, перенос настроек на настоящем списке.
@MainActor
final class FeatureListTests: XCTestCase {
    private let core: Set<SettingsSection> = [.general, .features, .hotKeys, .exclusions, .panel]

    func testEverySectionExceptCoreHasExactlyOneFeature() {
        for section in SettingsSection.allCases {
            let owners = FeatureList.all.filter { $0.section == section }
            if core.contains(section) {
                XCTAssertTrue(owners.isEmpty, "\(section) — общий раздел, выключать нельзя")
            } else {
                XCTAssertEqual(owners.count, 1, "у раздела \(section) должна быть одна функция")
                XCTAssertEqual(owners.first?.category, section.group, "категория функции = группа её раздела")
            }
        }
    }

    func testEveryHotKeyBelongsToItsSectionFeature() {
        for action in HotKeyAction.allCases {
            let owners = FeatureList.all.filter { $0.hotKeyIDs.contains(action.hotKeyID) }
            if action.section == .general {
                XCTAssertTrue(owners.isEmpty, "\(action) — сочетание приложения, не функции")
            } else {
                XCTAssertEqual(owners.count, 1, "у сочетания \(action) должна быть одна функция")
                XCTAssertEqual(owners.first?.settingsSection, action.section, "\(action)")
            }
        }
    }

    /// Выключатель — тот же ключ, что у функции (`Pref.*Enabled`); свои ключи — только `feature.<id>`.
    func testSwitchKeysAreExistingPrefsOrOwnKeys() {
        Pref.register()
        let registered = UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)
        for feature in FeatureList.all {
            if feature.ownsKey {
                XCTAssertEqual(feature.keys, [FeatureDescriptor.ownKey(feature.id)])
            } else {
                for key in feature.keys {
                    XCTAssertTrue(key.hasSuffix("Enabled"), "\(feature.id): \(key) — не выключатель функции")
                    XCTAssertNotNil(registered[key], "\(feature.id): у \(key) нет умолчания в Pref.register")
                }
            }
        }
        XCTAssertEqual(FeatureGlue.catalog.feature("moonlightKeys")?.keys, [Pref.moonlightKeys])
        XCTAssertEqual(FeatureGlue.catalog.feature("windows")?.keys, [Pref.windowSnap, Pref.windowPin, Pref.windowMemory])
    }

    func testPersonalFeaturesAreOffOnFreshInstallOnly() {
        let personal = FeatureList.all.filter(\.personal).map(\.id)
        XCTAssertEqual(Set(personal), ["pc", "moonlightKeys", "remote", "hiddenScreen", "copilot", "homeLight"])
        for feature in FeatureList.all where feature.personal {
            XCTAssertFalse(feature.freshDefault, feature.id)
        }
        XCTAssertEqual(FeatureGlue.catalog.feature("moonlightKeys")?.requires, ["pc"])
    }

    /// Замороженные умолчания переноса: есть у каждого прежнего ключа каталога. В этой версии они совпадают с
    /// `Pref.register`; если `Pref.register` потом изменится — менять этот тест, а не `legacyDefaults`.
    func testLegacyDefaultsCoverEveryLegacyKey() {
        Pref.register()
        let registered = UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)
        let keys = FeatureList.all.filter { !$0.ownsKey }.flatMap(\.keys)
        XCTAssertEqual(Set(FeatureList.legacyDefaults.keys), Set(keys))
        for key in keys { XCTAssertEqual(FeatureList.legacyDefaults[key], registered[key] as? Bool, key) }
    }

    // MARK: Перенос на настоящем списке

    private func withSuite(_ body: (UserDefaults, String) throws -> Void) rethrows {
        let name = "FeatureListTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        Pref.register()
        defaults.register(defaults: UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain))
        try body(defaults, name)
    }

    /// «После обновления набор включённого не изменился»: всё, что было на виду, включено; ничего не пропало,
    /// и будущая смена умолчаний (чистая установка — минимум) этого не изменит.
    func testUpdateKeepsEverythingThatWasThere() {
        withSuite { defaults, name in
            // Был пользователь: что-то выключил, что-то включил, ПК связан, Moonlight-клавиатура по умолчанию включена.
            defaults.set(true, forKey: Pref.didShowWelcome)
            defaults.set(false, forKey: Pref.smoothScroll)
            defaults.set(true, forKey: Pref.winKeys)
            defaults.set(false, forKey: Pref.windowSnap)
            let catalog = FeatureCatalog(features: FeatureList.all, defaults: defaults)
            catalog.registerDefaults()
            let before = Set(FeatureList.all.filter { $0.ownsKey || $0.keys.contains { defaults.bool(forKey: $0) } }.map(\.id))
            let persisted = Set(defaults.persistentDomain(forName: name).map { Array($0.keys) } ?? [])

            // Та же версия меняет умолчания (наборы): перенос всё равно берёт прежние.
            var minimal: [String: Any] = [:]
            for feature in FeatureList.all { for key in feature.keys { minimal[key] = false } }
            defaults.register(defaults: minimal)

            XCTAssertTrue(FeatureGlue.existingInstall(defaults))
            catalog.migrateIfNeeded(existingInstall: true, persistedKeys: persisted, legacyDefaults: FeatureList.legacyDefaults)

            XCTAssertEqual(catalog.enabledIDs, before)
            for id in ["pc", "moonlightKeys", "remote", "hiddenScreen", "copilot", "homeLight", "winter", "gaze", "textEditor"] {
                XCTAssertTrue(catalog.isOn(id), "\(id) был на виду — остаётся включённым")
            }
            XCTAssertTrue(catalog.isOn("windows"), "раскладка выключена, но «поверх всех» и память окон работали")
            XCTAssertFalse(catalog.isOn("smoothScroll"), "выключенное пользователем остаётся выключенным")
            XCTAssertTrue(catalog.isOn("winKeys"))

            defaults.register(defaults: minimal.mapValues { _ in true })
            XCTAssertEqual(catalog.enabledIDs, before, "и следующие умолчания не задевают обновившихся")
        }
    }

    func testFreshInstallHidesPersonalFeatures() {
        withSuite { defaults, _ in
            let catalog = FeatureCatalog(features: FeatureList.all, defaults: defaults)
            catalog.registerDefaults()
            XCTAssertFalse(FeatureGlue.existingInstall(defaults))
            XCTAssertEqual(catalog.migrateIfNeeded(existingInstall: false, persistedKeys: []), [Pref.dock, Pref.moonlightKeys])
            XCTAssertFalse(defaults.bool(forKey: Pref.moonlightKeys), "перехват клавиш Moonlight на чистой установке выключен")
            XCTAssertFalse(catalog.isOn("moonlightKeys"))
            for id in ["pc", "remote", "hiddenScreen", "copilot", "homeLight", "winter", "gaze"] {
                XCTAssertFalse(catalog.isOn(id), id)
                XCTAssertFalse(catalog.isVisible(catalog.feature(id)!.section!), id)
            }
            XCTAssertTrue(catalog.isOn("screenshot"))
            XCTAssertFalse(catalog.allowsHotKey(HotKeyAction.hiddenScreen.hotKeyID), "сочетание выключенного не занимается")
            XCTAssertFalse(catalog.allowsHotKey(HotKeyAction.copilot.hotKeyID))
            XCTAssertTrue(catalog.allowsHotKey(HotKeyAction.settings.hotKeyID))
        }
    }

    // MARK: Вкладки панели

    func testPanelTabsOfDisabledFeaturesAreHiddenButKept() {
        let visible: (SettingsSection) -> Bool = { $0 != .music && $0 != .tasks }
        let stored = "music,textEditor,uninstaller,tasks,shots"
        XCTAssertEqual(PanelTabs.sections(stored, visible: visible), [.textEditor, .uninstaller, .shots])
        XCTAssertFalse(PanelTabs.available(visible: visible).contains(.music))
        XCTAssertFalse(PanelTabs.available(visible: { _ in true }).contains(.features), "каталог — не вкладка")
        // Пользователь убрал «Редактор» из видимых вкладок: скрытые «Музыка» и «Задачи» сохраняются.
        let saved = PanelTabs.value([.uninstaller, .shots], keepingHiddenFrom: stored, visible: visible)
        XCTAssertEqual(saved, "uninstaller,shots,music,tasks")
        XCTAssertEqual(PanelTabs.sections(saved, visible: { _ in true }), [.uninstaller, .shots, .music, .tasks])
    }

    func testPanelTabsFallBackToFirstAvailable() {
        XCTAssertEqual(PanelTabs.sections("music", visible: { $0 != .music }), [.uninstaller])
        XCTAssertEqual(PanelTabs.sections("music", visible: { $0 == .hotKeys || $0 == .exclusions }), [.hotKeys])
    }

    // MARK: Поиск

    func testSidebarSearchOffersDisabledFeatureSeparately() {
        withSuite { defaults, _ in
            let catalog = FeatureCatalog(features: FeatureList.all, defaults: defaults)
            catalog.registerDefaults()
            defaults.set(false, forKey: Pref.winKeys)
            let found = SettingsSearch.results("ctrl", catalog: catalog)
            XCTAssertFalse(found.sections.contains(.winKeys))
            XCTAssertTrue(found.available.contains("winKeys"))
            let moon = SettingsSearch.results("moonlight", catalog: catalog)
            XCTAssertTrue(moon.available.contains("pc"), "личное — по названию и своим словам")
            let groups = SettingsSearch.visibleGroups(visible: catalog.isVisible, selection: .winKeys)
            XCTAssertTrue(groups.flatMap(\.1).contains(.winKeys), "выбранный раздел не пропадает из-под курсора")
            XCTAssertFalse(SettingsSearch.visibleGroups(visible: catalog.isVisible, selection: .general).flatMap(\.1).contains(.winKeys))
            XCTAssertFalse(groups.contains { $0.0 == .special }, "пустая группа не показывается")
        }
    }
}
