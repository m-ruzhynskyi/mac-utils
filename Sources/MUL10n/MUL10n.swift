import Foundation

/// Перевод строк интерфейса без перезапуска: строка берётся из `.lproj` выбранного языка в бандле модуля.
///
/// Каждый модуль с переводами держит `Localizable.xcstrings` (ресурс в Package.swift) и свою функцию
/// `L("Русский текст", args…)` (файл `L10n.swift`), которая зовёт `MUL10n.text`. SwiftPM собирает каталог в бандл
/// `MacUtils_<Модуль>.bundle`; build.sh кладёт его в `Contents/Resources`. Своя загрузка бандла, а не `Bundle.module`:
/// тот падает (`fatalError`), если бандла нет, и выбирает язык системы, а не выбранный в Mac Utils.
///
/// Нет перевода → русский (у русского в каталоге — только формы множественного числа) → сам ключ. Нет бандла — ключ.
package enum MUL10n {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: AppLanguage = .ru
    nonisolated(unsafe) private static var lprojs: [String: Bundle?] = [:]
    private static let missing = "\u{1}MUL10n.missing"

    /// Язык строк. По умолчанию русский: так работают тесты и приложение, пока выбор языка скрыт (до этапа 7).
    package static var language: AppLanguage {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    /// Даты и числа выбранного языка.
    package static var locale: Locale { language.locale }

    /// Строка `key` модуля, чей бандл ресурсов называется `bundle` (`MacUtils_MacUtils`), на выбранном языке;
    /// `args` подставляются в `%@` / `%lld` по правилам языка (формы множественного числа — из `.stringsdict`).
    package static func text(_ key: String, bundle: String, table: String = "Localizable", args: [CVarArg] = []) -> String {
        let language = self.language
        var format = key
        if let found = lookup(key, bundle: bundle, table: table, language: language.code) {
            format = found
        } else if language != .ru, let found = lookup(key, bundle: bundle, table: table, language: AppLanguage.ru.code) {
            format = found
        }
        guard !args.isEmpty else { return format }
        return String(format: format, locale: language.locale, arguments: args)
    }

    private static func lookup(_ key: String, bundle: String, table: String, language: String) -> String? {
        guard let lproj = lproj(bundle, language) else { return nil }
        let value = lproj.localizedString(forKey: key, value: missing, table: table)
        return value == missing ? nil : value
    }

    private static func lproj(_ bundle: String, _ language: String) -> Bundle? {
        let cacheKey = bundle + "/" + language
        if let cached = lock.withLock({ lprojs[cacheKey] }) { return cached }
        let found = resourceBundle(named: bundle)
            .flatMap { $0.path(forResource: language, ofType: "lproj") }
            .flatMap(Bundle.init(path:))
        lock.withLock { lprojs[cacheKey] = .some(found) }
        return found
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
