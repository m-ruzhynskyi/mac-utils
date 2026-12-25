import Carbon.HIToolbox
import Foundation
import MUCore
import MUDesign
import MUPCRemote
import MUWindowSnap
import MUTextEditor

/// Сочетание Mac Utils, которое можно переназначить.
/// Функции регистрируют свои сочетания как раньше (`HotKeyCenter.register` со значением по умолчанию),
/// а `HotKeyCenter` подставляет то, что пользователь выбрал в настройках (`HotKeyRegistry.resolve`).
enum HotKeyAction: String, CaseIterable, Identifiable {
    case settings, tools, featureSearch, screenshot, screenshotOCR, dropShelf, annotate, windowPin, fixText, meeting, focus, qr,
         appVolume, layoutFix, textEditor, videoPlayer, remoteConnections, hiddenScreen, hiddenScreenWindow, copilot, copilotAnswer, copilotScreen, copilotPanel,
         pcDesktop, openOnPC, connectPC, shareBar, adminPassword, dockMiniWindow, openFinder, dockWatchArea, dockRemoveArea

    var id: String { rawValue }

    var hotKeyID: UInt32 {
        switch self {
        case .settings: return HotKeyID.settings
        case .tools: return HotKeyID.tools
        case .featureSearch: return HotKeyID.featureSearch
        case .screenshot: return HotKeyID.screenshot
        case .screenshotOCR: return HotKeyID.screenshotOCR
        case .dropShelf: return HotKeyID.dropShelf
        case .annotate: return HotKeyID.annotate
        case .windowPin: return HotKeyID.windowPin
        case .fixText: return HotKeyID.fixText
        case .meeting: return HotKeyID.meeting
        case .focus: return HotKeyID.focus
        case .qr: return HotKeyID.qr
        case .appVolume: return HotKeyID.appVolume
        case .layoutFix: return HotKeyID.layoutFix
        case .textEditor: return HotKeyID.textEditor
        case .videoPlayer: return HotKeyID.videoPlayer
        case .remoteConnections: return HotKeyID.remoteConnections
        case .copilot: return HotKeyID.copilot
        case .copilotAnswer: return HotKeyID.copilotAnswer
        case .copilotScreen: return HotKeyID.copilotScreen
        case .copilotPanel: return HotKeyID.copilotPanel
        case .hiddenScreen: return HotKeyID.hiddenScreen
        case .hiddenScreenWindow: return HotKeyID.hiddenScreenWindow
        case .pcDesktop: return HotKeyID.pcDesktop
        case .openOnPC: return HotKeyID.openOnPC
        case .connectPC: return HotKeyID.connectPC
        case .shareBar: return HotKeyID.shareBar
        case .adminPassword: return HotKeyID.adminPassword
        case .dockMiniWindow: return HotKeyID.dockMiniWindow
        case .openFinder: return HotKeyID.openFinder
        case .dockWatchArea: return HotKeyID.dockWatchArea
        case .dockRemoveArea: return HotKeyID.dockRemoveArea
        }
    }

    var title: String {
        switch self {
        case .settings: return L("Настройки")
        case .tools: return L("Инструменты")
        case .featureSearch: return L("Поиск функций")
        case .screenshot: return L("Снимок экрана")
        case .screenshotOCR: return L("Распознать текст")
        case .dropShelf: return L("Полка")
        case .annotate: return L("Рисовать на экране")
        case .windowPin: return L("Окно поверх всех")
        case .fixText: return L("Исправить текст (ИИ)")
        case .meeting: return L("Запись встречи")
        case .focus: return L("Фокус (размыть фон)")
        case .qr: return L("Мгновенный QR")
        case .appVolume: return L("Громкость приложений")
        case .layoutFix: return L("Исправить раскладку")
        case .textEditor: return L("Текстовый редактор")
        case .videoPlayer: return L("Видеоплеер")
        case .remoteConnections: return L("Удалённые подключения")
        case .copilot: return L("Подсказчик: включить и выключить")
        case .copilotAnswer: return L("Подсказчик: ответить на вопрос")
        case .copilotScreen: return L("Подсказчик: посмотреть экран")
        case .copilotPanel: return L("Подсказчик: показать или спрятать панель")
        case .hiddenScreen: return L("Скрытый экран: включить и выключить")
        case .hiddenScreenWindow: return L("Скрытый экран: показать окно ИИ")
        case .pcDesktop: return L("Рабочий стол ПК")
        case .openOnPC: return L("Открыть выделенную ссылку на ПК")
        case .connectPC: return PCRemoteText.hotKeyTitle
        case .shareBar: return L("Плашка трансляции: скрыть и показать")
        case .adminPassword: return L("Ввести пароль админа")
        case .dockMiniWindow: return L("Окно в Dock: добавить или убрать")
        case .openFinder: return L("Открыть Finder")
        case .dockWatchArea: return L("Выбрать область для слежения")
        case .dockRemoveArea: return L("Убрать область слежения")
        }
    }

    /// Раздел настроек, где включается функция.
    var section: SettingsSection {
        switch self {
        case .settings, .tools, .featureSearch, .openFinder: return .general
        case .screenshot, .screenshotOCR: return .screenshot
        case .dropShelf: return .shelf
        case .annotate: return .annotate
        case .windowPin: return .windows
        case .fixText: return .ai
        case .meeting: return .meetings
        case .focus: return .focus
        case .qr: return .qr
        case .appVolume: return .volume
        case .layoutFix: return .layout
        case .textEditor: return .textEditor
        case .videoPlayer: return .videoPlayer
        case .remoteConnections, .adminPassword: return .remote
        case .copilot, .copilotAnswer, .copilotScreen, .copilotPanel: return .copilot
        case .hiddenScreen, .hiddenScreenWindow: return .hiddenScreen
        case .pcDesktop: return .pc
        case .openOnPC: return .pc
        case .connectPC: return .pc
        case .shareBar: return .share
        case .dockMiniWindow, .dockWatchArea, .dockRemoveArea: return .dock
        }
    }

    /// Прежние, жёстко заданные значения: у пользователей, ничего не менявших, всё остаётся как было.
    var defaultCombo: LayoutHotKey {
        switch self {
        case .settings: return LayoutHotKey(keyCode: kVK_ANSI_Comma, modifiers: cmdKey | optionKey | controlKey)
        case .tools: return LayoutHotKey(keyCode: kVK_ANSI_T, modifiers: cmdKey | optionKey | controlKey)
        case .featureSearch: return LayoutHotKey(keyCode: kVK_ANSI_K, modifiers: cmdKey | optionKey | controlKey)
        case .screenshot: return LayoutHotKey(keyCode: kVK_ANSI_X, modifiers: cmdKey | shiftKey)
        case .screenshotOCR: return LayoutHotKey(keyCode: kVK_ANSI_X, modifiers: cmdKey | shiftKey | optionKey)
        case .dropShelf: return LayoutHotKey(keyCode: kVK_ANSI_D, modifiers: controlKey | optionKey)
        case .annotate: return LayoutHotKey(keyCode: kVK_ANSI_A, modifiers: controlKey | optionKey)
        case .windowPin: return LayoutHotKey(keyCode: kVK_ANSI_P, modifiers: controlKey | optionKey)
        case .fixText: return LayoutHotKey(keyCode: kVK_ANSI_E, modifiers: controlKey | optionKey)
        case .meeting: return LayoutHotKey(keyCode: kVK_ANSI_M, modifiers: controlKey | optionKey)
        case .focus: return LayoutHotKey(keyCode: kVK_ANSI_F, modifiers: controlKey | optionKey)
        case .qr: return LayoutHotKey(keyCode: kVK_ANSI_Q, modifiers: controlKey | optionKey)
        case .appVolume: return .controlOptionV
        case .layoutFix: return .commandBracket
        case .textEditor: return LayoutHotKey(keyCode: kVK_ANSI_E, modifiers: cmdKey | optionKey | controlKey)
        // ⌃⌥⌘P свободна: ⌃⌥P — «Окно поверх всех», это другое сочетание.
        case .videoPlayer: return LayoutHotKey(keyCode: kVK_ANSI_P, modifiers: cmdKey | optionKey | controlKey)
        // ⌃⌥⌘A: ⌥⌘A занята в Finder («Снять выделение»); ⌃⌥A — рисование, раскладка окон берёт два модификатора.
        // Регистрируется, только когда выбран файл подключений (`RemoteConnectionsCenter.syncHotKey`).
        case .remoteConnections: return LayoutHotKey(keyCode: kVK_ANSI_A, modifiers: cmdKey | optionKey | controlKey)
        case .copilot: return LayoutHotKey(keyCode: kVK_ANSI_M, modifiers: optionKey | shiftKey)
        case .copilotAnswer: return LayoutHotKey(keyCode: kVK_ANSI_A, modifiers: optionKey | shiftKey)
        case .copilotScreen: return LayoutHotKey(keyCode: kVK_ANSI_S, modifiers: optionKey | shiftKey)
        case .copilotPanel: return LayoutHotKey(keyCode: kVK_ANSI_P, modifiers: optionKey | shiftKey)
        case .hiddenScreen: return LayoutHotKey(keyCode: kVK_ANSI_H, modifiers: optionKey | shiftKey)
        case .hiddenScreenWindow: return LayoutHotKey(keyCode: kVK_Space, modifiers: optionKey)
        // В ТЗ ⌃⌥P, но это «Окно поверх всех» (windowPin); ⌃⌥⌘W свободна. Регистрируется, только когда адрес ПК известен.
        case .pcDesktop: return LayoutHotKey(keyCode: kVK_ANSI_W, modifiers: cmdKey | optionKey | controlKey)
        // В ТЗ ⌥⌘O, но это «Открыть в новом окне…» плеера Mac Utils (PlayerShortcuts); ⌃⌥⌘O свободна.
        case .openOnPC: return LayoutHotKey(keyCode: kVK_ANSI_O, modifiers: cmdKey | optionKey | controlKey)
        // ⌃⌥⌘R свободна (⌃⌥⌘K — «Поиск функций»). Регистрируется, только когда у ПК есть адрес (`PCRemoteCenter`).
        case .connectPC: return LayoutHotKey(keyCode: kVK_ANSI_R, modifiers: cmdKey | optionKey | controlKey)
        // Регистрируется, только пока идёт трансляция.
        case .shareBar: return LayoutHotKey(keyCode: kVK_ANSI_B, modifiers: controlKey | optionKey)
        // ⌃⌥⌘U свободна (⌃⌥U — раскладка окон, это другое сочетание). Регистрируется, только когда выбран файл подключений.
        case .adminPassword: return LayoutHotKey(keyCode: kVK_ANSI_U, modifiers: cmdKey | optionKey | controlKey)
        // ⌃⌥⌘D свободна: ⌃⌥D — «Полка», ⌥⌘D — системный Dock. Регистрируется, только пока Dock включён (`DockGlue`).
        case .dockMiniWindow: return LayoutHotKey(keyCode: kVK_ANSI_D, modifiers: cmdKey | optionKey | controlKey)
        // Как Win+E. Перекрывает ⌘E программ — об этом сказано у переключателя (`HotKeysPage`).
        case .openFinder: return LayoutHotKey(keyCode: kVK_ANSI_E, modifiers: cmdKey)
        // ⌃⌥⌘W занята: «Рабочий стол ПК». ⌃⌥⌘S свободна; ⌥⇧S — «Подсказчик», это другое сочетание.
        case .dockWatchArea: return LayoutHotKey(keyCode: kVK_ANSI_S, modifiers: cmdKey | optionKey | controlKey)
        // ⌃⌥⌘X свободна: ⇧⌘X и ⌥⇧⌘X — снимок экрана, это другие сочетания.
        case .dockRemoveArea: return LayoutHotKey(keyCode: kVK_ANSI_X, modifiers: cmdKey | optionKey | controlKey)
        }
    }

    /// Раскладка и Громкость хранили своё сочетание и раньше: реестр читает и пишет те же ключи,
    /// сами функции регистрируют уже выбранное — сохранённые настройки не теряются и не дублируются.
    var legacyKeys: (code: String, modifiers: String)? {
        switch self {
        case .layoutFix: return (Pref.layoutFixKeyCode, Pref.layoutFixModifiers)
        case .appVolume: return (Pref.appVolumeKeyCode, Pref.appVolumeModifiers)
        default: return nil
        }
    }

    static func action(forHotKeyID id: UInt32) -> HotKeyAction? {
        allCases.first { $0.hotKeyID == id }
    }
}

enum HotKeyRegistry {
    /// `{ "<action>": [keyCode, modifiers] }` — только изменённые пользователем сочетания.
    static let overridesKey = "hotKeyOverrides"

    /// Подходит ли сочетание для глобальной клавиши: обычная клавиша и хотя бы один из ⌘ ⌥ ⌃, без лишних битов.
    static func isValid(_ combo: LayoutHotKey) -> Bool {
        let allowed = cmdKey | optionKey | controlKey | shiftKey
        return (0...127).contains(combo.keyCode)
            && combo.modifiers & ~allowed == 0
            && combo.modifiers & (cmdKey | optionKey | controlKey) != 0
    }

    /// Сочетание, выбранное в настройках (или по умолчанию). Негодные сохранённые значения игнорируются.
    static func combo(for action: HotKeyAction, defaults: UserDefaults = .standard) -> LayoutHotKey {
        if let keys = action.legacyKeys {
            guard defaults.object(forKey: keys.code) != nil else { return action.defaultCombo }
            let saved = LayoutHotKey(keyCode: defaults.integer(forKey: keys.code), modifiers: defaults.integer(forKey: keys.modifiers))
            return isValid(saved) ? saved : action.defaultCombo
        }
        return override(for: action, defaults: defaults) ?? action.defaultCombo
    }

    /// «Поиск функций» появился позже остальных: если человек уже отдал ⌃⌥⌘K своему действию Mac Utils, палитра
    /// уступает (не регистрируется), пока ей не выберут другое сочетание. Его клавиша после обновления работает как раньше.
    static func featureSearchOwner(defaults: UserDefaults = .standard) -> HotKeyAction? {
        yieldsTo(.featureSearch, defaults: defaults)
    }

    /// Кому уступает действие, появившееся позже остальных («Поиск функций», «Открыть Finder»): его сочетание по умолчанию
    /// человек уже отдал другому действию. Выбрал своё — уступать некому.
    /// `allowed` — включена ли функция другого действия: выключенная своё сочетание не занимает.
    static func yieldsTo(_ action: HotKeyAction, defaults: UserDefaults = .standard,
                         allowed: (HotKeyAction) -> Bool = { _ in true }) -> HotKeyAction? {
        guard override(for: action, defaults: defaults) == nil else { return nil }
        let wanted = action.defaultCombo
        return HotKeyAction.allCases.first {
            $0 != action && allowed($0) && isSwitchedOn($0, defaults: defaults) && combo(for: $0, defaults: defaults) == wanted
        }
    }

    /// У «Открыть Finder» свой переключатель на странице «Горячие клавиши»: выключено — сочетание свободно для других.
    static func isSwitchedOn(_ action: HotKeyAction, defaults: UserDefaults = .standard) -> Bool {
        action != .openFinder || defaults.object(forKey: Pref.finderHotKey) as? Bool ?? true
    }

    static func override(for action: HotKeyAction, defaults: UserDefaults = .standard) -> LayoutHotKey? {
        guard let pair = (defaults.dictionary(forKey: overridesKey)?[action.rawValue] as? [Int]), pair.count == 2 else { return nil }
        let combo = LayoutHotKey(keyCode: pair[0], modifiers: pair[1])
        return isValid(combo) ? combo : nil
    }

    static func isCustomized(_ action: HotKeyAction, defaults: UserDefaults = .standard) -> Bool {
        combo(for: action, defaults: defaults) != action.defaultCombo
    }

    /// Сохранить выбор. Значение по умолчанию не хранится (чтобы будущая смена умолчания дошла до пользователя).
    static func setCombo(_ combo: LayoutHotKey, for action: HotKeyAction, defaults: UserDefaults = .standard) {
        guard isValid(combo) else { return }
        if let keys = action.legacyKeys {
            defaults.set(combo.keyCode, forKey: keys.code)
            defaults.set(combo.modifiers, forKey: keys.modifiers)
            return
        }
        var all = defaults.dictionary(forKey: overridesKey) ?? [:]
        if combo == action.defaultCombo { all[action.rawValue] = nil } else { all[action.rawValue] = [combo.keyCode, combo.modifiers] }
        if all.isEmpty { defaults.removeObject(forKey: overridesKey) } else { defaults.set(all, forKey: overridesKey) }
    }

    static func reset(_ action: HotKeyAction, defaults: UserDefaults = .standard) {
        setCombo(action.defaultCombo, for: action, defaults: defaults)
    }

    /// Что на самом деле регистрировать, когда функция просит `requested` под идентификатором `id`.
    /// Раскладка и Громкость уже передают выбранное (свои ключи настроек); остальным подставляется замена из настроек.
    static func resolve(id: UInt32, requested: LayoutHotKey, defaults: UserDefaults = .standard) -> LayoutHotKey {
        guard let action = HotKeyAction.action(forHotKeyID: id), action.legacyKeys == nil else { return requested }
        return override(for: action, defaults: defaults) ?? requested
    }

    // MARK: - Все сочетания

    /// Кто занимает сочетание: функция с переназначаемым сочетанием или клавиша раскладки окон.
    struct Entry: Equatable {
        enum Owner: Equatable {
            case action(HotKeyAction)
            case windowSnap(String)
        }
        let owner: Owner
        let combo: LayoutHotKey

        var title: String {
            switch owner {
            case .action(let action): return action.title
            case .windowSnap(let title): return L("Окна: %@", title.lowercased())
            }
        }
    }

    /// Все сочетания Mac Utils. Клавиши раскладки окон — только если она включена (её модификатор выбирается в «Окнах»).
    @MainActor
    static func entries(defaults: UserDefaults = .standard, windowSnap: WindowSnapModifier? = nil,
                        allowed: (HotKeyAction) -> Bool = { _ in true }) -> [Entry] {
        // Уступившее действие сочетания не занимает: иначе у того, кому уступили, было бы ложное «Совпадает».
        let yielded = [HotKeyAction.openFinder].filter { yieldsTo($0, defaults: defaults, allowed: allowed) != nil }
            + (featureSearchOwner(defaults: defaults) == nil ? [] : [.featureSearch])
        var list = HotKeyAction.allCases.filter { isSwitchedOn($0, defaults: defaults) && !yielded.contains($0) }.map { Entry(owner: .action($0), combo: combo(for: $0, defaults: defaults)) }
        if let modifier = windowSnap {
            list += WindowTiler.bindings.map {
                Entry(owner: .windowSnap($0.title), combo: LayoutHotKey(keyCode: $0.keyCode, modifiers: modifier.carbon))
            }
        }
        return list
    }
}

/// Пересечения сочетаний: между собой и со стандартными сочетаниями macOS.
enum HotKeyConflicts {
    /// Другие сочетания Mac Utils с тем же `combo` (кроме самого `owner`).
    static func duplicates(of combo: LayoutHotKey, excluding owner: HotKeyRegistry.Entry.Owner,
                           in entries: [HotKeyRegistry.Entry]) -> [HotKeyRegistry.Entry] {
        entries.filter { $0.owner != owner && $0.combo == combo }
    }

    /// Все группы совпадающих сочетаний (по две и больше записей).
    static func allDuplicates(in entries: [HotKeyRegistry.Entry]) -> [[HotKeyRegistry.Entry]] {
        var groups: [[HotKeyRegistry.Entry]] = []
        for entry in entries where !groups.contains(where: { $0.first?.combo == entry.combo }) {
            let same = entries.filter { $0.combo == entry.combo }
            if same.count > 1 { groups.append(same) }
        }
        return groups
    }

    /// Стандартное сочетание macOS или программ, которое перекроется, пока сочетание Mac Utils работает.
    static func system(_ combo: LayoutHotKey) -> String? {
        let m = combo.modifiers, k = combo.keyCode
        let cmd = cmdKey, opt = optionKey, ctrl = controlKey, shift = shiftKey
        let known: [(Int, Int, String)] = [
            (cmd, kVK_Space, "Spotlight"),
            (cmd | opt, kVK_Space, L("поиск в Finder")),
            (ctrl, kVK_Space, L("предыдущий источник ввода")),
            (ctrl | opt, kVK_Space, L("следующий источник ввода")),
            (ctrl | cmd, kVK_Space, L("эмодзи и символы")),
            (cmd, kVK_Tab, L("переключение программ")),
            (cmd | shift, kVK_Tab, L("переключение программ")),
            (cmd, kVK_ANSI_Grave, L("переключение окон программы")),
            (cmd | shift, kVK_ANSI_3, L("снимок экрана macOS")),
            (cmd | shift, kVK_ANSI_4, L("снимок экрана macOS")),
            (cmd | shift, kVK_ANSI_5, L("снимок экрана macOS")),
            (cmd | shift | ctrl, kVK_ANSI_3, L("снимок экрана macOS")),
            (cmd | shift | ctrl, kVK_ANSI_4, L("снимок экрана macOS")),
            (cmd | opt, kVK_Escape, L("принудительное завершение")),
            (ctrl | cmd, kVK_ANSI_Q, L("блокировка экрана")),
            (ctrl | cmd, kVK_ANSI_F, L("полноэкранный режим")),
            (cmd | opt, kVK_ANSI_D, L("показать или скрыть Dock")),
            (cmd | opt, kVK_ANSI_H, L("скрыть остальные")),
            (cmd | shift, kVK_ANSI_Slash, L("справка")),
            (cmd | shift, kVK_ANSI_Q, L("выход из системы")),
            (ctrl, kVK_UpArrow, "Mission Control"),
            (ctrl, kVK_DownArrow, L("окна программы (App Exposé)")),
            (ctrl, kVK_LeftArrow, L("переход между рабочими столами")),
            (ctrl, kVK_RightArrow, L("переход между рабочими столами")),
            (cmd, kVK_ANSI_RightBracket, L("«Вперёд» в Safari и Finder, сдвиг вправо в редакторах кода")),
            (cmd, kVK_ANSI_E, L("поиск выделенного и экспорт в программах, «Извлечь» в Finder")),
            (cmd, kVK_ANSI_LeftBracket, L("«Назад» в Safari и Finder")),
        ]
        if let hit = known.first(where: { $0.0 == m && $0.1 == k }) { return hit.2 }
        // ⌘ + клавиша без других модификаторов — стандартные команды программ (⌘C, ⌘P, ⌘Q…).
        if m == cmd, k != kVK_Space { return L("стандартная команда программ (%@)", combo.title) }
        return nil
    }
}
