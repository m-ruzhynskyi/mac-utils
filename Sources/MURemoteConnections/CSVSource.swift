import Foundation

/// Текстовая таблица: .csv и .tsv. Кодировка — UTF-8, UTF-16 с меткой или Windows-1251 (так сохраняет Excel в Windows);
/// разделитель — `;`, запятая, табуляция или `|`, определяется по строке заголовков.
struct CSVSource: TableSource {
    private static let separators: [Unicode.Scalar] = [";", ",", "\t", "|"]

    func rows(in data: Data) throws -> [TableRow] {
        var text = Array(try Self.decode(data).unicodeScalars)
        // Excel может записать разделитель первой строкой: «sep=;».
        var skipped = 0
        var separator: Unicode.Scalar?
        if text.count >= 5, String(String.UnicodeScalarView(text[0..<4])).lowercased() == "sep=",
           text.count == 5 || text[5] == "\r" || text[5] == "\n" {
            separator = text[4]
            var next = 5
            if next < text.count, text[next] == "\r" { next += 1 }
            if next < text.count, text[next] == "\n" { next += 1 }
            text.removeFirst(next)
            skipped = 1
        }
        return try Self.parse(text, separator: separator ?? Self.guess(text)).map { ($0.number + skipped, $0.cells) }
    }

    // MARK: Кодировка

    static func decode(_ data: Data) throws -> String {
        let head = [UInt8](data.prefix(3))
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) {
            guard data.count % 2 == 0, let s = String(data: data, encoding: .utf16) else { throw notText }
            return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
        }
        guard !data.contains(0) else { throw notText }
        let body = head == [0xEF, 0xBB, 0xBF] ? data.dropFirst(3) : data
        if let s = String(data: body, encoding: .utf8) { return s }
        // Иначе один битый байт молча превратил бы буквы всего файла (и пароли) в другие.
        if looksLikeUTF8([UInt8](body)) {
            throw ConnectionsError.unreadable(L("Повреждён текст в UTF-8. Сохраните таблицу заново в формате CSV UTF-8"))
        }
        guard let s = String(data: body, encoding: .windowsCP1251) else { throw notText }
        return s
    }

    /// Битый UTF-8, а не Windows-1251. В кириллице 1251 пары вроде «Кі» случайно похожи на UTF-8, поэтому смотрим,
    /// есть ли последовательности, которых в тексте 1251 не бывает («Р°», «Г©»), и каких байтов больше.
    private static func looksLikeUTF8(_ bytes: [UInt8]) -> Bool {
        // Вторым знаком пары в 1251 бывают буквы Ґґ Ёё Єє Іі Її, кавычки, тире, многоточие, № и неразрывный пробел.
        let usual: Set<UInt8> = [0xA5, 0xB4, 0xA8, 0xB8, 0xAA, 0xBA, 0xB2, 0xB3, 0xAF, 0xBF, 0xAB, 0xBB, 0x82, 0x84, 0x91, 0x92,
                                 0x93, 0x94, 0x96, 0x97, 0x85, 0xB9, 0xA0]
        var valid = 0, invalid = 0, at = 0
        while at < bytes.count {
            let lead = bytes[at]
            at += 1
            guard lead >= 0x80 else { continue }
            let length: Int
            switch lead {
            case 0xC2...0xDF: length = 1
            case 0xE0...0xEF: length = 2
            case 0xF0...0xF4: length = 3
            default: length = 0
            }
            let tail = bytes[at..<min(at + length, bytes.count)]
            guard length > 0, tail.count == length, tail.allSatisfy({ 0x80...0xBF ~= $0 }) else { invalid += 1; continue }
            if !tail.allSatisfy(usual.contains) { return true }
            valid += 1
            at += length
        }
        return valid > 0 && valid >= invalid
    }

    private static var notText: ConnectionsError { .unreadable(L("Это не текстовая таблица")) }

    // MARK: Разделитель

    /// Разделитель, с которым нашлись «Название» и «ID» и больше всего знакомых колонок; иначе — с которым больше колонок.
    private static func guess(_ text: [Unicode.Scalar]) -> Unicode.Scalar {
        var best = (separator: separators[0], known: -1, columns: 0)
        for s in separators {
            let rows = split(text, separator: s, limit: TableRows.headerSearchRows).rows
            let known = TableRows.headerIndex(in: rows).map { rows[$0].cells.filter { ConnectionHeaders.field(for: $0) != nil }.count } ?? 0
            let columns = rows.map(\.cells.count).max() ?? 0
            if (known, columns) > (best.known, best.columns) { best = (s, known, columns) }
        }
        return best.separator
    }

    // MARK: Разбор

    /// Номер — по порядку записей, как в Excel: перевод строки внутри кавычек строку не добавляет.
    private static func parse(_ text: [Unicode.Scalar], separator: Unicode.Scalar) throws -> [TableRow] {
        let (rows, openQuote) = split(text, separator: separator, limit: TableRows.maxRows)
        // Иначе весь остаток файла молча стал бы одной ячейкой.
        if let openQuote { throw ConnectionsError.unreadable(L("В строке %@ не закрыта кавычка", "\(openQuote)")) }
        return rows
    }

    /// `openQuote` — номер строки, где кавычка открыта и не закрыта.
    private static func split(_ text: [Unicode.Scalar], separator: Unicode.Scalar, limit: Int) -> (rows: [TableRow], openQuote: Int?) {
        var rows: [TableRow] = []
        var cells: [String] = []
        var field = String.UnicodeScalarView()
        var number = 1
        var quoted = false
        var started = false // в поле уже что-то было (в том числе закрытые кавычки)
        var i = 0

        func endField() {
            if cells.count < TableRows.maxColumns { cells.append(String(field)) }
            field = String.UnicodeScalarView()
            started = false
        }
        func endRow() {
            endField()
            if cells.contains(where: { !$0.isEmpty }) { rows.append((number, cells)) }
            cells = []
            number += 1
        }

        while i < text.count, rows.count < limit {
            let c = text[i]
            i += 1
            if quoted {
                guard c == "\"" else { field.append(c); continue }
                if i < text.count, text[i] == "\"" { field.append(c); i += 1 } else { quoted = false }
            } else if c == separator {
                endField()
            } else if c == "\n" || c == "\r" {
                if c == "\r", i < text.count, text[i] == "\n" { i += 1 }
                endRow()
            } else if c == "\"", !started {
                quoted = true
                started = true
            } else {
                field.append(c)
                started = true
            }
        }
        let openQuote = quoted ? number : nil
        if rows.count < limit, started || !cells.isEmpty { endRow() }
        return (rows, openQuote)
    }
}
