import XCTest
@testable import MacUtils
import MUL10n
import MUCore
import MUDesign
import MUFeatureCatalog

// Языки интерфейса (uk, en, ru): каталоги строк модулей, тексты macOS и «храповик» русских строк без перевода.
// Правила — docs/l10n-glossary.md, план — .audit/lang-1210/plan.md §5. Исходники читаются с диска, приложение не запускается.

/// Строковый литерал Swift в исходнике.
struct SwiftLiteral {
    /// Текст без кавычек, экранирование раскрыто; интерполяция — U+FFFC.
    var text: String
    var line: Int
    var multiline: Bool
    var hasInterpolation: Bool
    /// Имя функции, сразу аргументом которой стоит литерал (`L`, `RL`, `Text`), иначе пусто.
    var callee: String
    var lineText: String
    /// Выражения интерполяций по порядку, как в исходнике (`\.$placement`, `.applicationName`).
    var interpolations: [String] = []
}

/// Литералы и комментарии Swift: однострочные, многострочные, сырые (`#"…"#`), интерполяция со вложенными строками.
enum SwiftSource {
    static func literals(_ source: String) -> [SwiftLiteral] {
        var scanner = Scanner(source)
        scanner.code(stopAtParen: false)
        return scanner.found
    }

    private struct Scanner {
        let s: [Unicode.Scalar]
        let lines: [Substring]
        var i = 0
        var line = 1
        var found: [SwiftLiteral] = []

        init(_ source: String) {
            s = Array(source.unicodeScalars)
            lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        }

        func at(_ k: Int) -> Unicode.Scalar? { k < s.count ? s[k] : nil }

        mutating func code(stopAtParen: Bool) {
            var depth = 0
            while i < s.count {
                let c = s[i]
                if c == "\n" { line += 1; i += 1; continue }
                if c == "/", at(i + 1) == "/" {
                    while i < s.count, s[i] != "\n" { i += 1 }
                    continue
                }
                if c == "/", at(i + 1) == "*" {
                    blockComment()
                    continue
                }
                if c == "#" {
                    var h = 0
                    while at(i + h) == "#" { h += 1 }
                    if at(i + h) == "\"" {
                        let start = i
                        i += h
                        string(hashes: h, start: start)
                        continue
                    }
                    i += h
                    continue
                }
                if c == "\"" {
                    string(hashes: 0, start: i)
                    continue
                }
                if stopAtParen {
                    if c == "(" { depth += 1 }
                    if c == ")" {
                        if depth == 0 { i += 1; return }
                        depth -= 1
                    }
                }
                i += 1
            }
        }

        mutating func blockComment() {
            var depth = 0
            while i < s.count {
                if s[i] == "/", at(i + 1) == "*" { depth += 1; i += 2; continue }
                if s[i] == "*", at(i + 1) == "/" {
                    depth -= 1
                    i += 2
                    if depth == 0 { return }
                    continue
                }
                if s[i] == "\n" { line += 1 }
                i += 1
            }
        }

        /// `i` — на открывающей кавычке, `start` — начало литерала (с `#`).
        mutating func string(hashes h: Int, start: Int) {
            let multiline = at(i + 1) == "\"" && at(i + 2) == "\""
            let startLine = line
            let callee = calleeBefore(start)
            i += multiline ? 3 : 1
            var text = String.UnicodeScalarView()
            var interpolation = false
            var expressions: [String] = []
            func closesHere(_ k: Int) -> Bool {
                let quotes = multiline ? 3 : 1
                for q in 0..<quotes where at(k + q) != "\"" { return false }
                for x in 0..<h where at(k + quotes + x) != "#" { return false }
                return true
            }
            while i < s.count {
                if closesHere(i) { i += (multiline ? 3 : 1) + h; break }
                let c = s[i]
                if c == "\n" && !multiline { break }
                if c == "\\" {
                    var k = i + 1
                    var ok = true
                    for _ in 0..<h { if at(k) == "#" { k += 1 } else { ok = false } }
                    if ok, let e = at(k) {
                        if e == "(" {
                            i = k + 1
                            interpolation = true
                            text.append("\u{FFFC}")
                            code(stopAtParen: true)
                            expressions.append(String(String.UnicodeScalarView(s[(k + 1)..<max(k + 1, i - 1)])))
                            continue
                        }
                        if e == "u", at(k + 1) == "{", let close = s[(k + 2)...].firstIndex(of: "}") {
                            let hex = String(String.UnicodeScalarView(s[(k + 2)..<close]))
                            if let v = UInt32(hex, radix: 16), let u = Unicode.Scalar(v) { text.append(u) }
                            i = close + 1
                            continue
                        }
                        if e == "\n" { line += 1 }
                        let map: [Unicode.Scalar: Unicode.Scalar] = ["n": "\n", "t": "\t", "r": "\r", "0": "\0"]
                        text.append(map[e] ?? e)
                        i = k + 1
                        continue
                    }
                }
                if c == "\n" { line += 1 }
                text.append(c)
                i += 1
            }
            let lineText = startLine - 1 < lines.count ? String(lines[startLine - 1]) : ""
            found.append(SwiftLiteral(text: String(text), line: startLine, multiline: multiline,
                                      hasInterpolation: interpolation, callee: callee, lineText: lineText,
                                      interpolations: expressions))
        }

        /// `L(` / `RL(` / `Text(` прямо перед литералом (пробелы и переводы строк между ними — можно).
        func calleeBefore(_ start: Int) -> String {
            var k = start - 1
            while k >= 0, s[k] == " " || s[k] == "\n" || s[k] == "\t" { k -= 1 }
            guard k >= 0, s[k] == "(" else { return "" }
            k -= 1
            var name = String.UnicodeScalarView()
            while k >= 0, s[k].properties.isAlphabetic || ("0"..."9").contains(s[k]) || s[k] == "_" {
                name.insert(s[k], at: name.startIndex)
                k -= 1
            }
            if k >= 0, s[k] == "." { return "." + String(name) }
            return String(name)
        }
    }
}

enum L10nFiles {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let cyrillic = try! NSRegularExpression(pattern: "[А-Яа-яЁёІіЇїЄєҐґ]")
    /// Строки журнала и проверки разработчика не переводятся (как `LOG` в scripts/l10n.py).
    static let log = try! NSRegularExpression(pattern: #"\b(?:Log\.|log\(|Logger\(|logger\.|log\.|print\(|debugPrint\(|NSLog\(|os_log\(|fatalError\(|precondition\(|preconditionFailure\(|assert\(|assertionFailure\(|mayShow\()|OnScreen\("#)
    /// Пометка строки с данными на кириллице (слова поиска, имена папок на диске, промпт, разбор ответа модели):
    /// храповик её не считает. Ставится на строке, где начинается литерал, с причиной: `// l10n: data — …` в конце строки,
    /// а у многострочного `"""` — `/* l10n: data — … */` перед кавычками. Действует на всю строку: только на строке без
    /// текста для человека. Тот же маркер — в `LOG` scripts/l10n.py.
    static let dataMark = "l10n: data"

    static func has(_ re: NSRegularExpression, _ text: String) -> Bool {
        re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func modules() -> [String] {
        let sources = root.appendingPathComponent("Sources")
        return ((try? FileManager.default.contentsOfDirectory(atPath: sources.path)) ?? [])
            .filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Файлы .swift модуля: путь от корня → текст.
    static func swiftFiles(_ module: String) -> [(path: String, text: String)] {
        let base = root.appendingPathComponent("Sources/\(module)")
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            .map { url in (String(url.path.dropFirst(root.path.count + 1)), (try? String(contentsOf: url, encoding: .utf8)) ?? "") }
            .sorted { $0.path < $1.path }
    }

    static func catalog(_ module: String) -> [String: Any]? {
        let url = root.appendingPathComponent("Sources/\(module)/Localizable.xcstrings")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

/// Каталоги `Sources/*/Localizable.xcstrings`: одинаковый набор ключей во всех трёх языках, те же плейсхолдеры,
/// формы множественного числа, язык значений; каждый `L("…")` модуля есть в его каталоге, лишних ключей нет.
final class L10nCatalogTests: XCTestCase {
    static let forms = ["ru": ["one", "few", "many", "other"], "uk": ["one", "few", "many", "other"], "en": ["one", "other"]]
    static let placeholder = try! NSRegularExpression(pattern: #"%(?:\d+\$)?[-+0#]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j)?[@dDuUxXoOfeEgGcCsSpaF]"#)
    static let ukrainianOnlyNot = try! NSRegularExpression(pattern: "[ыэъЫЭЪёЁ]")
    static let russianOnlyNot = try! NSRegularExpression(pattern: "[іїєґІЇЄҐ]")

    /// `%@`, `%lld` … по порядку (позиционные `%1$@` — по номеру), без `%%`.
    static func placeholders(_ text: String) -> [String] {
        let cleaned = text.replacingOccurrences(of: "%%", with: "")
        let matches = placeholder.matches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned))
        return matches.compactMap { Range($0.range, in: cleaned).map { String(cleaned[$0]) } }
            .map { $0.replacingOccurrences(of: #"\d+\$"#, with: "", options: .regularExpression) }
            .sorted()
    }

    /// Ошибки каталога одного модуля (пусто — всё в порядке).
    static func problems(module: String, catalog: [String: Any]) -> [String] {
        var out: [String] = []
        if catalog["sourceLanguage"] as? String != "ru" { out.append("\(module): sourceLanguage — не ru") }
        let strings = catalog["strings"] as? [String: [String: Any]] ?? [:]
        for (key, entry) in strings.sorted(by: { $0.key < $1.key }) {
            let at = "\(module) «\(key)»"
            if entry["extractionState"] as? String == "stale" {
                out.append("\(at): ключа больше нет в коде (stale) — scripts/l10n.py sync \(module) --prune")
            }
            let locs = entry["localizations"] as? [String: [String: Any]] ?? [:]
            let expected = placeholders(key)
            let plural = locs.values.contains { $0["variations"] != nil }
            for lang in plural ? ["ru", "uk", "en"] : ["uk", "en"] {
                guard let loc = locs[lang] else { out.append("\(at): нет перевода \(lang)"); continue }
                // MUL10n читает только stringUnit и plural (docs/l10n-glossary.md).
                let kinds = Set((loc["variations"] as? [String: Any] ?? [:]).keys)
                if loc["substitutions"] != nil || !kinds.isSubset(of: ["plural"]) {
                    out.append("\(at): \(lang) — substitutions и варианты кроме plural не поддерживаются")
                }
                var values: [String] = []
                if plural {
                    let variants = (loc["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]] ?? [:]
                    for form in forms[lang]! {
                        guard let unit = variants[form]?["stringUnit"] as? [String: Any],
                              unit["state"] as? String == "translated", let value = unit["value"] as? String, !value.isEmpty
                        else { out.append("\(at): \(lang) — нет формы \(form)"); continue }
                        values.append(value)
                    }
                } else {
                    guard let unit = loc["stringUnit"] as? [String: Any], unit["state"] as? String == "translated",
                          let value = unit["value"] as? String, !value.isEmpty
                    else { out.append("\(at): \(lang) — не переведено (state ≠ translated)"); continue }
                    values.append(value)
                }
                for value in values {
                    if placeholders(value) != expected {
                        out.append("\(at): \(lang) «\(value)» — плейсхолдеры \(placeholders(value)), а в ключе \(expected)")
                    }
                    if lang == "en", L10nFiles.has(L10nFiles.cyrillic, value) { out.append("\(at): en с кириллицей «\(value)»") }
                    if lang == "uk", L10nFiles.has(ukrainianOnlyNot, value) { out.append("\(at): uk с русскими буквами «\(value)»") }
                    if lang == "ru", L10nFiles.has(russianOnlyNot, value) { out.append("\(at): ru с украинскими буквами «\(value)»") }
                }
            }
        }
        return out
    }

    /// Ключи `L("…")` модуля и ошибки вызовов (интерполяция, не литерал).
    static func codeKeys(_ module: String) -> (keys: Set<String>, problems: [String]) {
        var keys = Set<String>(), out: [String] = []
        let nonLiteral = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_.])L\(\s*[^"\s)]"#)
        for file in L10nFiles.swiftFiles(module) {
            for literal in SwiftSource.literals(file.text) where literal.callee == "L" || literal.callee == "LK" {
                if literal.hasInterpolation {
                    out.append("\(file.path):\(literal.line): интерполяция в ключе L() — \\(…) замените на %@ и аргумент")
                } else if literal.multiline {
                    out.append("\(file.path):\(literal.line): многострочный ключ L() — не поддерживается")
                } else {
                    keys.insert(literal.text)
                }
            }
            // `L(x)` в модуле без каталога — чужое имя (например, формула), а не перевод.
            guard L10nFiles.catalog(module) != nil else { continue }
            for (n, line) in file.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where L10nFiles.has(nonLiteral, String(line)) && !line.contains("func L(") {
                out.append("\(file.path):\(n + 1): L() не с литералом — ключ должен быть русским текстом в кавычках")
            }
        }
        return (keys, out)
    }

    func testCatalogsHaveSameKeysPlaceholdersAndFormsInAllLanguages() {
        var checked = 0
        for module in L10nFiles.modules() {
            guard let catalog = L10nFiles.catalog(module) else { continue }
            checked += 1
            let problems = Self.problems(module: module, catalog: catalog)
            XCTAssert(problems.isEmpty, problems.joined(separator: "\n"))
        }
        XCTAssertGreaterThan(checked, 0, "каталоги строк не найдены")
    }

    func testEveryLKeyIsInItsModuleCatalogAndNoExtraKeys() {
        for module in L10nFiles.modules() {
            let (keys, problems) = Self.codeKeys(module)
            XCTAssert(problems.isEmpty, problems.joined(separator: "\n"))
            guard let catalog = L10nFiles.catalog(module) else {
                XCTAssert(keys.isEmpty, "\(module): L(\"…\") без каталога — scripts/l10n.py init \(module)")
                continue
            }
            let inCatalog = Set((catalog["strings"] as? [String: Any] ?? [:]).keys)
            let missing = keys.subtracting(inCatalog).sorted(), extra = inCatalog.subtracting(keys).sorted()
            XCTAssert(missing.isEmpty, "\(module): нет в каталоге (scripts/l10n.py sync \(module)): \(missing)")
            XCTAssert(extra.isEmpty, "\(module): в каталоге, но не в коде (sync --prune): \(extra)")
        }
    }

    /// Проверка сама ловит ошибки: пропущенный язык, чужие плейсхолдеры, кириллица в en, русские буквы в uk, форма числа.
    func testValidatorCatchesBrokenEntries() {
        func entry(_ uk: String, _ en: String) -> [String: Any] {
            ["localizations": ["uk": ["stringUnit": ["state": "translated", "value": uk]],
                               "en": ["stringUnit": ["state": "translated", "value": en]]]]
        }
        let catalog: [String: Any] = ["sourceLanguage": "ru", "strings": [
            "Хорошо": entry("Добре", "Good"),
            "Шаг %lld из %lld": entry("Крок %lld з %lld", "Step %lld"),
            "Готово": entry("Готово", "Готово"),
            "Выбрать": entry("Выбрать", "Choose"),
            "Нет английского": ["localizations": ["uk": ["stringUnit": ["state": "translated", "value": "Немає англійської"]]]],
            "%lld функций": ["localizations": [
                "ru": ["variations": ["plural": ["one": ["stringUnit": ["state": "translated", "value": "%lld функция"]]]]],
                "uk": ["variations": ["plural": [:]]], "en": ["variations": ["plural": [:]]]]],
        ]]
        let text = Self.problems(module: "Test", catalog: catalog).joined(separator: "\n")
        XCTAssertFalse(text.contains("«Хорошо»"), text)
        for expected in ["«Шаг %lld из %lld»: en", "«Готово»: en с кириллицей", "«Выбрать»: uk с русскими буквами",
                         "«Нет английского»: нет перевода en", "«%lld функций»: ru — нет формы few", "«%lld функций»: en — нет формы one"] {
            XCTAssert(text.contains(expected), "нет «\(expected)» в\n\(text)")
        }
    }

    func testSourceScannerFindsKeysCommentsAndInterpolation() {
        let source = #"""
        let a = L("Готово") // L("в комментарии")
        /* L("и тут") */ let b = L(
            "Перенос \"кавычек\"\u{00A0}ok")
        let c = Text("Не L \(ok ? "да" : "нет")")
        let d = RL("Удалённые")
        let e = #"Сырой "текст""#
        """#
        let literals = SwiftSource.literals(source)
        XCTAssertEqual(literals.filter { $0.callee == "L" }.map(\.text), ["Готово", "Перенос \"кавычек\"\u{00A0}ok"])
        XCTAssertEqual(literals.first { $0.callee == "Text" }?.hasInterpolation, true)
        XCTAssertEqual(Set(literals.map(\.text)).isSuperset(of: ["да", "нет", "Удалённые", "Сырой \"текст\""]), true)
        XCTAssertFalse(literals.contains { $0.text.contains("комментарии") || $0.text == "и тут" })
        XCTAssertEqual(literals.first { $0.text == "Удалённые" }?.callee, "RL")
    }
}

/// Строки приложения переключаются на лету: тот же ключ — сразу на другом языке (бандл MacUtils_MacUtils).
final class L10nLiveSwitchTests: XCTestCase {
    private var saved = AppLanguage.ru
    override func setUp() { saved = MUL10n.language }
    override func tearDown() { MUL10n.language = saved }

    func testAppStringsFollowLanguage() {
        MUL10n.language = .ru
        XCTAssertEqual(L("Язык интерфейса"), "Язык интерфейса")
        XCTAssertEqual(L("Шаг %lld из %lld", 1, 3), "Шаг 1 из 3")
        MUL10n.language = .uk
        XCTAssertEqual(L("Язык интерфейса"), "Мова інтерфейсу")
        XCTAssertEqual(L("Шаг %lld из %lld", 1, 3), "Крок 1 з 3")
        MUL10n.language = .en
        XCTAssertEqual(L("Язык интерфейса"), "Interface Language")
        XCTAssertEqual(OnboardingContent.Step.language.label, "LANGUAGE")
        MUL10n.language = .ru
        XCTAssertEqual(OnboardingContent.Step.language.label, "ЯЗЫК")
    }
}

/// Общие слова каталога MacUtils стоят на многих экранах (меню «Правка», кнопки системных настроек, деинсталлятор).
/// Перевод модуля не должен менять их под себя: другой смысл — отдельный ключ (ревью #299).
final class L10nSharedKeysTests: XCTestCase {
    private static let pinned: [String: (uk: String, en: String)] = [
        "Повторить": ("Повторити", "Redo"),
        "Отменить": ("Відмінити", "Undo"),
        "Открыть настройки": ("Відкрити системні параметри", "Open System Settings"),
        "Программа": ("Програма", "App"),
        "Программы": ("Програми", "Apps"),
        "Программа по умолчанию": ("Типова програма", "Default App"),
        "Горячая клавиша": ("Гаряча клавіша", "Keyboard Shortcut"),
        "%@ с": ("%@ с", "%@ sec"),
        "Открыть файл": ("Відкрити файл", "Open File"),
        "Ничего не найдено": ("Нічого не знайдено", "Nothing Found"),
        "Отмена": ("Скасувати", "Cancel"),
        "Закрыть": ("Закрити", "Close"),
        "Сохранить": ("Зберегти", "Save"),
    ]

    func testSharedKeysKeepTheirTranslations() throws {
        let strings = try XCTUnwrap(L10nFiles.catalog("MacUtils")?["strings"] as? [String: Any])
        for (key, expected) in Self.pinned {
            let localizations = (strings[key] as? [String: Any])?["localizations"] as? [String: Any]
            for (language, value) in [("uk", expected.uk), ("en", expected.en)] {
                let unit = (localizations?[language] as? [String: Any])?["stringUnit"] as? [String: Any]
                XCTAssertEqual(unit?["value"] as? String, value, "«\(key)», \(language)")
            }
        }
    }
}

/// Тексты macOS: описания разрешений и имя «Инструментов» на трёх языках, те же ключи, русский — как в Info.plist.
final class L10nInfoPlistTests: XCTestCase {
    private func strings(_ path: String) -> [String: String] {
        let url = L10nFiles.root.appendingPathComponent(path)
        return NSDictionary(contentsOf: url) as? [String: String] ?? [:]
    }

    private func plist(_ path: String) -> [String: Any] {
        let data = (try? Data(contentsOf: L10nFiles.root.appendingPathComponent(path))) ?? Data()
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] ?? [:]
    }

    func testPermissionTextsInAllLanguages() {
        let info = plist("Resources/Info.plist")
        let usage = info.filter { $0.key.hasSuffix("UsageDescription") }.mapValues { $0 as? String ?? "" }
        XCTAssertFalse(usage.isEmpty)
        for lang in ["uk", "en", "ru"] {
            let table = strings("Resources/Localization/MacUtils/\(lang).lproj/InfoPlist.strings")
            XCTAssertEqual(Set(table.keys), Set(usage.keys), "\(lang): ключи InfoPlist.strings ≠ NS…UsageDescription в Info.plist")
            for (key, value) in table {
                XCTAssertFalse(value.isEmpty, "\(lang) \(key)")
                if lang == "ru" { XCTAssertEqual(value, usage[key], "ru \(key) — не как в Info.plist") }
                if lang == "en" { XCTAssertFalse(L10nFiles.has(L10nFiles.cyrillic, value), "en \(key): \(value)") }
                if lang == "uk" { XCTAssertFalse(L10nFiles.has(L10nCatalogTests.ukrainianOnlyNot, value), "uk \(key): \(value)") }
            }
        }
    }

    /// «Инструменты»: локализуется только отображаемое имя, папка остаётся Инструменты.app (решение владельца, вопрос 5).
    func testToolsDisplayNameInAllLanguages() {
        let tools = plist("Resources/ToolsLauncher-Info.plist")
        let expected = ["ru": tools["CFBundleDisplayName"] as? String ?? "", "uk": "Інструменти", "en": "Tools"]
        for (lang, name) in expected {
            let table = strings("Resources/Localization/Tools/\(lang).lproj/InfoPlist.strings")
            XCTAssertEqual(table["CFBundleDisplayName"], name, lang)
            XCTAssertEqual(table["CFBundleName"], name, lang)
        }
    }
}

/// Описание функции «Windows-ПК» хранит ключ перевода с именем приложения на ПК (`LK` аргументов не берёт): имя в ключе
/// должно совпадать с `PCAppName.fallback`, иначе после переименования описание разойдётся с остальными текстами.
final class L10nPCAppNameTests: XCTestCase {
    func testFeatureSummaryNamesFallbackApp() throws {
        let pc = try XCTUnwrap(FeatureList.all.first { $0.id == "pc" })
        XCTAssertTrue(pc.summaryKey.contains(PCAppName.fallback), pc.summaryKey)
    }
}

/// Действия в «Командах» (App Intents): названия, описания, параметры и фразы Siri — константы, их читает приложение
/// «Команды» по языку системы из .strings в бандле Mac Utils. Поэтому они не в `L`, а в
/// Resources/Localization/Intents/<язык>.lproj: фразы (с `${applicationName}`) — AppShortcuts.strings, остальное —
/// Localizable.strings. build.sh кладёт их в приложение вместе с выбором языка; ru — сам ключ.
final class L10nIntentsTests: XCTestCase {
    static let source = "Sources/MacUtils/Features/Shortcuts/MacUtilsIntents.swift"

    /// Ключи .strings из русских литералов-констант файла: интерполяция `\(\.$placement)` → `${placement}`.
    static func keys() -> [String: Int] {
        let file = L10nFiles.root.appendingPathComponent(source)
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        var keys: [String: Int] = [:]
        for literal in SwiftSource.literals(text) where literal.callee != "L"
            && L10nFiles.has(L10nFiles.cyrillic, literal.text) && !L10nFiles.has(L10nFiles.log, literal.lineText) {
            var key = "", names = literal.interpolations.makeIterator()
            for ch in literal.text {
                if ch == "\u{FFFC}" {
                    var name = names.next() ?? ""
                    for prefix in ["\\.$", "."] where name.hasPrefix(prefix) { name.removeFirst(prefix.count) }
                    key += "${\(name)}"
                } else {
                    key.append(ch)
                }
            }
            keys[key] = literal.line
        }
        return keys
    }

    private func table(_ lang: String, _ name: String) -> [String: String] {
        let url = L10nFiles.root.appendingPathComponent("Resources/Localization/Intents/\(lang).lproj/\(name).strings")
        return NSDictionary(contentsOf: url) as? [String: String] ?? [:]
    }

    private static let variables = try! NSRegularExpression(pattern: #"\$\{[A-Za-z]+\}|%(?:\d+\$)?(?:lld|@)"#)

    private static func placeholders(_ s: String) -> [String] {
        variables.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { String(s[Range($0.range, in: s)!]) }.sorted()
    }

    func testEveryIntentTextIsTranslated() {
        let keys = Self.keys()
        XCTAssertGreaterThan(keys.count, 50, "не нашлись тексты \(Self.source)")
        let phrases = Set(keys.keys.filter { $0.contains("${applicationName}") })
        for lang in ["uk", "en"] {
            let tables = ["AppShortcuts": table(lang, "AppShortcuts"), "Localizable": table(lang, "Localizable")]
            for (key, line) in keys.sorted(by: { $0.value < $1.value }) {
                let name = phrases.contains(key) ? "AppShortcuts" : "Localizable"
                guard let value = tables[name]?[key], !value.isEmpty else {
                    XCTFail("\(lang).lproj/\(name).strings: нет «\(key)» (\(Self.source):\(line))")
                    continue
                }
                XCTAssertEqual(Self.placeholders(value), Self.placeholders(key), "\(lang) «\(key)» → «\(value)»")
                if lang == "en" { XCTAssertFalse(L10nFiles.has(L10nFiles.cyrillic, value), "en «\(key)»: \(value)") }
                if lang == "uk" { XCTAssertFalse(L10nFiles.has(L10nCatalogTests.ukrainianOnlyNot, value), "uk «\(key)»: \(value)") }
            }
            for (name, entries) in tables {
                let stale = Set(entries.keys).subtracting(keys.keys)
                XCTAssert(stale.isEmpty, "\(lang).lproj/\(name).strings: лишние ключи \(stale.sorted())")
            }
        }
    }

    /// Колонка «Команды» на странице ссылок называет действие, которое ищут в приложении «Команды», поэтому берёт
    /// перевод из таблиц Intents (`LI`). Каждый ключ `LI("…")` — заголовок App Intent, и он переведён на uk и en.
    func testShortcutColumnNamesRealIntents() {
        let text = (try? String(contentsOf: L10nFiles.root.appendingPathComponent("Sources/MacUtils/Features/Shortcuts/AppAction.swift"), encoding: .utf8)) ?? ""
        let keys = Set(SwiftSource.literals(text).filter { $0.callee == "LI" }.map(\.text))
        XCTAssertGreaterThan(keys.count, 25)
        XCTAssertTrue(SwiftSource.literals(text).filter { $0.text.isEmpty == false && $0.lineText.contains("shortcut: L(") }.isEmpty,
                      "колонка «Команды» — только через LI")
        let intents = Self.keys()
        for key in keys {
            XCTAssertNotNil(intents[key], "«\(key)» — нет такого заголовка в MacUtilsIntents.swift")
            for language in ["uk", "en"] {
                let titles = table(language, "Localizable").merging(table(language, "AppShortcuts")) { a, _ in a }
                XCTAssertNotNil(titles[key], "\(language): «\(key)» нет в таблицах Intents")
            }
        }
    }

    /// «100%» в переводе — не плейсхолдер (флаг «пробел» в шаблоне давал ложное «% a»).
    func testPercentSignIsNotAPlaceholder() {
        XCTAssertEqual(L10nCatalogTests.placeholders("Only apps not at 100% are intercepted"), [])
        XCTAssertEqual(Set(L10nCatalogTests.placeholders("%lld из %@, %.1f%%")), ["%lld", "%@", "%.1f"])
    }
}

/// «Храповик»: русских литералов вне `L(…)` в каждом модуле не больше, чем в Tests/l10n-baseline.json. Новая строка
/// интерфейса — только через `L` и сразу в трёх языках; база только снижается. Логи, данные и файлы из `skip` не в счёт.
///   Обновить базу (после перевода модуля): MU_L10N_BASELINE=update swift test --filter L10nRatchetTests
final class L10nRatchetTests: XCTestCase {
    static let baselineURL = L10nFiles.root.appendingPathComponent("Tests/l10n-baseline.json")

    struct Baseline: Codable {
        var comment: String
        var skip: [String: String]
        var modules: [String: Int]
    }

    static func count(skip: [String: String]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for module in L10nFiles.modules() {
            var n = 0
            for file in L10nFiles.swiftFiles(module) where skip[file.path] == nil && !file.path.hasSuffix("/L10n.swift") {
                n += SwiftSource.literals(file.text).filter { literal in
                    literal.callee != "L" && literal.callee != "LK" && literal.callee != "RL" && literal.callee != "LI"
                        && L10nFiles.has(L10nFiles.cyrillic, literal.text.replacingOccurrences(of: "\u{FFFC}", with: ""))
                        && !L10nFiles.has(L10nFiles.log, literal.lineText)
                        && !literal.lineText.contains(L10nFiles.dataMark)
                }.count
            }
            if n > 0 { counts[module] = n }
        }
        return counts
    }

    func testUntranslatedRussianStringsDoNotGrow() throws {
        let data = try Data(contentsOf: Self.baselineURL)
        var baseline = try JSONDecoder().decode(Baseline.self, from: data)
        for path in baseline.skip.keys {
            XCTAssert(FileManager.default.fileExists(atPath: L10nFiles.root.appendingPathComponent(path).path),
                      "skip: нет файла \(path)")
        }
        let now = Self.count(skip: baseline.skip)
        if ProcessInfo.processInfo.environment["MU_L10N_BASELINE"] == "update" {
            baseline.modules = now
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try (encoder.encode(baseline) + Data("\n".utf8)).write(to: Self.baselineURL)
            return
        }
        for module in Set(now.keys).union(baseline.modules.keys).sorted() {
            let count = now[module] ?? 0, limit = baseline.modules[module] ?? 0
            XCTAssertLessThanOrEqual(count, limit, """
                \(module): русских строк вне L(…) — \(count), а в базе \(limit). Новая строка интерфейса — через L("…") \
                и сразу в трёх языках (scripts/l10n.py sync/import, docs/l10n-glossary.md); лог — через Log.
                """)
            if count < limit {
                print("l10n: \(module) — \(count) < базы \(limit); снизьте базу: MU_L10N_BASELINE=update swift test --filter L10nRatchetTests")
            }
        }
    }
}

/// Поиск (⌃⌥⌘K, Параметры, каталог «Функции») находит по слову на любом из трёх языков, какой бы ни был выбран.
final class L10nSearchTests: XCTestCase {
    private var saved = AppLanguage.ru
    private var savedLocalize: (String) -> String = { $0 }

    override func setUp() {
        saved = MUL10n.language
        savedLocalize = FeatureText.localize
        FeatureText.localize = { MUL10n.text($0, bundle: "MacUtils_MacUtils") }
    }

    override func tearDown() {
        MUL10n.language = saved
        FeatureText.localize = savedLocalize
    }

    func testEveryLanguageDoesNotChangeInterfaceLanguage() {
        MUL10n.language = .uk
        XCTAssertEqual(MUL10n.everyLanguage { MUL10n.language.code }, "uk en ru")
        XCTAssertEqual(MUL10n.language, .uk)
    }

    func testSectionIsFoundByWordOfAnyLanguage() {
        for language in AppLanguage.allCases {
            MUL10n.language = language
            let text = SettingsSection.winter.searchText
            for word in ["снег", "сніг", "snowfall"] {
                XCTAssert(SettingsSearch.matches(text, query: word), "\(language.code): «\(word)» не находит «Зиму»")
            }
        }
    }

    /// Апостроф в украинских словах набирают по-разному или не набирают вовсе.
    func testApostropheDoesNotMatter() {
        MUL10n.language = .ru
        let text = SettingsSection.pc.searchText
        for word in ["комп’ютер", "комп'ютер", "компютер"] {
            XCTAssert(SettingsSearch.matches(text, query: word), word)
        }
        let action = FeaturePalette.Action(id: "a", title: "x", subtitle: "", symbol: "pc", keywords: ["комп’ютер"])
        XCTAssertEqual(FeaturePalette.actions([action], query: "комп'ют").count, 1)
    }

    func testFeatureIsFoundByWordOfAnyLanguage() throws {
        let remote = try XCTUnwrap(FeatureList.all.first { $0.id == "remote" })
        for language in AppLanguage.allCases {
            MUL10n.language = language
            let text = MUL10n.everyLanguage { remote.title + " " + remote.keywords }
            for word in ["удалённый доступ", "віддалений доступ", "remote access"] {
                XCTAssert(FeatureSearch.matches(text, query: word), "\(language.code): «\(word)»")
            }
        }
    }
}

/// «Что нового»: даты выпусков — на языке интерфейса; старые пункты остаются русскими.
final class L10nChangelogTests: XCTestCase {
    private var saved = AppLanguage.ru
    override func setUp() { saved = MUL10n.language }
    override func tearDown() { MUL10n.language = saved }

    func testReleaseDatesFollowLanguage() {
        let release = Changelog.Release(version: "0", date: "2026-12-11", items: [])
        MUL10n.language = .ru
        XCTAssertEqual(release.dateText, "11 декабря 2026")
        MUL10n.language = .uk
        XCTAssert(release.dateText.hasPrefix("11 грудня 2026"), release.dateText)
        MUL10n.language = .en
        XCTAssertEqual(release.dateText, "December 11, 2026")
        MUL10n.language = .ru
        XCTAssertEqual(Changelog.Release(version: "0", date: "2026-10-07", through: "2026-10-10", items: []).dateText,
                       "7–10 октября 2026")
    }

    func testEveryReleaseHasAReadableDate() {
        for language in AppLanguage.allCases {
            MUL10n.language = language
            for release in Changelog.releases {
                XCTAssertNotEqual(release.dateText, release.date, "\(release.version): дата не гггг-мм-дд")
                if language == .en { XCTAssertFalse(L10nFiles.has(L10nFiles.cyrillic, release.dateText), release.dateText) }
            }
        }
    }
}
