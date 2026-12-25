import Foundation
@testable import MURemoteConnections

/// Файлы остальных форматов с выдуманными данными: собираются здесь, как .xlsx в `Fixtures`.
enum TableFixtures {
    // MARK: Numbers

    enum NumbersCell {
        case text(String), rich(String), number(mantissa: UInt64, exponent: Int), bool(Bool), date(Double), error, unknown, dangling, empty
    }

    struct NumbersTable {
        var name: String
        /// Номер строки (с нуля) → ячейки. Пустые строки Numbers не записывает.
        var rows: [Int: [NumbersCell]]
        /// Сколько групп объектов вокруг таблицы.
        var groups = 0
        /// Сколько раз повторить ссылки на части таблицы.
        var tileCopies = 1

        init(_ name: String, _ rows: [[NumbersCell]], groups: Int = 0, tileCopies: Int = 1) {
            self.name = name
            self.rows = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.offset, $0.element) })
            self.groups = groups
            self.tileCopies = tileCopies
        }
    }

    static func cell(_ s: String) -> NumbersCell {
        if s.isEmpty { return .empty }
        if let n = UInt64(s), String(n) == s { return .number(mantissa: n, exponent: 0) }
        return .text(s)
    }

    /// Файлы `.iwa` документа. `old` — ячейки только в прежнем виде (Numbers до 2019 года).
    static func numbersParts(_ sheets: [(name: String, tables: [NumbersTable])], old: Bool = false) -> [String: Data] {
        var nextID = 100
        func id() -> Int { nextID += 1; return nextID }
        var tables = Data(), document = Data(), sheetIDs: [Int] = []
        for sheet in sheets {
            var drawables: [Int] = []
            for table in sheet.tables {
                let info = id(), model = id(), strings = id(), segment = id(), rich = id()
                var stringEntries: [Data] = [], richEntries: [Data] = []
                var tiles: [Int: [Data]] = [:]
                for (row, cells) in table.rows.sorted(by: { $0.key < $1.key }) {
                    var buffer = Data(), offsets = Data()
                    for cell in cells {
                        guard let bytes = storage(cell, strings: &stringEntries, rich: { text in
                            let payload = id(), storage = id()
                            tables += object(storage, 2001, sub(3, Data(text.utf8)))
                            tables += object(payload, 6218, link(1, storage))
                            richEntries.append(join(num(1, richEntries.count + 1), num(2, 1), link(9, payload)))
                            return richEntries.count
                        }) else { offsets += [0xFF, 0xFF]; continue }
                        offsets.little(buffer.count / 4, 2) // «широкие» смещения — в четвёрках байтов
                        buffer += bytes
                    }
                    var info = join(num(1, row % 256), num(2, cells.count), sub(3, Data()), sub(4, Data()))
                    if !old { info += join(sub(6, buffer), sub(7, offsets), num(8, 1)) }
                    tiles[row / 256, default: []].append(info)
                }
                var tileList = Data()
                for (n, rows) in tiles.sorted(by: { $0.key < $1.key }) {
                    let tile = id()
                    tables += object(tile, 6002, list(5, rows))
                    for copy in 0..<table.tileCopies { tileList += sub(1, join(num(1, n + copy), link(2, tile))) }
                }
                // Вторая половина строк — в отдельной части, как у длинных таблиц.
                let half = stringEntries.count / 2
                tables += object(strings, 6005, join(list(3, Array(stringEntries[..<half])), link(4, segment)))
                tables += object(segment, 6011, list(3, Array(stringEntries[half...])))
                tables += object(rich, 6005, list(3, richEntries))
                let store = join(sub(3, join(tileList, num(2, 256))), link(4, strings), link(17, rich))
                let columns = table.rows.values.map(\.count).max() ?? 0
                let height = (table.rows.keys.max() ?? -1) + 1
                tables += object(model, 6001, join(sub(4, store), num(6, height), num(7, columns), sub(8, Data(table.name.utf8))))
                document += object(info, 6000, link(2, model))
                var outer = info
                for _ in 0..<table.groups {
                    let group = id()
                    document += object(group, 3008, link(2, outer))
                    outer = group
                }
                drawables.append(outer)
            }
            let sheetID = id()
            sheetIDs.append(sheetID)
            document += object(sheetID, 2, join(sub(1, Data(sheet.name.utf8)), join(drawables.map { link(2, $0) })))
        }
        document += object(1, 1, join(sheetIDs.map { link(1, $0) }))
        return ["Index/Document.iwa": iwa(document), "Index/Tables/Tile.iwa": iwa(tables),
                // Журнал совместной работы: сжат LZFSE, а не Snappy.
                "Index/OperationStorage.iwa": Data("bvxn\u{7}\0\0\0".utf8)]
    }

    static func zip(_ parts: [String: Data]) -> Data {
        var zip = ZipWriter()
        for (name, data) in parts.sorted(by: { $0.key < $1.key }) { zip.add(name, data, compress: false) }
        return zip.finish()
    }

    static func numbers(_ sheets: [(name: String, tables: [NumbersTable])], old: Bool = false) -> Data {
        zip(numbersParts(sheets, old: old))
    }

    static func numbers(rows: [[String]]) -> Data {
        numbers([("Лист 1", [NumbersTable("Таблица 1", rows.map { $0.map(cell) })])])
    }

    private static func storage(_ cell: NumbersCell, strings: inout [Data], rich: (String) -> Int) -> Data? {
        func make(_ type: UInt8, _ flags: Int, _ values: (inout Data) -> Void) -> Data {
            var d = Data([5, type, 0, 0, 0, 0, 0, 0])
            d.little(flags | 0x1000, 4) // ещё и стиль после значений: его надо пропустить
            values(&d)
            d.little(7, 4)
            return d
        }
        switch cell {
        case .empty: return nil
        case .text(let s):
            strings.append(join(num(1, strings.count + 1), num(2, 1), sub(3, Data(s.utf8))))
            return make(3, 0x8) { $0.little(strings.count, 4) }
        case .dangling: return make(3, 0x8) { $0.little(9_999, 4) }
        case .rich(let s): return make(9, 0x10) { $0.little(rich(s), 4) }
        case .number(let mantissa, let exponent):
            return make(2, 0x3) {
                $0.little(Int(mantissa), 8); $0.little((exponent + 6176) << 49, 8)
                $0.little(0, 8)
            }
        case .bool(let b): return make(6, 0x2) { $0.little(Int(Double(b ? 1 : 0).bitPattern), 8) }
        case .date(let s): return make(5, 0x4) { $0.little(Int(s.bitPattern), 8) }
        case .error: return make(8, 0) { _ in }
        case .unknown: return make(77, 0) { _ in }
        }
    }

    // Поля Protobuf: число, вложенные данные, ссылка на объект, повторяющееся поле.
    private static func num(_ field: Int, _ value: Int) -> Data { join(varint(field << 3), varint(value)) }
    private static func sub(_ field: Int, _ value: Data) -> Data { join(varint(field << 3 | 2), varint(value.count), value) }
    private static func link(_ field: Int, _ id: Int) -> Data { sub(field, num(1, id)) }
    private static func list(_ field: Int, _ values: [Data]) -> Data { join(values.map { sub(field, $0) }) }
    private static func join(_ parts: Data...) -> Data { join(parts) }
    private static func join(_ parts: [Data]) -> Data {
        var out = Data()
        for p in parts { out.append(p) }
        return out
    }

    private static func varint(_ value: Int) -> Data {
        var v = value, out = Data()
        while v >= 0x80 { out.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        out.append(UInt8(v))
        return out
    }

    private static func object(_ id: Int, _ type: Int, _ message: Data) -> Data {
        let header = join(num(1, id), sub(2, join(num(1, type), num(3, message.count))))
        return join(varint(header.count), header, message)
    }

    /// Куски по 64 КБ, Snappy одними литералами.
    static func iwa(_ data: Data) -> Data {
        var out = Data()
        for start in stride(from: 0, to: data.count, by: 65_536) {
            let piece = data[data.startIndex + start ..< min(data.endIndex, data.startIndex + start + 65_536)]
            var packed = varint(piece.count)
            packed.append(61 << 2)
            packed.little(piece.count - 1, 2)
            packed += piece
            out.append(0)
            out.little(packed.count, 3)
            out += packed
        }
        return out
    }

    // MARK: XLS

    /// Книга Excel 97–2003: все строки — в общей таблице, разрезанной на записи по `chunk` байт.
    static func xls(_ sheets: [(name: String, rows: [[String]])], chunk: Int = 200, protected: Bool = false,
                    claimedStrings: Int? = nil, emptyParts: Int = 0) -> Data {
        func record(_ type: Int, _ body: Data) -> Data { var d = Data(); d.little(type, 2); d.little(body.count, 2); return d + body }
        func bof(_ kind: Int) -> Data { var d = Data(); d.little(0x0600, 2); d.little(kind, 2); d += Data(count: 12); return record(0x0809, d) }

        var strings: [String] = []
        var bodies: [Data] = []
        for sheet in sheets {
            var body = bof(0x10)
            for (r, row) in sheet.rows.enumerated() {
                for (c, value) in row.enumerated() where !value.isEmpty {
                    var d = Data(); d.little(r, 2); d.little(c, 2); d.little(0, 2)
                    if let n = Double(value), TableRows.text(n) == value {
                        d.little(Int(n.bitPattern), 8)
                        body += record(0x0203, d)
                    } else {
                        d.little(strings.count, 4)
                        strings.append(value)
                        body += record(0x00FD, d)
                    }
                }
            }
            bodies.append(body + record(0x000A, Data()))
        }
        // SST: строки режутся посреди текста, продолжение начинается с байта признаков.
        var parts = [Data()]
        parts[0].little(strings.count, 4); parts[0].little(claimedStrings ?? strings.count, 4)
        for s in strings {
            let units = Array(s.utf16)
            let wide = units.contains { $0 > 0xFF }
            if parts[parts.count - 1].count + 3 > chunk { parts.append(Data()) }
            parts[parts.count - 1].little(units.count, 2)
            parts[parts.count - 1].append(wide ? 1 : 0)
            for u in units {
                if parts[parts.count - 1].count + 2 > chunk { parts.append(Data([wide ? 1 : 0])) }
                parts[parts.count - 1].little(Int(u), wide ? 2 : 1)
            }
        }
        parts += [Data](repeating: Data(), count: emptyParts)
        let sst = parts.enumerated().reduce(Data()) { $0 + record($1.offset == 0 ? 0x00FC : 0x003C, $1.element) }

        func globals(_ offsets: [Int]) -> Data {
            var d = bof(5)
            if protected { d += record(0x002F, Data(count: 6)) }
            for (i, sheet) in sheets.enumerated() {
                var b = Data(); b.little(offsets[i], 4); b += [0, 0]
                let units = Array(sheet.name.utf16)
                b.append(UInt8(units.count)); b.append(1)
                for u in units { b.little(Int(u), 2) }
                d += record(0x0085, b)
            }
            return d + sst + record(0x000A, Data())
        }
        var offset = globals(sheets.map { _ in 0 }).count
        let offsets = bodies.map { body in defer { offset += body.count }; return offset }
        return ole("Workbook", bodies.reduce(globals(offsets), +))
    }

    /// Составной файл OLE с одним потоком (от 4096 байт — чтобы не попал в «мини-поток»).
    static func ole(_ name: String, _ contents: Data) -> Data {
        var stream = contents
        if stream.count < 4096 { stream += Data(count: 4096 - stream.count) }
        let size = stream.count
        stream += Data(count: (512 - stream.count % 512) % 512)
        let sectors = stream.count / 512
        let end = 0xFFFF_FFFE, free = 0xFFFF_FFFF
        var fatSectors = 1
        while fatSectors * 128 < sectors + 1 + fatSectors { fatSectors += 1 }
        // Порядок секторов: таблица размещения, каталог, поток.
        var fat = [Int](repeating: 0xFFFF_FFFD, count: fatSectors) + [end]
        for i in 0..<sectors { fat.append(i == sectors - 1 ? end : fatSectors + 2 + i) }
        fat += [Int](repeating: free, count: fatSectors * 128 - fat.count)

        var header = Data(XLSSource.signature) + Data(count: 16)
        for v in [0x3E, 3, 0xFFFE, 9, 6] { header.little(v, 2) }
        header += Data(count: 10)
        for v in [fatSectors, fatSectors, 0, 4096, end, 0, end, 0] { header.little(v, 4) }
        for i in 0..<109 { header.little(i < fatSectors ? i : free, 4) }

        func entry(_ name: String, _ kind: UInt8, _ start: Int, _ size: Int) -> Data {
            var d = Data()
            for u in name.utf16 { d.little(Int(u), 2) }
            d += Data(count: 64 - d.count)
            d.little(name.isEmpty ? 0 : (name.utf16.count + 1) * 2, 2)
            d.append(kind); d.append(1)
            d += Data(count: 48)
            d.little(start, 4); d.little(size, 8)
            return d
        }
        let directory = join(entry("Root Entry", 5, end, 0), entry(name, 2, fatSectors + 1, size), entry("", 0, 0, 0), entry("", 0, 0, 0))
        var table = Data()
        for v in fat { table.little(v, 4) }
        return join(header, table, directory, stream)
    }

    // MARK: ODS и CSV

    static func ods(_ sheets: [(name: String, rows: [[String]])]) -> Data {
        var body = ""
        for sheet in sheets {
            body += #"<table:table table:name="\#(Fixtures.escape(sheet.name))"><table:table-column table:number-columns-repeated="9"/>"#
            for row in sheet.rows {
                body += "<table:table-row>"
                for value in row {
                    if value.isEmpty {
                        body += "<table:table-cell/>"
                    } else if Double(value) != nil, !value.contains(" ") {
                        body += #"<table:table-cell office:value-type="float" office:value="\#(value)"><text:p>как показано</text:p></table:table-cell>"#
                    } else {
                        let lines = Fixtures.escape(value).split(separator: "\n", omittingEmptySubsequences: false)
                        body += #"<table:table-cell office:value-type="string">\#(lines.map { "<text:p>\($0)</text:p>" }.joined())</table:table-cell>"#
                    }
                }
                body += "</table:table-row>"
            }
            body += #"<table:table-row table:number-rows-repeated="1048000"><table:table-cell table:number-columns-repeated="16384"/></table:table-row></table:table>"#
        }
        return ods(content: body)
    }

    static func ods(content: String, manifest: String = "<manifest/>") -> Data {
        zip(["content.xml": Data("""
            <?xml version="1.0" encoding="UTF-8"?><office:document-content xmlns:office="o" xmlns:table="t" xmlns:text="x" xmlns:draw="d" xmlns:calcext="c">\
            <office:body><office:spreadsheet>\(content)</office:spreadsheet></office:body></office:document-content>
            """.utf8), "META-INF/manifest.xml": Data(manifest.utf8)])
    }

    static func csv(rows: [[String]], separator: String = ";", newline: String = "\r\n") -> String {
        rows.map { row in
            row.map { v in
                v.contains(separator) || v.contains("\"") || v.contains("\n") ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v
            }.joined(separator: separator)
        }.joined(separator: newline) + newline
    }
}

extension Data {
    mutating func little(_ v: Int, _ size: Int) { for i in 0..<size { append(UInt8(truncatingIfNeeded: v >> (8 * i))) } }
}
