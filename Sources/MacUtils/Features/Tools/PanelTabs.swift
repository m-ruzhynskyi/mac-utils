import Foundation
import MUCore
import MUDesign

/// Какие разделы Mac Utils показываются вкладками в панели 🔧.
enum PanelTabs {
    static let defaultValue = "music,textEditor,uninstaller,monitor,tasks,cleanup,shots"

    /// Разделы, которые могут быть вкладкой: всё, кроме «Общих» (они в шапке панели — ⚙︎), настроек панели и каталога.
    static let candidates: [SettingsSection] = SettingsSection.allCases.filter { ![.general, .panel, .features].contains($0) }

    /// Можно показать вкладкой сейчас: только разделы включённых функций (каталог «Функции»).
    static var available: [SettingsSection] { available(visible: FeatureGlue.isVisible) }

    static func available(visible: (SettingsSection) -> Bool) -> [SettingsSection] { candidates.filter(visible) }

    /// В порядке, который выбрал пользователь; вкладки выключенных функций не показываются (выбор при этом не теряется).
    static func sections(_ value: String) -> [SettingsSection] { sections(value, visible: FeatureGlue.isVisible) }

    static func sections(_ value: String, visible: (SettingsSection) -> Bool) -> [SettingsSection] {
        var seen = Set<SettingsSection>()
        let allowed = available(visible: visible)
        let list = value.split(separator: ",").compactMap { SettingsSection(rawValue: String($0)) }
            .filter { allowed.contains($0) && seen.insert($0).inserted }
        if !list.isEmpty { return list }
        // Все выбранные вкладки выключены: первая доступная (раньше всегда «Программы»).
        return allowed.contains(.uninstaller) ? [.uninstaller] : Array(allowed.prefix(1))
    }

    static func value(_ sections: [SettingsSection]) -> String {
        sections.map(\.rawValue).joined(separator: ",")
    }

    /// Новое значение после правки видимых вкладок: выбранные вкладки выключенных функций остаются в конце,
    /// чтобы вернуться, когда функцию снова включат.
    static func value(_ shown: [SettingsSection], keepingHiddenFrom stored: String, visible: (SettingsSection) -> Bool) -> String {
        let hidden = stored.split(separator: ",").compactMap { SettingsSection(rawValue: String($0)) }
            .filter { candidates.contains($0) && !visible($0) && !shown.contains($0) }
        return value(shown + hidden)
    }

    /// Перенос прежней настройки (скрытые вкладки инструментов) — один раз.
    static func migrate() {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: Pref.toolsPanelTabs) == nil,
           let hidden = defaults.string(forKey: Pref.toolsHiddenTabs), !hidden.isEmpty {
            let hiddenSet = Set(hidden.split(separator: ",").map(String.init))
            let kept = defaultValue.split(separator: ",").map(String.init).filter { !hiddenSet.contains($0) }
            defaults.set(kept.joined(separator: ","), forKey: Pref.toolsPanelTabs)
        }
        // Новая вкладка «Музыка» — один раз добавляем первой.
        if !defaults.bool(forKey: Pref.panelTabsMusicAdded) {
            defaults.set(true, forKey: Pref.panelTabsMusicAdded)
            let current = defaults.string(forKey: Pref.toolsPanelTabs) ?? defaultValue
            if !current.split(separator: ",").contains("music") {
                defaults.set("music," + current, forKey: Pref.toolsPanelTabs)
            }
        }
        // Вкладка «Редактор» — один раз, сразу после «Музыки» (или первой).
        if !defaults.bool(forKey: Pref.panelTabsEditorAdded) {
            defaults.set(true, forKey: Pref.panelTabsEditorAdded)
            var tabs = (defaults.string(forKey: Pref.toolsPanelTabs) ?? defaultValue).split(separator: ",").map(String.init)
            if !tabs.contains("textEditor") {
                tabs.insert("textEditor", at: tabs.firstIndex(of: "music").map { $0 + 1 } ?? 0)
                defaults.set(tabs.joined(separator: ","), forKey: Pref.toolsPanelTabs)
            }
        }
    }
}
