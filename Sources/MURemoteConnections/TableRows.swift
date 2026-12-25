import Foundation

/// Непустая строка таблицы: номер (как его видит пользователь, с 1) и ячейки текстом.
typealias TableRow = (number: Int, cells: [String])

/// Таблица любого формата: читает строки, а заголовки, записи и ошибки для всех форматов общие.
protocol TableSource: ConnectionsSource {
    func rows(in data: Data) throws -> [TableRow]
}

extension TableSource {
    func parse(_ data: Data, mode: ParseMode) throws -> ParsedFile {
        try TableRows.entries(from: rows(in: data), mode: mode)
    }
}

enum TableRows {
    static let maxRows = 100_000
    static let maxColumns = 200
    /// Сколько первых непустых строк смотреть в поисках заголовков (над ними бывает название таблицы).
    static let headerSearchRows = 10

    /// Строка заголовков: в ней есть и «Название», и «ID».
    static func headerIndex(in rows: [TableRow]) -> Int? {
        rows.indices.prefix(headerSearchRows).first { i in
            let fields = Set(rows[i].cells.compactMap(ConnectionHeaders.field(for:)))
            return fields.contains(.name) && fields.contains(.id)
        }
    }

    static func entries(from rows: [TableRow], mode: ParseMode) throws -> ParsedFile {
        guard !rows.isEmpty else { throw ConnectionsError.missingColumns(found: []) }
        let headerIdx = headerIndex(in: rows) ?? 0
        let header = rows[headerIdx].cells
        var columns: [ConnectionField: Int] = [:]
        var matched: [MatchedColumn] = []
        var unrecognized: [String] = []
        var found: [String] = []
        for (i, raw) in header.enumerated() {
            let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            found.append(title)
            // Вторая колонка того же поля не читается — показываем её как нераспознанную.
            if let f = ConnectionHeaders.field(for: title), columns[f] == nil {
                columns[f] = i
                matched.append(MatchedColumn(title: title, field: f, column: i))
            } else {
                unrecognized.append(title)
            }
        }
        guard columns[.name] != nil, columns[.id] != nil else { throw ConnectionsError.missingColumns(found: found) }
        var out: [RawEntry] = []
        out.reserveCapacity(rows.count)
        for row in rows[(headerIdx + 1)...] {
            var e = RawEntry(row: row.number)
            for (field, col) in columns where col < row.cells.count { e.set(field, row.cells[col], mode: mode) }
            out.append(e)
        }
        return ParsedFile(entries: out, columns: matched, unrecognizedColumns: unrecognized)
    }

    /// Число так, как его пишет Excel в .xlsx: целое — без точки, дробное — кратчайшей записью.
    static func text(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return "\(value)"
    }
}

/// Чтение двоичных данных по смещению; за границей — ошибка «обрезан», а не падение.
struct ByteReader {
    let bytes: [UInt8]

    init(_ data: Data) { bytes = [UInt8](data) }
    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var count: Int { bytes.count }

    func check(_ at: Int, _ size: Int) throws {
        guard at >= 0, size >= 0, at <= bytes.count, size <= bytes.count - at else {
            throw ConnectionsError.corrupt(L("Файл обрезан"))
        }
    }

    func u8(_ at: Int) throws -> UInt8 { try check(at, 1); return bytes[at] }

    func u16(_ at: Int) throws -> Int {
        try check(at, 2)
        return Int(bytes[at]) | Int(bytes[at + 1]) << 8
    }

    func u32(_ at: Int) throws -> Int {
        try check(at, 4)
        return Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
    }

    func u64(_ at: Int) throws -> UInt64 { UInt64(try u32(at)) | UInt64(try u32(at + 4)) << 32 }

    func double(_ at: Int) throws -> Double { Double(bitPattern: try u64(at)) }
}
