import Foundation
import MUDesign

/// «Поиск функций ⌃⌥⌘K»: строки палитры, выбор стрелками и что делает ↩ / ⌘↩. Без интерфейса.
package enum FeaturePalette {
    package enum Row: Hashable {
        /// Раздел включённой функции или общий раздел — открыть в Параметрах.
        case section(SettingsSection)
        /// Выключенная функция — включить.
        case feature(String)
    }

    package enum Activation: Equatable {
        case open(SettingsSection)
        /// Разрешения не нужны (или уже есть): включить и открыть её страницу.
        case enable(String)
        /// Нужны разрешения: строка раскрывается на месте — «macOS спросит: …» → «Включить и разрешить».
        case confirmPermissions(String)
        /// ⌘↩ у выключенной: только описание (её страница с «Включить»), ничего не включая.
        case describe(String)
    }

    /// Сначала включённое, ниже «Можно включить» — как в `FeatureSearch`.
    package static func rows(_ result: FeatureSearch.Result) -> [Row] {
        result.sections.map(Row.section) + result.available.map(Row.feature)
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
        case .section(let section): return .open(section)
        case .feature(let id):
            if command { return .describe(id) }
            return missing.isEmpty || confirmed ? .enable(id) : .confirmPermissions(id)
        }
    }
}
