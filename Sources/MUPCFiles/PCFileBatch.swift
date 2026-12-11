import Foundation
import MUL10n

/// Файл для отправки на ПК: откуда читать и как назвать там (путь внутри пакета через «/»: папки — со структурой).
package struct PCFileItem: Equatable, Sendable {
    package var url: URL
    package var name: String
    package var size: Int

    package init(url: URL, name: String, size: Int) { self.url = url; self.name = name; self.size = size }
}

/// Сбор пакета из перетащенного: файлы — как есть, папки — со всем содержимым и структурой.
/// Скрытые файлы (`.DS_Store` и т. п.) и ссылки пропускаются.
package enum PCFileBatch {
    /// Больше — предупредить до начала (предела размера нет).
    package static let warnBytes = 2_000_000_000

    package struct Result: Equatable, Sendable {
        package var items: [PCFileItem]
        package var total: Int { items.reduce(0) { $0 + $1.size } }
        /// Не прочитать (нет доступа и т. п.).
        package var unreadable: [String]
        package var needsConfirm: Bool { total > PCFileBatch.warnBytes }
    }

    package static func collect(_ urls: [URL], fileManager: FileManager = .default) -> Result {
        var items: [PCFileItem] = []
        var unreadable: [String] = []
        for url in urls {
            let url = url.standardizedFileURL
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .isReadableKey])
            guard let values, values.isSymbolicLink != true else { continue }
            let top = url.lastPathComponent
            if values.isDirectory == true {
                let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .isReadableKey]
                guard let walker = fileManager.enumerator(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
                    unreadable.append(top); continue
                }
                var found: [PCFileItem] = []
                for case let file as URL in walker {
                    guard let v = try? file.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true, v.isRegularFile == true else { continue }
                    let relative = relativePath(of: file.standardizedFileURL, in: url)
                    guard v.isReadable != false else { unreadable.append("\(top)/\(relative)"); continue }
                    found.append(PCFileItem(url: file, name: "\(top)/\(relative)", size: v.fileSize ?? 0))
                }
                items += found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            } else {
                guard values.isReadable != false else { unreadable.append(top); continue }
                items.append(PCFileItem(url: url, name: top, size: values.fileSize ?? 0))
            }
        }
        return Result(items: items, unreadable: unreadable)
    }

    /// Путь файла внутри папки через «/».
    package static func relativePath(of file: URL, in folder: URL) -> String {
        let base = folder.standardizedFileURL.pathComponents, path = file.standardizedFileURL.pathComponents
        guard path.starts(with: base) else { return file.lastPathComponent }
        return path.dropFirst(base.count).joined(separator: "/")
    }
}

/// Тексты прогресса по доске «Файлы на ПК перетаскиванием»: «На ПК: 2 файла · 18,4 МБ», «7,1 МБ/с · ещё 2 с».
package enum PCFileText {
    /// «1 файл», «2 файла», «5 файлов», «21 файл» (формы числа — в каталоге).
    package static func files(_ n: Int) -> String { L("%lld файл", n) }

    /// Десятичные единицы, как в Finder: «950 Б», «18,4 МБ», «3,42 ГБ»; дробная часть — по языку интерфейса.
    package static func bytes(_ n: Int) -> String {
        let v = Double(n)
        let separator = MUL10n.locale.decimalSeparator ?? ","
        func f(_ x: Double, _ digits: Int) -> String {
            let s = String(format: "%.\(digits)f", x)
            let trimmed = s.hasSuffix(".0") ? String(s.dropLast(2)) : (s.hasSuffix(".00") ? String(s.dropLast(3)) : s)
            return trimmed.replacingOccurrences(of: ".", with: separator)
        }
        if v < 1000 { return L("%lld Б", n) }
        if v < 1_000_000 { return L("%@ КБ", f(v / 1000, 0)) }
        if v < 1_000_000_000 { return L("%@ МБ", f(v / 1_000_000, 1)) }
        return L("%@ ГБ", f(v / 1_000_000_000, 2))
    }

    /// «7,1 МБ/с».
    package static func speed(_ bytesPerSecond: Double) -> String { L("%@/с", bytes(Int(bytesPerSecond))) }

    /// «ещё 2 с», «ещё 3 мин», «ещё 1 ч 5 мин».
    package static func remaining(_ seconds: Double) -> String {
        let s = max(1, Int(seconds.rounded()))
        if s < 60 { return L("ещё %lld с", s) }
        if s < 3600 { return L("ещё %lld мин", s / 60) }
        return L("ещё %lld ч %lld мин", s / 3600, s % 3600 / 60)
    }
}

/// Скорость по окну последних 5 с (как у Finder: не скачет от одного куска).
package struct PCFileSpeed: Sendable {
    private var samples: [(t: TimeInterval, bytes: Int)] = []
    package static let window: TimeInterval = 5

    package init() {}

    package mutating func add(bytes: Int, at t: TimeInterval) {
        samples.append((t, bytes))
        samples.removeAll { t - $0.t > Self.window }
    }

    /// Байт в секунду; nil — мало данных.
    package var bytesPerSecond: Double? {
        guard let first = samples.first, let last = samples.last, last.t - first.t >= 0.5 else { return nil }
        return Double(last.bytes - first.bytes) / (last.t - first.t)
    }

    package mutating func reset() { samples = [] }
}
