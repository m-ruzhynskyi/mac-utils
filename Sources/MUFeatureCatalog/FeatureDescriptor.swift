import Foundation
import MUDesign

/// Перевод названий и описаний функций и наборов. Их ключи — русский текст из приложения (`LK("…")` в FeatureList),
/// переводит приложение при показе (`FeatureText.localize = LT`), поэтому язык меняется на лету. По умолчанию — сам
/// ключ (тесты, модуль без приложения).
package enum FeatureText {
    package nonisolated(unsafe) static var localize: (String) -> String = { $0 }
}

/// Разрешение macOS, которое функция попросит, когда её включат.
package enum FeaturePermission: String, CaseIterable, Sendable {
    case accessibility, screenRecording, microphone, camera, fullDiskAccess, automation

    package var title: String {
        switch self {
        case .accessibility: return L("Универсальный доступ")
        case .screenRecording: return L("Запись экрана")
        case .microphone: return L("Микрофон")
        case .camera: return L("Камера")
        case .fullDiskAccess: return L("Полный доступ к диску")
        case .automation: return L("Автоматизация")
        }
    }
}

/// Одна функция в каталоге «Функции». Сами функции о каталоге не знают: описания собирает приложение.
///
/// Выключатель — ключи настроек `keys`. Включена — если хоть один из них `true`. Обычно это один ключ, тот же, что у
/// выключателя на странице функции (`*Enabled`); у «Окон» — три (раскладка, поверх всех, память окон).
/// У функций, у которых своего выключателя не было («всегда есть»), ключ свой: `feature.<id>` (`ownsKey`).
/// `serviceKeys` — настройки фоновых частей функции: пока функция выключена, они `false` (прежние значения
/// запоминаются и возвращаются при включении), так фоновые службы останавливаются сами, через свои `sync`.
package struct FeatureDescriptor: Identifiable, Sendable {
    package let id: String
    /// Раздел настроек. `nil` — у функции нет своей страницы (настраивается на странице другой функции).
    package let section: SettingsSection?
    /// Русский текст — ключ перевода; на экран — `title` и `summary`.
    package let titleKey: String
    package let summaryKey: String
    package var title: String { FeatureText.localize(titleKey) }
    package var summary: String { FeatureText.localize(summaryKey) }
    package let symbol: String
    package let category: SettingsGroup
    package let keys: [String]
    package let ownsKey: Bool
    /// Включена ли на чистой установке. Свой ключ — умолчание `register`; прежний ключ при `false` выключается явной
    /// записью при первом запуске (умолчание `Pref.register` не меняется: его видят и обновившиеся).
    package let freshDefault: Bool
    /// Без каких функций не работает (`id`): выключили ту — выключилась и эта, включили эту — включилась и та.
    package let requires: [String]
    package let serviceKeys: [String]
    package let hotKeyIDs: [UInt32]
    package let permissions: [FeaturePermission]
    /// С чем работает (только подпись в каталоге): `id` других функций.
    package let worksWith: [String]
    /// Личное, узкое: в группе «Можно включить» поиска — только по названию и `keywords`, не по словам раздела.
    package let personal: Bool
    /// Слова поиска: ключ перевода (`LK`), на экран не выходят.
    package let keywordsKey: String
    package var keywords: String { keywordsKey.isEmpty ? "" : FeatureText.localize(keywordsKey) }

    package init(id: String, section: SettingsSection?, title: String, summary: String, symbol: String,
                 category: SettingsGroup, keys: [String], ownsKey: Bool = false, freshDefault: Bool = true,
                 serviceKeys: [String] = [], hotKeyIDs: [UInt32] = [], permissions: [FeaturePermission] = [],
                 worksWith: [String] = [], requires: [String] = [], personal: Bool = false, keywords: String = "") {
        precondition(!keys.isEmpty, "у функции \(id) нет выключателя")
        precondition(!ownsKey || keys.count == 1, "у функции \(id) свой ключ должен быть один")
        self.id = id; self.section = section; self.titleKey = title; self.summaryKey = summary; self.symbol = symbol
        self.category = category; self.keys = keys; self.ownsKey = ownsKey; self.freshDefault = freshDefault
        self.serviceKeys = serviceKeys; self.hotKeyIDs = hotKeyIDs; self.permissions = permissions
        self.worksWith = worksWith; self.requires = requires; self.personal = personal; self.keywordsKey = keywords
    }

    /// Свой ключ функции, у которой прежнего выключателя не было.
    package static func ownKey(_ id: String) -> String { "feature.\(id)" }
}
