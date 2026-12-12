import Foundation
import MUDesign

/// «Поиск функций ⌃⌥⌘K»: строки палитры, выбор стрелками и что делает ↩ / ⌘↩. Без интерфейса.
package enum FeaturePalette {
    /// Строка-действие от функции (этап ③: «Подключиться к «Мини-ПК»»): видна, когда запрос совпал с её словами.
    package struct Action: Hashable, Sendable {
        package var id: String
        package var title: String
        package var subtitle: String
        package var symbol: String
        /// Слова поиска; заголовок ищется и так.
        package var keywords: [String]
        /// Клавиши справа (пусто — без них).
        package var keys: [String]
        package init(id: String, title: String, subtitle: String, symbol: String, keywords: [String] = [], keys: [String] = []) {
            self.id = id; self.title = title; self.subtitle = subtitle; self.symbol = symbol; self.keywords = keywords; self.keys = keys
        }
    }

    package enum Row: Hashable {
        /// Действие функции — выполнить.
        case action(Action)
        /// Раздел включённой функции или общий раздел — открыть в Параметрах.
        case section(SettingsSection)
        /// Выключенная функция — включить.
        case feature(String)
    }

    package enum Activation: Equatable {
        case open(SettingsSection)
        /// Выполнить действие (id из `Action`).
        case run(String)
        /// Разрешения не нужны (или уже есть): включить и открыть её страницу.
        case enable(String)
        /// Нужны разрешения: строка раскрывается на месте — «macOS спросит: …» → «Включить и разрешить».
        case confirmPermissions(String)
        /// ⌘↩ у выключенной: только описание (её страница с «Включить»), ничего не включая.
        case describe(String)
    }

    /// Сначала включённое, ниже «Можно включить» — как в `FeatureSearch`.
    /// Действия — первыми: «Подключиться к …» нужнее страницы настроек.
    package static func rows(_ result: FeatureSearch.Result, actions: [Action] = []) -> [Row] {
        actions.map(Row.action) + result.sections.map(Row.section) + result.available.map(Row.feature)
    }

    /// Действия под запрос: каждое слово запроса — начало слова заголовка или ключевого слова (регистр и диакритика не важны).
    package static func actions(_ all: [Action], query: String) -> [Action] {
        let words = fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return [] }
        return all.filter { action in
            let haystack = ([action.title] + action.keywords).flatMap { fold($0).split(whereSeparator: { !$0.isLetter && !$0.isNumber }) }
                .map(String.init)
            return words.allSatisfy { word in haystack.contains { $0.hasPrefix(word) } }
        }
    }

    private static func fold(_ text: String) -> String {
        // и «ё» → «е»: диакритика снимается; апостроф («комп’ютер») не делит слово.
        ["'", "’", "ʼ"].reduce(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)) {
            $0.replacingOccurrences(of: $1, with: "")
        }
    }

    /// Выбор после ↑ (-1) / ↓ (+1): по кругу не ходит, пустой список — ничего.
    package static func move(_ selection: Int?, by step: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let selection else { return step > 0 ? 0 : count - 1 }
        return min(max(selection + step, 0), count - 1)
    }

    /// `missing` — недостающие разрешения выключенной функции; `confirmed` — человек уже видит их в раскрытой строке.
    package static func activation(_ row: Row, command: Bool, missing: [FeaturePermission], confirmed: Bool = false) -> Activation {
        switch row {
        case .action(let action): return .run(action.id)
        case .section(let section): return .open(section)
        case .feature(let id):
            if command { return .describe(id) }
            return missing.isEmpty || confirmed ? .enable(id) : .confirmPermissions(id)
        }
    }
}
