import Foundation

/// Чтение .ods (LibreOffice, OpenOffice, выгрузка Google Таблиц): ZIP + content.xml.
struct ODSSource: TableSource {
    /// Имя листа; nil — первый.
    var sheet: String?

    init(sheet: String? = nil) { self.sheet = sheet }

    static func sheetNames(in data: Data) throws -> [String] {
        try tables(in: data, only: .none).map(\.name)
    }

    func rows(in data: Data) throws -> [TableRow] {
        let tables = try Self.tables(in: data, only: sheet.map { .named($0) } ?? .first)
        if let sheet {
            guard let named = tables.first(where: { $0.name == sheet }) else { throw ConnectionsError.noSheet(sheet) }
            return named.rows
        }
        return tables[0].rows
    }

    private static func tables(in data: Data, only wanted: ODSParser.Wanted) throws -> [ODSParser.Table] {
        guard data.starts(with: [0x50, 0x4B]) else { throw ConnectionsError.unreadable(L("Это не таблица OpenDocument")) }
        let zip = try ZipArchive(data: data)
        if let manifest = try zip.contents(of: "META-INF/manifest.xml"),
           manifest.range(of: Data("encryption-data".utf8)) != nil {
            throw ConnectionsError.unreadable(L("Файл защищён паролем"))
        }
        guard let content = try zip.contents(of: "content.xml") else {
            throw ConnectionsError.unreadable(L("Это не таблица OpenDocument"))
        }
        let tables = try ODSParser.parse(content, wanted: wanted)
        guard !tables.isEmpty else { throw ConnectionsError.corrupt(L("В книге нет листов")) }
        return tables
    }
}

private final class ODSParser: NSObject, XMLParserDelegate {
    struct Table { let name: String; var rows: [TableRow] = [] }
    /// Чьи ячейки собирать: имена листов нужны все, содержимое — одного.
    enum Wanted: Equatable { case none, first, named(String) }

    private let wanted: Wanted
    private var tables: [Table] = []
    private var collecting = false
    private var depth = 0 // вложенность таблиц: вложенную в ячейку не читаем
    private var rowNumber = 1
    private var rowRepeat = 1
    private var cells: [String] = []
    private var cellRepeat = 1
    private var column = 0
    private var inCell = false
    private var value: String?
    private var text = ""
    private var paragraphs = 0
    private var inParagraph = false
    /// Пробелы `<text:s text:c="…"/>` в файле занимают несколько байт, сколько бы их ни было: общий предел на документ.
    private var spaces = 0
    private static let maxSpaces = 1 << 20
    private var failure: ConnectionsError?
    private var skip = 0 // примечания и рисунки внутри ячейки

    private init(wanted: Wanted) { self.wanted = wanted }

    static func parse(_ data: Data, wanted: Wanted) throws -> [Table] {
        let d = ODSParser(wanted: wanted)
        let p = XMLParser(data: data)
        p.shouldResolveExternalEntities = false
        p.delegate = d
        guard p.parse() else { throw d.failure ?? ConnectionsError.corrupt(L("Повреждены данные листа")) }
        return d.tables
    }

    private static func skips(_ element: String) -> Bool { element == "office:annotation" || element.hasPrefix("draw:") }

    private static func count(_ a: [String: String], _ key: String) -> Int { max(1, a[key].flatMap(Int.init) ?? 1) }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        if Self.skips(element) { skip += 1 }
        guard skip == 0 else { return }
        switch element {
        case "table:table":
            depth += 1
            guard depth == 1 else { return }
            let name = a["table:name"] ?? ""
            collecting = wanted == .named(name) || wanted == .first && tables.isEmpty
            tables.append(Table(name: name))
            rowNumber = 1
        case "table:table-row" where depth == 1:
            rowRepeat = Self.count(a, "table:number-rows-repeated")
            cells = []
            column = 0
        case "table:table-cell" where depth == 1, "table:covered-table-cell" where depth == 1:
            inCell = element == "table:table-cell"
            cellRepeat = Self.count(a, "table:number-columns-repeated")
            text = ""
            paragraphs = 0
            value = nil
            switch a["office:value-type"] {
            case "float", "percentage", "currency": value = a["office:value"]
            case "boolean": value = a["office:boolean-value"] == "true" ? "TRUE" : "FALSE"
            case "date": value = a["office:date-value"]
            case "string": value = a["office:string-value"]
            default: break
            }
            if a["calcext:value-type"] == "error" { value = "" }
        case "text:p" where collecting && inCell && depth == 1:
            if paragraphs > 0 { text += "\n" }
            paragraphs += 1
            inParagraph = true
        case "text:s" where inParagraph: 
            let count = Self.count(a, "text:c")
            guard count <= Self.maxSpaces - spaces else {
                failure = .tooLarge
                parser.abortParsing()
                return
            }
            spaces += count
            text += String(repeating: " ", count: count)
        case "text:tab" where inParagraph: text += "\t"
        case "text:line-break" where inParagraph: text += "\n"
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters s: String) {
        guard inParagraph, skip == 0, collecting else { return }
        text += s.replacingOccurrences(of: "\n", with: " ")
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        if Self.skips(element) { skip -= 1; return }
        guard skip == 0 else { return }
        switch element {
        case "text:p": inParagraph = false
        case "table:table-cell" where depth == 1, "table:covered-table-cell" where depth == 1:
            store(inCell ? value ?? text : "")
            inCell = false
        case "table:table-row" where depth == 1: endRow()
        case "table:table":
            depth -= 1
            if depth == 0 { collecting = false }
        default: break
        }
    }

    private func store(_ cell: String) {
        defer { column += min(cellRepeat, TableRows.maxColumns) }
        guard collecting, !cell.isEmpty, column < TableRows.maxColumns else { return }
        while cells.count < column { cells.append("") }
        for _ in 0..<min(cellRepeat, TableRows.maxColumns - column) { cells.append(cell) }
    }

    private func endRow() {
        defer { rowNumber += min(rowRepeat, 1 << 24) }
        guard collecting, !cells.isEmpty else { return }
        let last = tables.count - 1
        for i in 0..<min(rowRepeat, TableRows.maxRows - tables[last].rows.count) { tables[last].rows.append((rowNumber + i, cells)) }
    }
}
