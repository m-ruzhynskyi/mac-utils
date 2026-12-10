import Foundation

/// Язык интерфейса Mac Utils. Исходный язык строк — русский: ключ перевода — русский текст (`L("…")` в модулях).
package enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case uk, en, ru

    package var id: String { rawValue }
    /// Код для `.lproj`, `AppleLanguages` и настроек.
    package var code: String { rawValue }

    /// Название на самом языке — так его узнают в списке, какой бы язык ни был выбран.
    package var nativeName: String {
        switch self {
        case .uk: return "Українська"
        case .en: return "English"
        case .ru: return "Русский"
        }
    }

    /// Фраза-пример на самом языке (карточки выбора языка).
    package var sample: String {
        switch self {
        case .uk: return "Привіт! Меню, Параметри й вікна — українською."
        case .en: return "Hi! Menus, Settings and windows in English."
        case .ru: return "Привет! Меню, Параметры и окна — по-русски."
        }
    }

    /// Даты и числа на выбранном языке (вместо жёсткого `ru_RU`).
    package var locale: Locale {
        switch self {
        case .uk: return Locale(identifier: "uk_UA")
        case .en: return Locale(identifier: "en_US")
        case .ru: return Locale(identifier: "ru_RU")
        }
    }

    /// Язык из кода вида `uk`, `uk-UA`, `en_GB`, `ru-Cyrl-RU`; чужой — `nil`.
    package init?(code: String) {
        let base = code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        self.init(rawValue: base)
    }

    /// Язык системы: первый из предпочитаемых macOS, который есть у нас; ни одного — английский.
    package static func system(preferred: [String] = Locale.preferredLanguages) -> AppLanguage {
        preferred.lazy.compactMap(AppLanguage.init(code:)).first ?? .en
    }
}
