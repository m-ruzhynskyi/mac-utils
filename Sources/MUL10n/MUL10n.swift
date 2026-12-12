import Foundation

/// Перевод строк интерфейса без перезапуска.
///
/// Каждый модуль с переводами держит String Catalog `Localizable.xcstrings` (ресурс `.copy` в Package.swift) и свою
/// функцию `L("Русский текст", args…)` (файл `L10n.swift`), которая зовёт `MUL10n.text`. Каталог лежит в бандле
/// `MacUtils_<Модуль>.bundle` как есть, а читаем его сами (JSON):
/// - компиляция каталога в `.lproj` зависит от версии SwiftPM: Swift 6.3 его просто копирует, 6.4 — компилирует;
/// - так язык выбирает Mac Utils, а не система;
/// - нет бандла — не `fatalError`, как у `Bundle.module`.
///
/// Поддерживается `stringUnit` и `variations.plural` (форма — по первому целому аргументу). Нет перевода → русский
/// (у русского в каталоге — только формы числа) → сам ключ. build.sh кладёт бандлы в `Contents/Resources`.
package enum MUL10n {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: AppLanguage = .ru
    nonisolated(unsafe) private static var catalogs: [String: Catalog?] = [:]

    /// Язык одного вызова `everyLanguage`: только для текущей задачи, язык интерфейса не меняется.
    @TaskLocal private static var override: AppLanguage?

    /// Язык строк. По умолчанию русский: так работают тесты; приложение выбирает язык при запуске.
    package static var language: AppLanguage {
        get { override ?? lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    /// То, что `make` возвращает на каждом из трёх языков, одной строкой — текст для поиска: функцию или раздел
    /// находят по слову на любом языке интерфейса, какой бы ни был выбран.
    package static func everyLanguage(_ make: () -> String) -> String {
        AppLanguage.allCases.map { language in $override.withValue(language) { make() } }.joined(separator: " ")
    }

    /// Даты и числа выбранного языка.
    package static var locale: Locale { language.locale }

    /// Размер на языке интерфейса: «1,2 МБ», «1.2 MB». `ByteCountFormatter` локаль не принимает — берёт язык системы.
    /// `memory` — двоичные единицы (память), иначе десятичные (файлы, как в Finder). Ноль — числом, не словом.
    package static func bytes(_ value: Int64, memory: Bool = false) -> String {
        value.formatted(.byteCount(style: memory ? .memory : .file, spellsOutZero: false).locale(locale))
    }

    /// Шаблон даты: по-русски — `russian` как есть (привычный вид), в uk и en порядок и названия — по локали из `template`.
    package static func setDateFormat(_ formatter: DateFormatter, russian: String, template: String) {
        formatter.locale = locale
        if language == .ru { formatter.dateFormat = russian } else { formatter.setLocalizedDateFormatFromTemplate(template) }
    }

    /// Строка `key` модуля, чей бандл ресурсов называется `bundle` (`MacUtils_MacUtils`), на выбранном языке;
    /// `args` подставляются в `%@` / `%lld` по правилам языка, форма числа — из каталога.
    package static func text(_ key: String, bundle: String, table: String = "Localizable", args: [CVarArg] = []) -> String {
        let language = self.language
        let entry = catalog(bundle, table)?[key]
        let number = args.lazy.compactMap(integer).first
        let format = entry?[language.code].flatMap { $0.value(count: number, language: language) }
            ?? entry?[AppLanguage.ru.code].flatMap { $0.value(count: number, language: .ru) }
            ?? key
        guard !args.isEmpty else { return format }
        return String(format: format, locale: language.locale, arguments: args)
    }

    /// Категория формы числа (CLDR) для целых: en — one / other; ru и uk — one / few / many.
    package static func pluralCategory(_ n: Int, language: AppLanguage) -> String {
        let n = n.magnitude
        switch language {
        case .en:
            return n == 1 ? "one" : "other"
        case .ru, .uk:
            let mod10 = n % 10, mod100 = n % 100
            if mod10 == 1 && mod100 != 11 { return "one" }
            if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "few" }
            return "many"
        }
    }

    private static func integer(_ arg: CVarArg) -> Int? {
        switch arg {
        case let v as Int: return v
        case let v as Int64: return Int(truncatingIfNeeded: v)
        case let v as Int32: return Int(v)
        case let v as UInt: return Int(truncatingIfNeeded: v)
        case let v as UInt64: return Int(truncatingIfNeeded: v)
        case let v as UInt32: return Int(v)
        default: return nil
        }
    }

    // MARK: Каталог

    /// Перевод одного ключа на одном языке.
    enum Value {
        case unit(String)
        case plural([String: String])

        func value(count: Int?, language: AppLanguage) -> String? {
            switch self {
            case .unit(let text):
                return text
            case .plural(let forms):
                let category = count.map { MUL10n.pluralCategory($0, language: language) } ?? "other"
                return forms[category] ?? forms["other"] ?? forms.values.first
            }
        }
    }

    /// ключ → язык → перевод.
    typealias Catalog = [String: [String: Value]]

    private static func catalog(_ bundle: String, _ table: String) -> Catalog? {
        let cacheKey = bundle + "/" + table
        if let cached = lock.withLock({ catalogs[cacheKey] }) { return cached }
        let loaded = resourceBundle(named: bundle)?.url(forResource: table, withExtension: "xcstrings").flatMap(parse)
        lock.withLock { catalogs[cacheKey] = .some(loaded) }
        return loaded
    }

    /// Разбор String Catalog: только переведённое (`state == translated`).
    static func parse(_ url: URL) -> Catalog? {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let strings = root["strings"] as? [String: [String: Any]] else { return nil }
        var catalog: Catalog = [:]
        for (key, entry) in strings {
            guard let localizations = entry["localizations"] as? [String: [String: Any]] else { continue }
            var values: [String: Value] = [:]
            for (language, localization) in localizations {
                if let text = translated(localization["stringUnit"]) {
                    values[language] = .unit(text)
                } else if let plural = (localization["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]] {
                    let forms = plural.compactMapValues { translated($0["stringUnit"]) }
                    if !forms.isEmpty { values[language] = .plural(forms) }
                }
            }
            if !values.isEmpty { catalog[key] = values }
        }
        return catalog
    }

    private static func translated(_ unit: Any?) -> String? {
        guard let unit = unit as? [String: Any], unit["state"] as? String == "translated",
              let value = unit["value"] as? String, !value.isEmpty else { return nil }
        return value
    }

    /// Где искать `<name>.bundle`: `Contents/Resources` приложения, рядом с исполняемым файлом (`swift run`)
    /// и рядом с тестовым бандлом `.xctest` (`.build/debug`).
    package static func resourceBundle(named name: String) -> Bundle? {
        let anchor = Bundle(for: Anchor.self)
        let places = [Bundle.main.resourceURL, Bundle.main.bundleURL, anchor.resourceURL,
                      anchor.bundleURL.deletingLastPathComponent()]
        for place in places.compactMap({ $0 }) {
            let url = place.appendingPathComponent(name + ".bundle")
            if let bundle = Bundle(url: url) { return bundle }
        }
        return nil
    }

    private final class Anchor {}
}

extension Notification.Name {
    /// Язык интерфейса сменился (AppKit-меню и окна пересобирают тексты). `object` — новый `AppLanguage`.
    package static let appLanguageChanged = Notification.Name("MUL10n.appLanguageChanged")
}
