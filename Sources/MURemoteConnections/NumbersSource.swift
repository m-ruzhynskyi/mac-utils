import Foundation

/// Чтение документов Numbers (.numbers) без самой программы: ZIP (или папка-пакет) с объектами iWork.
/// Каждая таблица — как отдельный лист Excel: на листе Numbers их бывает несколько.
struct NumbersSource: TableSource {
    /// Имя из `sheetNames`; nil — первая таблица, где нашлись «Название» и «ID».
    var sheet: String?

    init(sheet: String? = nil) { self.sheet = sheet }

    /// Таблица одна на листе — имя листа; несколько — «Лист · Таблица».
    static func sheetNames(in data: Data) throws -> [String] {
        try NumbersDocument(data).tables.map(\.name)
    }

    func rows(in data: Data) throws -> [TableRow] {
        let document = try NumbersDocument(data)
        let tables: [NumbersDocument.Table]
        if let sheet {
            if let named = document.tables.first(where: { $0.name == sheet || $0.fullName == sheet }) {
                return try document.rows(of: named)
            }
            // На выбранный лист добавили ещё одну таблицу: имя листа теперь значит все его таблицы.
            tables = document.tables.filter { $0.sheet == sheet }
            guard !tables.isEmpty else { throw ConnectionsError.noSheet(sheet) }
        } else {
            tables = document.tables
        }
        // Рядом со списком часто лежат другие таблицы (заметки, итоги). Не нашлось — ошибка покажет заголовки первой непустой.
        var first: [TableRow]?
        for table in tables {
            // Заголовки ищем в начале; целиком читаем только подошедшую таблицу.
            let rows = try document.rows(of: table, limit: TableRows.headerSearchRows)
            if TableRows.headerIndex(in: rows) != nil { return try document.rows(of: table) }
            if first == nil, !rows.isEmpty { first = rows }
        }
        return first ?? []
    }

    /// Для тестов: разбор числа целиком, без документа.
    static func decimalForTests(low: UInt64, high: UInt64) -> String { NumbersDocument.decimal(low: low, high: high) }

    /// Документ-папка: объекты лежат в `Index.zip` или россыпью в `Index/`.
    static func readPackage(_ url: URL) throws -> Data {
        guard ConnectionsFileFormat(url) == .numbers else { throw ConnectionsError.unsupportedType }
        let fm = FileManager.default
        if [".iwpv2", ".iwph"].contains(where: { fm.fileExists(atPath: url.appendingPathComponent($0).path) }) { throw NumbersDocument.protected }
        let index = url.appendingPathComponent("Index.zip")
        if fm.fileExists(atPath: index.path) { return try ConnectionsFileStore.readData(index) }
        if fm.fileExists(atPath: url.appendingPathComponent("index.apxl").path) { throw NumbersDocument.tooOld }
        let folder = url.appendingPathComponent("Index")
        guard let paths = fm.enumerator(atPath: folder.path)?.compactMap({ $0 as? String }).filter({ $0.hasSuffix(".iwa") }), !paths.isEmpty else {
            throw NumbersDocument.foreign
        }
        guard paths.count <= ZipArchive.maxEntries else { throw ConnectionsError.tooLarge }
        var zip = ZipWriter()
        var total = 0
        for path in paths {
            let part = try ConnectionsFileStore.readData(folder.appendingPathComponent(path))
            total += part.count
            guard total <= ConnectionsSources.maxFileSize else { throw ConnectionsError.tooLarge }
            zip.add("Index/" + path, part, compress: false)
        }
        return zip.finish()
    }
}

private final class NumbersDocument {
    struct Table {
        let sheet: String
        let table: String
        fileprivate let model: ProtoMessage
        var name = ""
        var fullName: String { "\(sheet) · \(table)" }
    }

    /// Номера типов объектов iWork.
    private enum Kind {
        static let document = 1, sheet = 2, form = 3, text = 2001, group = 3008
        static let tableInfo = 6000, tableModel = 6001, tile = 6002, list = 6005, listSegment = 6011, richText = 6218
        static let all: [Int: Int] = {
            var types = [2005: text, 6201: list]
            for t in [document, sheet, form, text, group, tableInfo, tableModel, tile, list, listSegment, richText] { types[t] = t }
            return types
        }()
    }

    static var protected: ConnectionsError { .unreadable(L("Файл защищён паролем")) }
    static var foreign: ConnectionsError { .unreadable(L("Это не документ Numbers")) }
    static var tooOld: ConnectionsError {
        .unreadable(L("Документ сохранён старой версией Numbers. Откройте его в Numbers и сохраните заново"))
    }

    private let archive: IWAArchive
    private(set) var tables: [Table] = []
    // Испорченные таблицы могут ссылаться на одни и те же списки и части: разбираем их один раз и считаем работу.
    private var stringLists: [UInt64: [UInt64: String]] = [:]
    private var richLists: [UInt64: [UInt64: UInt64]] = [:]
    private var richTexts: [UInt64: String] = [:]
    private var rowsSeen = 0
    private static let maxRowsSeen = 2_000_000

    init(_ data: Data) throws {
        guard data.starts(with: [0x50, 0x4B]) else { throw Self.foreign }
        var zip = try ZipArchive(data: data)
        if zip.entries.keys.contains(where: { $0.hasSuffix(".iwpv2") || $0.hasSuffix(".iwph") }) { throw Self.protected }
        if let inner = zip.entries.keys.first(where: { $0 == "Index.zip" || $0.hasSuffix("/Index.zip") }), let index = try zip.contents(of: inner) {
            zip = try ZipArchive(data: index)
        }
        if zip.entries["index.apxl"] != nil || zip.entries["index.apxl.gz"] != nil { throw Self.tooOld }
        guard zip.entries.keys.contains(where: { $0.hasSuffix(".iwa") }) else { throw Self.foreign }
        archive = try IWAArchive(zip, types: Kind.all)
        guard let document = archive.order.first(where: { archive.type(of: $0) == Kind.document })
            .flatMap({ archive.object($0, Kind.document) }) else { throw IWAArchive.damaged }

        var seen: Set<UInt64> = []
        for id in try document.references(1) where seen.insert(id).inserted {
            // Форма ввода — та же таблица другого листа.
            if archive.type(of: id) == Kind.form { continue }
            guard let sheet = archive.object(id, Kind.sheet) else { throw IWAArchive.damaged }
            let sheetName = try sheet.strings(1).last ?? ""
            var found = try collect(sheet.references(2), sheet: sheetName, seen: &seen)
            for i in found.indices { found[i].name = found.count == 1 ? sheetName : found[i].fullName }
            tables += found
        }
        guard !tables.isEmpty else { throw ConnectionsError.unreadable(L("В документе Numbers нет таблиц")) }
        // Имена таблиц могут повторяться, а выбор в настройках хранится именем.
        var names: [String: Int] = [:]
        for i in tables.indices {
            let name = tables[i].name
            names[name, default: 0] += 1
            if let n = names[name], n > 1 { tables[i].name = "\(name) (\(n))" }
        }
    }

    /// Таблицы листа по порядку, в том числе внутри групп. Без рекурсии: вложенность групп задаёт файл.
    private func collect(_ drawables: [UInt64], sheet: String, seen: inout Set<UInt64>) throws -> [Table] {
        var out: [Table] = []
        var stack = Array(drawables.reversed())
        while let id = stack.popLast() {
            guard seen.insert(id).inserted else { continue }
            if let info = archive.object(id, Kind.tableInfo) {
                guard let model = archive.object(try info.reference(2), Kind.tableModel) else { throw IWAArchive.damaged }
                out.append(Table(sheet: sheet, table: try model.strings(8).last ?? "", model: model))
            } else if let group = archive.object(id, Kind.group) {
                stack += try group.references(2).reversed()
            }
        }
        return out
    }

    // MARK: Строки таблицы

    /// Первые `limit` непустых строк по порядку.
    func rows(of table: Table, limit: Int = TableRows.maxRows) throws -> [TableRow] {
        guard let store = try table.model.message(4), let tiles = try store.message(3) else { throw IWAArchive.damaged }
        let strings = try strings(store.reference(4)), rich = try richTexts(store.reference(17))
        let columns = min(Int(clamping: try table.model.int(7) ?? 0), TableRows.maxColumns)
        let tileSize = max(1, try tiles.int(2) ?? 256)

        var infos: [(index: Int, info: ProtoMessage)] = []
        var seen: Set<UInt64> = []
        for entry in try tiles.messages(1) {
            guard let id = try entry.reference(2), seen.insert(id).inserted, let tile = archive.object(id, Kind.tile) else { throw IWAArchive.damaged }
            let first = (try entry.int(1) ?? 0).multipliedReportingOverflow(by: tileSize)
            guard !first.overflow, first.partialValue < 1 << 32 else { throw IWAArchive.damaged }
            let rows = try tile.messages(5)
            rowsSeen += rows.count
            guard rowsSeen <= Self.maxRowsSeen else { throw ConnectionsError.tooLarge }
            for row in rows {
                let index = try row.int(1) ?? 0
                guard index < 1 << 32 else { throw IWAArchive.damaged }
                infos.append((Int(first.partialValue + index), row))
            }
        }
        infos.sort { $0.index < $1.index }

        var out: [TableRow] = []
        for (index, row) in infos {
            if out.count >= limit { break }
            guard let buffer = try row.data(6), let offsets = try row.data(7) else {
                // Только прежний вид ячеек: так писали версии до 2019 года.
                if try row.int(2) ?? 0 > 0 { throw Self.tooOld }
                continue
            }
            let wide = try row.int(8) ?? 0 != 0
            var cells: [String] = []
            for column in 0..<min(columns, offsets.count / 2) {
                let at = offsets.startIndex + column * 2
                let raw = Int(Int16(bitPattern: UInt16(offsets[at]) | UInt16(offsets[at + 1]) << 8))
                guard raw >= 0 else { continue }
                let text = try cell(buffer, raw * (wide ? 4 : 1), strings: strings, rich: rich)
                guard !text.isEmpty else { continue }
                while cells.count < column { cells.append("") }
                cells.append(text)
            }
            if !cells.isEmpty { out.append((index + 1, cells)) }
        }
        return out
    }

    private func strings(_ id: UInt64?) throws -> [UInt64: String] {
        guard let id else { return [:] }
        if let ready = stringLists[id] { return ready }
        let out = try list(id).compactMapValues { try $0.strings(3).last.map(Self.clean) }
        stringLists[id] = out
        return out
    }

    private func richTexts(_ id: UInt64?) throws -> [UInt64: UInt64] {
        guard let id else { return [:] }
        if let ready = richLists[id] { return ready }
        let out = try list(id).compactMapValues { try $0.reference(9) }
        richLists[id] = out
        return out
    }

    /// Текст с оформлением по номеру его описания.
    private func richText(_ id: UInt64) throws -> String {
        guard let payload = archive.object(id, Kind.richText), let storage = try payload.reference(1),
              let message = archive.object(storage, Kind.text) else { throw IWAArchive.damaged }
        if let ready = richTexts[storage] { return ready }
        let text = Self.clean(try message.strings(3).joined())
        richTexts[storage] = text
        return text
    }

    /// Список «ключ → запись» таблицы; длинный список Numbers делит на части.
    private func list(_ id: UInt64) throws -> [UInt64: ProtoMessage] {
        guard let list = archive.object(id, Kind.list) else { throw IWAArchive.damaged }
        var entries = try list.messages(3)
        var seen: Set<UInt64> = []
        for segment in try list.references(4) {
            guard seen.insert(segment).inserted, let part = archive.object(segment, Kind.listSegment) else { throw IWAArchive.damaged }
            entries += try part.messages(3)
        }
        var out: [UInt64: ProtoMessage] = [:]
        for e in entries { if let key = try e.int(1) { out[key] = e } }
        return out
    }

    // MARK: Ячейка

    /// Ячейка: версия, тип, с 8-го байта — признаки, какие значения идут дальше (по порядку битов).
    private func cell(_ buffer: ArraySlice<UInt8>, _ offset: Int, strings: [UInt64: String], rich: [UInt64: UInt64]) throws -> String {
        guard offset + 12 <= buffer.count else { throw IWAArchive.damaged }
        let bytes = buffer[(buffer.startIndex + offset)...]
        let start = bytes.startIndex
        func number(_ at: Int, _ size: Int) throws -> UInt64 {
            guard at + size <= bytes.count else { throw IWAArchive.damaged }
            return (0..<size).reduce(0) { $0 | UInt64(bytes[start + at + $1]) << (8 * UInt64($1)) }
        }
        guard bytes[start] == 5 else { throw Self.unknown }
        let flags = try number(8, 4)
        var at = 12
        func next(_ bit: UInt64, _ size: Int) -> Int? {
            guard flags & bit != 0 else { return nil }
            defer { at += size }
            return at
        }
        let decimal = next(0x1, 16), double = next(0x2, 8), seconds = next(0x4, 8), string = next(0x8, 4), richText = next(0x10, 4)

        switch bytes[start + 1] {
        case 0, 8: return "" // пусто; ошибка формулы
        case 2, 10: // число, денежная сумма
            if let decimal { return Self.decimal(low: try number(decimal, 8), high: try number(decimal + 8, 8)) }
            return try double.map { TableRows.text(Double(bitPattern: try number($0, 8))) } ?? "0"
        case 3:
            // Ссылка на удалённую строку встречается и в исправных документах: Numbers показывает такую ячейку пустой.
            return try string.flatMap { strings[try number($0, 4)] } ?? ""
        case 5: return try seconds.map { Self.date(Double(bitPattern: try number($0, 8))) } ?? ""
        case 6: return try double.map { Double(bitPattern: try number($0, 8)) > 0 ? "TRUE" : "FALSE" } ?? "FALSE"
        case 7: return try double.map { Self.duration(Double(bitPattern: try number($0, 8))) } ?? ""
        case 9: // текст с оформлением или ссылкой
            guard let richText, let id = rich[try number(richText, 4)] else { return "" }
            return try self.richText(id)
        default: throw Self.unknown
        }
    }

    /// Лучше явная ошибка, чем молча потерянная ячейка.
    private static var unknown: ConnectionsError {
        .unreadable(L("Незнакомый вид ячеек Numbers. Сохраните таблицу как .xlsx: «Файл» → «Экспортировать в» → «Excel»"))
    }

    /// Мягкие переводы строк — обычными; место вложенной картинки убираем.
    private static func clean(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { $0 == "\u{2028}" || $0 == "\u{2029}" || $0 == "\u{FFFC}" }) else { return s }
        return s.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
            .replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    /// Десятичное число IEEE 754 (128 бит): целые — точно, цифра в цифру (ID и пароли из цифр).
    static func decimal(low: UInt64, high: UInt64) -> String {
        let exponent = Int(high >> 49 & 0x3FFF) - 6176
        var digits = Self.digits(low: low, high: high & 0x1_FFFF_FFFF_FFFF)
        if digits == "0" { return "0" }
        let sign = high >> 63 == 1 ? "-" : ""
        if exponent >= 0 {
            return exponent <= 30 ? sign + digits + String(repeating: "0", count: exponent) : "\(sign)\(digits)E+\(exponent)"
        }
        var places = -exponent
        while places > 0, digits.hasSuffix("0") { digits.removeLast(); places -= 1 }
        if places == 0 { return sign + digits }
        // Хвост вычислений (0.30000000000000004) Excel тоже не показывает: 15 значащих цифр.
        if digits.count > 15 || places > 30 { return String(format: "%.15g", Double("\(sign)\(digits)E-\(places)") ?? 0) }
        if digits.count <= places { digits = String(repeating: "0", count: places - digits.count + 1) + digits }
        return sign + digits.dropLast(places) + "." + digits.suffix(places)
    }

    private static func digits(low: UInt64, high: UInt64) -> String {
        var high = high, low = low
        var out = ""
        repeat {
            let h = high.quotientAndRemainder(dividingBy: 10_000_000_000)
            let l = UInt64(10_000_000_000).dividingFullWidth((h.remainder, low))
            (high, low) = (h.quotient, l.quotient)
            let part = String(l.remainder)
            out = (high == 0 && low == 0 ? part : String(repeating: "0", count: 10 - part.count) + part) + out
        } while high != 0 || low != 0
        return out
    }

    /// Дата без часового пояса, секунды с 1 января 2001 года: «2024-05-12» или «2024-05-12 09:30».
    private static func date(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = seconds.truncatingRemainder(dividingBy: 86_400) == 0 ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSinceReferenceDate: seconds))
    }

    /// Длительность «ч:мм:сс».
    private static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, abs(seconds) < 1e12 else { return "" }
        let s = Int(abs(seconds).rounded())
        return (seconds < 0 ? "-" : "") + String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
}
