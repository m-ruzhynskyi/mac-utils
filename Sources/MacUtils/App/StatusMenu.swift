import AppKit
import Carbon.HIToolbox
import MUCore
import MUDesign
import MUFeatureCatalog
import MUHiddenScreen
import MUWellbeing

/// Меню значка 🔧 (правая кнопка): только включённые функции, вверху «★ Избранное», ниже — по категориям каталога;
/// внизу — панель, «Поиск функций…», «Больше функций…», «Параметры…». Правила — `FeatureMenu` (MUFeatureCatalog).
@MainActor
enum StatusMenu {
    /// Пункт меню функции. `primary` — главный пункт: он попадает в «★ Избранное», если функция там.
    struct Entry {
        let feature: String
        var primary = true
        let make: @MainActor () -> [NSMenuItem]
    }

    /// Избранное, пока человек ничего не отмечал.
    static let defaultFavorites = ["screenshot", "shelf"]

    static var favorites: [String] { FeatureGlue.catalog.favorites(default: defaultFavorites) }

    /// Функции, у которых есть пункт в меню (звёздочка «В избранное» — только у них).
    static var featuresInMenu: Set<String> { Set(entries.filter(\.primary).map(\.feature)) }

    static func isFavorite(_ id: String) -> Bool { FeatureGlue.catalog.isFavorite(id, default: defaultFavorites) }

    static func setFavorite(_ id: String, _ on: Bool) { FeatureGlue.catalog.setFavorite(id, on, default: defaultFavorites) }

    static var entries: [Entry] {
        [
            Entry(feature: "screenshot") { [action(L("Снимок экрана"), "camera.viewfinder", .screenshot, key: .screenshot)] },
            Entry(feature: "screenshot", primary: false) { [action(L("Распознать текст"), "text.viewfinder", .recognizeText, key: .screenshotOCR)] },
            Entry(feature: "qr") { [action(L("Мгновенный QR"), "qrcode.viewfinder", .qr, key: .qr)] },
            Entry(feature: "windows") { [action(L("Окно поверх всех"), "pin", .pinWindow, key: .windowPin)] },
            Entry(feature: "shelf") { [action(L("Полка"), "tray", .shelf, key: .dropShelf)] },
            Entry(feature: "downloads") { [action(L("Разобрать загрузки"), "arrow.down.doc", .sortDownloads)] },
            Entry(feature: "textEditor") { [action(L("Текстовый редактор"), "doc.plaintext", .editor(path: nil), key: .textEditor)] },
            Entry(feature: "volume") { [action(L("Громкость программ"), "speaker.wave.2", .appVolume, key: .appVolume)] },
            Entry(feature: "videoPlayer") { [action(L("Видеоплеер"), "play.rectangle", .player, key: .videoPlayer)] },
            Entry(feature: "meetings") {
                [action(AppAction.recordingNow() ? L("Остановить запись встречи") : L("Записать встречу"), "mic", .meeting(.toggle), key: .meeting)]
            },
            Entry(feature: "annotate") { [action(L("Рисовать на экране"), "pencil.tip", .annotate, key: .annotate)] },
            Entry(feature: "share") {
                [action(AppAction.sharingNow() ? L("Остановить трансляцию") : L("Начать трансляцию"), "dot.radiowaves.left.and.right",
                        .shareToggle(screen: false))]
            },
            Entry(feature: "wellbeing") { [keepAwake()] },
            Entry(feature: "focus") { [action(L("Фокус"), "scope", .focus, key: .focus)] },
            Entry(feature: "remote") { [action(L("Удалённые подключения"), "network", .remoteConnections, key: .remoteConnections)] },
            Entry(feature: "remote", primary: false) {
                RemoteConnectionsCenter.hasFile() ? [action(L("Ввести пароль админа"), "key", .adminPassword, key: .adminPassword)] : []
            },
            Entry(feature: "pc") { [action(L("Рабочий стол ПК"), "pc", .pcDesktop, key: .pcDesktop)] },
            Entry(feature: "hiddenScreen") { trimmed(HiddenScreenGlue.shared.menuItems()) },
            Entry(feature: "copilot") { [copilot()] },
            Entry(feature: "winter") { [winter()] },
        ]
    }

    /// Меню целиком (показывает `AppStatusItem`; тесты смотрят пункты).
    static func build() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let plan = FeatureMenu.plan(entries, catalog: FeatureGlue.catalog, favorites: favorites,
                                    feature: \.feature, primary: \.primary)
        for section in plan {
            let items = section.entries.flatMap { $0.make() }
            guard !items.isEmpty else { continue }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: section.title))
            items.forEach(menu.addItem)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(action(L("Открыть панель"), "wrench.and.screwdriver", .tools, key: .tools) { AppStatusItem.shared.openPanelOrWindow() })
        menu.addItem(action(L("Поиск функций…"), "magnifyingglass", .featureSearch,
                            key: HotKeyRegistry.featureSearchOwner() == nil ? .featureSearch : nil))
        menu.addItem(item(L("Больше функций…"), "plus.circle") { FeaturesPage.openWithSearch() })
        menu.addItem(action(L("Параметры…"), "gearshape", .settings, key: .settings))
        return menu
    }

    // MARK: Пункты

    /// Пункт действия: то же исполнение, что у сочетаний и ссылок (`AppAction.run`). Подпись сочетания — если оно есть.
    static func action(_ title: String, _ symbol: String, _ action: AppAction, key: HotKeyAction? = nil,
                       perform: (@MainActor () -> Void)? = nil) -> NSMenuItem {
        let menuItem = item(title, symbol, perform: perform ?? { action.run() })
        if let key, let shortcut = keyEquivalent(HotKeyRegistry.combo(for: key)) {
            menuItem.keyEquivalent = shortcut.character
            menuItem.keyEquivalentModifierMask = shortcut.mask
        }
        return menuItem
    }

    /// Подпись сочетания в меню — по коду клавиши (латиница), а не по названию: у ⌃⌥P название «⌃⌥P (З)», у ⌃⌥⌘, — запятая.
    static func keyEquivalent(_ combo: LayoutHotKey) -> (character: String, mask: NSEvent.ModifierFlags)? {
        let keys: [Int: String] = [0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v", 11: "b",
                                   12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4",
                                   22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "o",
                                   32: "u", 33: "[", 34: "i", 35: "p", 37: "l", 38: "j", 39: "'", 40: "k", 41: ";", 42: "\\",
                                   43: ",", 44: "/", 45: "n", 46: "m", 47: ".", 49: " ", 50: "`"]
        guard let character = keys[combo.keyCode] else { return nil }
        var mask: NSEvent.ModifierFlags = []
        if combo.modifiers & cmdKey != 0 { mask.insert(.command) }
        if combo.modifiers & shiftKey != 0 { mask.insert(.shift) }
        if combo.modifiers & optionKey != 0 { mask.insert(.option) }
        if combo.modifiers & controlKey != 0 { mask.insert(.control) }
        return (character, mask)
    }

    static func item(_ title: String, _ symbol: String, perform: @escaping @MainActor () -> Void) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: #selector(Target.perform(_:)), keyEquivalent: "")
        menuItem.target = Target.shared
        menuItem.representedObject = Target.Box(perform)
        menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return menuItem
    }

    /// «Не засыпать ›»: сроки и «Выключить»; в заголовке — сколько осталось.
    private static func keepAwake() -> NSMenuItem {
        let keepAwake = KeepAwake.shared
        let title = keepAwake.isActive ? L("Не засыпать: %@", keepAwake.statusText()) : L("Не засыпать")
        let root = item(title, "cup.and.saucer") {}
        root.action = nil
        let submenu = NSMenu()
        for duration in KeepAwakeDuration.allCases {
            let entry = item(duration.title, "") {
                UserDefaults.standard.set(duration.rawValue, forKey: Pref.keepAwakeDuration)
                KeepAwake.shared.start(duration)
            }
            entry.image = nil
            if keepAwake.isActive, keepAwake.currentDuration == duration { entry.state = .on }
            submenu.addItem(entry)
        }
        if keepAwake.isActive {
            submenu.addItem(.separator())
            let off = item(L("Выключить"), "") { KeepAwake.shared.stop() }
            off.image = nil
            submenu.addItem(off)
        }
        root.submenu = submenu
        return root
    }

    private static func copilot() -> NSMenuItem {
        let menuItem = action(L("Подсказчик на встрече"), "bubble.left.and.text.bubble.right", .copilotToggle, key: .copilot) {
            CopilotGlue.shared.toggle()
        }
        menuItem.state = CopilotGlue.shared.session.isOn ? .on : .off
        return menuItem
    }

    private static func winter() -> NSMenuItem {
        let menuItem = WinterGlue.shared.menuItem()
        menuItem.image = NSImage(systemSymbolName: "snowflake", accessibilityDescription: nil)
        return menuItem
    }

    /// Пункты «Скрытого экрана» без разделителей по краям (раздел и так отделён).
    private static func trimmed(_ items: [NSMenuItem]) -> [NSMenuItem] {
        var items = items
        while items.first?.isSeparatorItem == true { items.removeFirst() }
        while items.last?.isSeparatorItem == true { items.removeLast() }
        return items
    }

    /// Цель пунктов меню: замыкание лежит в `representedObject`.
    final class Target: NSObject {
        static let shared = Target()

        final class Box: NSObject {
            let perform: @MainActor () -> Void
            init(_ perform: @escaping @MainActor () -> Void) { self.perform = perform }
        }

        @objc func perform(_ sender: NSMenuItem) {
            MainActor.assumeIsolated { (sender.representedObject as? Box)?.perform() }
        }
    }
}
