import Foundation
import MUDesign
import MUL10n

/// Поиск в настройках: сначала включённое, ниже — «Можно включить» (выключенные функции).
package enum FeatureSearch {
    package struct Result: Equatable {
        /// Разделы включённых функций и общие разделы — в порядке боковой панели.
        package var sections: [SettingsSection]
        /// Выключенные функции — в порядке каталога.
        package var available: [String]

        package var isEmpty: Bool { sections.isEmpty && available.isEmpty }

        package init(sections: [SettingsSection] = [], available: [String] = []) {
            self.sections = sections
            self.available = available
        }
    }

    /// Каждое слово запроса должно встречаться в тексте (без учёта регистра, ё = е, апостроф не важен).
    package static func matches(_ text: String, query: String) -> Bool {
        let words = normalize(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let haystack = normalize(text)
        return words.allSatisfy { haystack.contains($0) }
    }

    package static func normalize(_ text: String) -> String {
        var text = text.lowercased().replacingOccurrences(of: "ё", with: "е")  // l10n: data — нормализация поиска
        // «комп’ютер», «комп'ютер» и «компютер» — одно слово.
        for apostrophe in ["'", "’", "ʼ"] { text = text.replacingOccurrences(of: apostrophe, with: "") }
        return text
    }

    /// `sectionText` — всё, по чему ищется раздел (название, ключевые слова, сочетания): его знает приложение.
    /// Выключенная функция ищется по тому же тексту и по своему описанию; личная — только по названию и своим словам
    /// (`keywords`), не по общим словам раздела: «запись» не предлагает ПК, а «moonlight» — предлагает.
    /// Названия, описания и слова берутся на всех трёх языках (`MUL10n.everyLanguage`); `sectionText` — тоже.
    package static func search(_ query: String, catalog: FeatureCatalog, order: [SettingsSection],
                               sectionText: (SettingsSection) -> String) -> Result {
        let sections = order.filter { catalog.isVisible($0) && matches(sectionText($0), query: query) }
        let available = catalog.features.filter { feature in
            guard !catalog.isOn(feature) else { return false }
            if feature.personal {
                return matches(MUL10n.everyLanguage { feature.title + " " + feature.keywords }, query: query)
            }
            let own = MUL10n.everyLanguage { [feature.title, feature.summary, feature.keywords].joined(separator: " ") }
            return matches(own + " " + (feature.section.map(sectionText) ?? ""), query: query)
        }
        return Result(sections: sections, available: available.map(\.id))
    }

    /// Порядок для палитры ⌃⌥⌘K: внутри «Включённых» и внутри «Можно включить» — сначала совпадение в названии, потом в
    /// описании, потом в остальном (ключевые слова, слова раздела); служебные разделы (без своей функции: «Общие»,
    /// «Горячие клавиши»…) — после функций. При равенстве — прежний порядок (боковой панели или каталога).
    package static func ranked(_ result: Result, query: String, catalog: FeatureCatalog) -> Result {
        func rank(_ feature: FeatureDescriptor, extraTitle: String = "") -> Int {
            if matches(MUL10n.everyLanguage { feature.title }, query: query)
                || (!extraTitle.isEmpty && matches(extraTitle, query: query)) { return 0 }
            if matches(MUL10n.everyLanguage { feature.summary }, query: query) { return 1 }
            return 2
        }
        func sectionRank(_ section: SettingsSection) -> Int {
            guard let feature = catalog.features.first(where: { $0.section == section }) else { return 3 }
            return rank(feature, extraTitle: MUL10n.everyLanguage { section.title })
        }
        func stable<T>(_ items: [T], _ key: (T) -> Int) -> [T] {
            items.enumerated().sorted { (key($0.element), $0.offset) < (key($1.element), $1.offset) }.map(\.element)
        }
        return Result(sections: stable(result.sections, sectionRank),
                      available: stable(result.available) { id in catalog.feature(id).map { rank($0) } ?? 2 })
    }
}
