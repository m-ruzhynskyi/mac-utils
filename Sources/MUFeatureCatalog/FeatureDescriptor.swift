import Foundation
import MUDesign

/// Разрешение macOS, которое функция попросит, когда её включат.
package enum FeaturePermission: String, CaseIterable, Sendable {
    case accessibility, screenRecording, microphone, camera, fullDiskAccess, automation

    package var title: String {
        switch self {
        case .accessibility: return "Универсальный доступ"
        case .screenRecording: return "Запись экрана"
        case .microphone: return "Микрофон"
        case .camera: return "Камера"
        case .fullDiskAccess: return "Полный доступ к диску"
        case .automation: return "Автоматизация"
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
    package let title: String
    package let summary: String
    package let symbol: String
    package let category: SettingsGroup
    package let keys: [String]
    package let ownsKey: Bool
    /// Значение своего ключа на чистой установке (у функций с прежним ключом умолчание задаёт `Pref.register`).
    package let freshDefault: Bool
    package let serviceKeys: [String]
    package let hotKeyIDs: [UInt32]
    package let permissions: [FeaturePermission]
    /// С чем работает (только подпись в каталоге): `id` других функций.
    package let worksWith: [String]
    /// Личное, узкое: в группе «Можно включить» поиска — только по названию и `keywords`, не по словам раздела.
    package let personal: Bool
    package let keywords: String

    package init(id: String, section: SettingsSection?, title: String, summary: String, symbol: String,
                 category: SettingsGroup, keys: [String], ownsKey: Bool = false, freshDefault: Bool = true,
                 serviceKeys: [String] = [], hotKeyIDs: [UInt32] = [], permissions: [FeaturePermission] = [],
                 worksWith: [String] = [], personal: Bool = false, keywords: String = "") {
        precondition(!keys.isEmpty, "у функции \(id) нет выключателя")
        precondition(!ownsKey || keys.count == 1, "у функции \(id) свой ключ должен быть один")
        self.id = id; self.section = section; self.title = title; self.summary = summary; self.symbol = symbol
        self.category = category; self.keys = keys; self.ownsKey = ownsKey; self.freshDefault = freshDefault
        self.serviceKeys = serviceKeys; self.hotKeyIDs = hotKeyIDs; self.permissions = permissions
        self.worksWith = worksWith; self.personal = personal; self.keywords = keywords
    }

    /// Свой ключ функции, у которой прежнего выключателя не было.
    package static func ownKey(_ id: String) -> String { "feature.\(id)" }
}
