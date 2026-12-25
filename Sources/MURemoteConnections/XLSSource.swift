import Foundation

/// Чтение старых книг Excel (.xls, Excel 5–2003): контейнер OLE + записи BIFF, без внешних библиотек.
struct XLSSource: TableSource {
    static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    /// Имя листа; nil — первый.
    var sheet: String?

    init(sheet: String? = nil) { self.sheet = sheet }

    static func sheetNames(in data: Data) throws -> [String] {
        // Новая книга, сохранённая с расширением .xls.
        if data.starts(with: [0x50, 0x4B]) { return try XLSXSource.sheetNames(in: data) }
        return try BIFFBook(data).sheets.map(\.name)
    }

    func rows(in data: Data) throws -> [TableRow] {
        if data.starts(with: [0x50, 0x4B]) { return try XLSXSource(sheet: sheet).rows(in: data) }
        let book = try BIFFBook(data)
        guard let sheet else { return try book.rows(of: book.sheets[0]) }
        guard let named = book.sheets.first(where: { $0.name == sheet }) else { throw ConnectionsError.noSheet(sheet) }
        return try book.rows(of: named)
    }
}

// MARK: - Контейнер OLE

/// Составной файл OLE: нужен один поток — «Workbook».
private struct OLEFile {
    private let file: ByteReader
    private let sectorSize: Int
    private let fat: [Int]
    private var streams: [String: (start: Int, size: Int)] = [:]
    private var root = (start: 0, size: 0)

    init(_ data: Data) throws {
        file = ByteReader(data)
        guard data.starts(with: XLSSource.signature) else { throw ConnectionsError.unreadable(L("Это не книга Excel")) }
        let shift = try file.u16(30)
        // Короткий сектор всегда 64 байта: другой размер из файла дал бы переполнение или вечный цикл.
        guard shift == 9 || shift == 12, try file.u16(32) == OLEFile.miniShift else { throw OLEFile.damaged }
        sectorSize = 1 << shift
        let entries = sectorSize / 4

        // Список секторов таблицы размещения: 109 в заголовке, остальные — в цепочке DIFAT.
        var fatSectors: [Int] = []
        for i in 0..<109 { fatSectors.append(try file.u32(76 + i * 4)) }
        var next = try file.u32(68)
        var guardCount = file.count / sectorSize + 1
        while next < 0xFFFF_FFFA, guardCount > 0 {
            guardCount -= 1
            let at = (next + 1) * sectorSize
            for i in 0..<(entries - 1) { fatSectors.append(try file.u32(at + i * 4)) }
            next = try file.u32(at + (entries - 1) * 4)
        }
        var fat: [Int] = []
        for s in fatSectors where s < 0xFFFF_FFFA {
            guard fat.count <= file.count / sectorSize + entries else { throw OLEFile.damaged }
            for i in 0..<entries { fat.append(try file.u32((s + 1) * sectorSize + i * 4)) }
        }
        self.fat = fat

        let directory = ByteReader(try chain(from: file.u32(48)))
        for at in stride(from: 0, to: directory.count - 127, by: 128) {
            let kind = try directory.u8(at + 66)
            guard kind == 2 || kind == 5 else { continue }
            let length = min(max(try directory.u16(at + 64) - 2, 0), 62)
            let name = String(decoding: try stride(from: 0, to: length, by: 2).map { UInt16(try directory.u16(at + $0)) }, as: UTF16.self)
            let place = (start: try directory.u32(at + 116), size: try directory.u32(at + 120))
            if kind == 5 { root = place } else { streams[name.lowercased()] = place }
        }
    }

    private static let miniShift = 6

    static var damaged: ConnectionsError { .corrupt(L("Повреждена книга Excel")) }

    func has(_ name: String) -> Bool { streams[name.lowercased()] != nil }

    func stream(_ name: String) throws -> [UInt8]? {
        guard let s = streams[name.lowercased()] else { return nil }
        var out: [UInt8]
        if s.size < (try file.u32(56)) {
            // Короткие потоки лежат кусочками по 64 байта внутри потока корня.
            let mini = ByteReader(try chain(from: root.start))
            let table = ByteReader(try chain(from: file.u32(60)))
            let size = 1 << OLEFile.miniShift
            out = []
            var sector = s.start
            while sector < 0xFFFF_FFFA, out.count < s.size {
                guard out.count <= mini.count else { throw OLEFile.damaged }
                try mini.check(sector * size, size)
                out += mini.bytes[(sector * size)..<((sector + 1) * size)]
                sector = try table.u32(sector * 4)
            }
        } else {
            out = try chain(from: s.start)
        }
        guard out.count >= s.size else { throw OLEFile.damaged }
        out.removeLast(out.count - s.size)
        return out
    }

    private func chain(from start: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        var sector = start
        while sector < 0xFFFF_FFFA {
            let at = (sector + 1) * sectorSize
            // Последний сектор файла бывает неполным.
            guard at < file.count, sector < fat.count, out.count <= file.count else { throw OLEFile.damaged }
            out += file.bytes[at..<min(at + sectorSize, file.count)]
            sector = fat[sector]
        }
        return out
    }
}

// MARK: - Книга BIFF

private struct BIFFBook {
    struct Sheet { let name: String; let offset: Int }

    private struct Record { let type: Int; let body: Range<Int> }

    private(set) var sheets: [Sheet] = []
    private let stream: ByteReader
    private var strings: [String] = []
    private var unicode = true
    private var encoding = String.Encoding.windowsCP1251

    init(_ data: Data) throws {
        let first = data.first { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D && $0 != 0xEF && $0 != 0xBB && $0 != 0xBF }
        if first == UInt8(ascii: "<") {
            // Так «в Excel» выгружают многие сайты и программы.
            throw ConnectionsError.unreadable(L("Внутри .xls — веб-страница, а не книга. Откройте файл и сохраните его как .xlsx"))
        }
        let ole = try OLEFile(data)
        if ole.has("EncryptedPackage") { throw ConnectionsError.unreadable(L("Файл защищён паролем")) }
        guard let bytes = try ole.stream("Workbook") ?? ole.stream("Book") else {
            throw ConnectionsError.unreadable(L("Это не книга Excel"))
        }
        stream = ByteReader(bytes)

        guard let bof = try record(at: 0), bof.type == 0x0809 else { throw OLEFile.damaged }
        switch try stream.u16(bof.body.lowerBound) {
        case 0x0600: unicode = true
        case 0x0500: unicode = false
        default: throw ConnectionsError.unreadable(L("Книга слишком старого Excel. Откройте её и сохраните как .xlsx"))
        }
        var at = bof.body.upperBound
        while let r = try record(at: at), r.type != 0x000A {
            at = r.body.upperBound
            let b = r.body.lowerBound
            switch r.type {
            case 0x002F: throw ConnectionsError.unreadable(L("Файл защищён паролем"))
            case 0x0042: encoding = Self.encoding(codepage: try stream.u16(b))
            case 0x0085:
                // Листы диаграмм и макросов не читаем.
                guard try stream.u8(b + 5) == 0 else { continue }
                var text = reader(r)
                text.skip(6)
                let count = Int(try text.byte())
                sheets.append(Sheet(name: try string(&text, count: count), offset: try stream.u32(b)))
            case 0x00FC:
                var text = reader(r)
                text.skip(4)
                let count = try text.u32()
                // Счётчику из файла не верим: каждая строка занимает хотя бы 3 байта.
                strings.reserveCapacity(min(count, r.body.count / 3))
                for _ in 0..<count {
                    if text.atEnd { break }
                    strings.append(try string(&text, count: text.u16()))
                }
            default: break
            }
        }
        guard !sheets.isEmpty else { throw ConnectionsError.corrupt(L("В книге нет листов")) }
    }

    func rows(of sheet: Sheet) throws -> [TableRow] {
        var table: [Int: [String]] = [:]
        func set(_ row: Int, _ column: Int, _ text: String) {
            guard !text.isEmpty, column < TableRows.maxColumns, row < TableRows.maxRows else { return }
            var cells = table[row] ?? []
            while cells.count <= column { cells.append("") }
            cells[column] = text
            table[row] = cells
        }
        guard let bof = try record(at: sheet.offset), bof.type == 0x0809 else { throw OLEFile.damaged }
        var at = bof.body.upperBound
        var depth = 1 // внутри листа бывают вложенные части (диаграммы) со своими BOF и EOF
        var formula: (row: Int, column: Int)?
        while depth > 0 {
            guard let r = try record(at: at) else { throw OLEFile.damaged }
            at = r.body.upperBound
            if r.type == 0x0809 { depth += 1; continue }
            if r.type == 0x000A { depth -= 1; continue }
            guard depth == 1 else { continue }
            let b = r.body.lowerBound
            switch r.type {
            case 0x00FD: // текст из общей таблицы строк
                let index = try stream.u32(b + 6)
                guard index < strings.count else { throw OLEFile.damaged }
                set(try stream.u16(b), try stream.u16(b + 2), strings[index])
            case 0x0204, 0x00D6: // текст прямо в ячейке
                var text = reader(r)
                text.skip(6)
                set(try stream.u16(b), try stream.u16(b + 2), try string(&text, count: text.u16()))
            case 0x0203: set(try stream.u16(b), try stream.u16(b + 2), TableRows.text(try stream.double(b + 6)))
            case 0x027E: set(try stream.u16(b), try stream.u16(b + 2), TableRows.text(Self.rk(try stream.u32(b + 6))))
            case 0x00BD: // несколько чисел подряд
                let first = try stream.u16(b + 2)
                for i in 0..<max(0, (r.body.count - 6) / 6) {
                    set(try stream.u16(b), first + i, TableRows.text(Self.rk(try stream.u32(b + 4 + i * 6 + 2))))
                }
            case 0x0205: // логическое значение или ошибка
                if try stream.u8(b + 7) == 0 { set(try stream.u16(b), try stream.u16(b + 2), try stream.u8(b + 6) == 1 ? "TRUE" : "FALSE") }
            case 0x0006: // формула: берём сохранённый результат
                let row = try stream.u16(b), column = try stream.u16(b + 2)
                guard try stream.u16(b + 12) == 0xFFFF else { set(row, column, TableRows.text(try stream.double(b + 6))); break }
                switch try stream.u8(b + 6) {
                case 0: formula = (row, column) // сам текст — в следующей записи STRING
                case 1: set(row, column, try stream.u8(b + 8) == 1 ? "TRUE" : "FALSE")
                default: break
                }
            case 0x0207:
                guard let place = formula else { break }
                var text = reader(r)
                set(place.row, place.column, try string(&text, count: text.u16()))
                formula = nil
            default: break
            }
        }
        return table.keys.sorted().map { ($0 + 1, table[$0] ?? []) }
    }

    // MARK: Записи и строки

    private func record(at: Int) throws -> Record? {
        guard at + 4 <= stream.count else { return nil }
        let size = try stream.u16(at + 2)
        try stream.check(at + 4, size)
        return Record(type: try stream.u16(at), body: at + 4 ..< at + 4 + size)
    }

    /// Запись вместе с продолжениями (CONTINUE) сразу за ней.
    private func reader(_ r: Record) -> ChunkReader {
        var parts = [r.body]
        var at = r.body.upperBound
        while let next = try? record(at: at), next.type == 0x003C {
            parts.append(next.body)
            at = next.body.upperBound
        }
        return ChunkReader(bytes: stream.bytes, parts: parts)
    }

    private func string(_ r: inout ChunkReader, count: Int) throws -> String {
        guard unicode else {
            var raw = Data()
            for _ in 0..<count { raw.append(try r.byte()) }
            return String(data: raw, encoding: encoding) ?? String(decoding: raw, as: UTF8.self)
        }
        let flags = try r.byte()
        let runs = flags & 8 != 0 ? try r.u16() : 0
        let extra = flags & 4 != 0 ? try r.u32() : 0
        let text = try r.characters(count, wide: flags & 1 != 0)
        r.skip(runs * 4 + extra)
        return text
    }

    /// Сжатое число: 30 бит целого или старшие биты дробного, с признаком «делить на 100».
    private static func rk(_ raw: Int) -> Double {
        let value = raw & 2 != 0 ? Double(Int32(truncatingIfNeeded: raw) >> 2) : Double(bitPattern: UInt64(raw & 0xFFFF_FFFC) << 32)
        return raw & 1 != 0 ? value / 100 : value
    }

    private static func encoding(codepage: Int) -> String.Encoding {
        let cf = CFStringConvertWindowsCodepageToEncoding(UInt32(codepage == 0x8001 ? 1252 : codepage))
        guard cf != kCFStringEncodingInvalidId else { return .windowsCP1251 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }
}

/// Чтение подряд через границы записей. Текст, разрезанный границей, продолжается с нового байта признаков.
private struct ChunkReader {
    private let bytes: [UInt8]
    private let parts: [Range<Int>]
    private var part = 0
    private var at: Int

    init(bytes: [UInt8], parts: [Range<Int>]) {
        self.bytes = bytes
        self.parts = parts
        at = parts[0].lowerBound
    }

    var atEnd: Bool { at >= parts[part].upperBound && !parts[(part + 1)...].contains { !$0.isEmpty } }

    /// Встать на начало следующей части, если текущая кончилась.
    private mutating func advance() throws -> Bool {
        var moved = false
        while at >= parts[part].upperBound {
            guard part + 1 < parts.count else { throw OLEFile.damaged }
            part += 1
            at = parts[part].lowerBound
            moved = true
        }
        return moved
    }

    mutating func byte() throws -> UInt8 {
        _ = try advance()
        defer { at += 1 }
        return bytes[at]
    }

    mutating func u16() throws -> Int { Int(try byte()) | Int(try byte()) << 8 }
    mutating func u32() throws -> Int { try u16() | u16() << 16 }

    /// Пропустить; за концом последней части — просто конец (следующее чтение даст ошибку).
    mutating func skip(_ count: Int) {
        var left = count
        while left > 0 {
            let here = min(left, parts[part].upperBound - at)
            at += here
            left -= here
            guard left > 0 else { return }
            guard part + 1 < parts.count else { return }
            part += 1
            at = parts[part].lowerBound
        }
    }

    mutating func characters(_ count: Int, wide: Bool) throws -> String {
        var units: [UInt16] = []
        units.reserveCapacity(min(count, 32_768))
        var wide = wide
        while units.count < count {
            if try advance() { wide = try byte() & 1 != 0 }
            units.append(wide ? UInt16(try u16()) : UInt16(try byte()))
        }
        return String(decoding: units, as: UTF16.self)
    }
}
