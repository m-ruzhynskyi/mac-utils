import Foundation
import MUL10n

/// Название действия так, как его показывает приложение «Команды». Ключ — русский заголовок App Intent
/// (`MacUtilsIntents.swift`). Перевод берётся из таблиц Intents (`Resources/Localization/Intents/<язык>.lproj`,
/// build.sh кладёт их в приложение), а не из каталога: русский заголовок может совпасть с ключом каталога, у которого
/// другой смысл. Пример — «Открыть настройки»: в каталоге это системные настройки, а в «Командах» — окно Mac Utils.
/// Для ru и при отсутствии таблиц возвращается сам ключ.
func LI(_ key: String) -> String {
    let language = MUL10n.language
    guard language != .ru else { return key }
    return IntentTitles.table(language.code)[key] ?? key
}

/// Таблицы Intents читаются с диска один раз на язык: колонка «Команды» зовёт `LI` на каждую строку при каждой отрисовке.
private enum IntentTitles {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: [String: String]] = [:]

    static func table(_ code: String) -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[code] { return cached }
        var titles: [String: String] = [:]
        for name in ["AppShortcuts", "Localizable"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "strings", subdirectory: nil, localization: code),
                  let table = NSDictionary(contentsOf: url) as? [String: String] else { continue }
            titles.merge(table) { _, new in new }
        }
        cache[code] = titles
        return titles
    }
}
