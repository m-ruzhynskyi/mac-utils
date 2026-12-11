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
    for table in ["Localizable", "AppShortcuts"] {
        guard let url = Bundle.main.url(forResource: table, withExtension: "strings", subdirectory: nil, localization: language.code),
              let titles = NSDictionary(contentsOf: url) as? [String: String],
              let title = titles[key] else { continue }
        return title
    }
    return key
}
