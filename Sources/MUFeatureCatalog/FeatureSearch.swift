import Foundation
import MUDesign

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

    /// Каждое слово запроса должно встречаться в тексте (без учёта регистра, ё = е).
    package static func matches(_ text: String, query: String) -> Bool {
        let words = normalize(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let haystack = normalize(text)
        return words.allSatisfy { haystack.contains($0) }
    }

    package static func normalize(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    /// `sectionText` — всё, по чему ищется раздел (название, ключевые слова, сочетания): его знает приложение.
    /// Выключенная функция ищется по тому же тексту и по своему описанию; личная — только по названию и своим словам
    /// (`keywords`), не по общим словам раздела: «запись» не предлагает ПК, а «moonlight» — предлагает.
    package static func search(_ query: String, catalog: FeatureCatalog, order: [SettingsSection],
                               sectionText: (SettingsSection) -> String) -> Result {
        let sections = order.filter { catalog.isVisible($0) && matches(sectionText($0), query: query) }
        let available = catalog.features.filter { feature in
            guard !catalog.isOn(feature) else { return false }
            if feature.personal { return matches(feature.title + " " + feature.keywords, query: query) }
            let text = [feature.title, feature.summary, feature.keywords, feature.section.map(sectionText) ?? ""]
            return matches(text.joined(separator: " "), query: query)
        }
        return Result(sections: sections, available: available.map(\.id))
    }
}
