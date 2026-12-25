@testable import MURemoteConnections
import XCTest

/// Одна и та же «случайная» порча при каждом запуске.
private struct Repeatable: RandomNumberGenerator {
    private var state: UInt64 = 20_261_224
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ state >> 31
    }
}

/// Numbers, .xls, .ods, .csv, .tsv: тот же список, что из .xlsx, и понятная ошибка вместо пустого списка.
final class TableFormatsTests: XCTestCase {
    private func load(_ data: Data, _ ext: String, sheet: String? = nil) throws -> ConnectionsSnapshot {
        try XCTUnwrap(ConnectionsSources.source(forExtension: ext, sheet: sheet)).load(data)
    }

    private func assertUnreadable(_ data: Data, _ ext: String, _ reason: String, line: UInt = #line) {
        XCTAssertThrowsError(try load(data, ext), line: line) { XCTAssertEqual($0 as? ConnectionsError, .unreadable(reason), line: line) }
    }

    // MARK: Одинаковый результат

    /// Кривые заголовки, все виды ошибок в строках, больше 256 строк (у Numbers — две части таблицы).
    func testEveryFormatMatchesExcel() throws {
        var rows = Fixtures.messyRows()
        for i in 0..<120 { rows.append(["Склад «\(i)»", Fixtures.id(1_000 + i), "\"a;b,\(i)\t'", "", "касса, ночь", "две\nстроки", "", ""]) }
        let expected = try XLSXSource().load(Fixtures.xlsx(rows: rows))
        XCTAssertGreaterThan(expected.records.count, 300)
        XCTAssertFalse(expected.diagnostics.skipped.isEmpty)
        let text = TableFixtures.csv(rows: rows)
        let files: [(String, Data)] = [
            ("numbers", TableFixtures.numbers(rows: rows)),
            ("xls", TableFixtures.xls([("Лист1", rows)])),
            ("ods", TableFixtures.ods([("Лист1", rows)])),
            ("csv", Data(text.utf8)),
            ("tsv", Data(TableFixtures.csv(rows: rows, separator: "\t", newline: "\n").utf8)),
        ]
        for (ext, data) in files {
            let snap = try load(data, ext)
            XCTAssertEqual(snap, expected, ext)
            let source = try XCTUnwrap(ConnectionsSources.source(forExtension: ext))
            for record in [expected.records[0], expected.records[expected.records.count - 1]] {
                XCTAssertEqual(try source.password(for: record, in: data)?.withBytes { Array($0) },
                               try XLSXSource().password(for: record, in: Fixtures.xlsx(rows: rows))?.withBytes { Array($0) }, ext)
            }
            for entry in try source.parse(data, mode: .records).entries { XCTAssertTrue(entry.password.isEmpty, ext) }
        }
    }

    func testFormatsAndSheets() throws {
        XCTAssertEqual(ConnectionsFileFormat.list, ".xlsx, .xlsm, .xls, .numbers, .ods, .csv, .tsv, .xml")
        XCTAssertEqual(ConnectionsFileFormat(URL(fileURLWithPath: "/a/Список.NUMBERS")), .numbers)
        XCTAssertNil(ConnectionsFileFormat(URL(fileURLWithPath: "/a/b.docx")))
        let one = [["Name", "ID"], ["Один", "111222333"]], two = [["Name", "ID"], ["Два", "444555666"]]
        for (ext, data) in [("xls", TableFixtures.xls([("Первый", one), ("Другий", two)])), ("ods", TableFixtures.ods([("Первый", one), ("Другий", two)]))] {
            XCTAssertEqual(try ConnectionsFileFormat(fileExtension: ext)?.sheetNames(in: data), ["Первый", "Другий"], ext)
            XCTAssertEqual(try load(data, ext).records.map(\.name), ["Один"], ext)
            XCTAssertEqual(try load(data, ext, sheet: "Другий").records.map(\.name), ["Два"], ext)
            XCTAssertThrowsError(try load(data, ext, sheet: "Нет")) { XCTAssertEqual($0 as? ConnectionsError, .noSheet("Нет")) }
        }
    }

    // MARK: Numbers

    private typealias Table = TableFixtures.NumbersTable
    private let list: [[TableFixtures.NumbersCell]] = [[.text("Название"), .text("ID"), .text("Пароль")], [.text("Касса"), .number(mantissa: 123_456_789, exponent: 0), .text("п")]]

    func testNumbersSheetsAndTables() throws {
        let other: [[TableFixtures.NumbersCell]] = [[.text("Name"), .text("ID")], [.text("Склад"), .text("987 654 321")]]
        let data = TableFixtures.numbers([
            ("Клиенты", [Table("Заметки", [[.text("Просто текст")]]), Table("Список", list), Table("Филиалы", other, groups: 1)]),
            ("Архив", [Table("Таблица 1", other)]),
        ])
        XCTAssertEqual(try NumbersSource.sheetNames(in: data), ["Клиенты · Заметки", "Клиенты · Список", "Клиенты · Филиалы", "Архив"])
        XCTAssertEqual(try load(data, "numbers").records.map(\.name), ["Касса"], "первая таблица с нужными колонками")
        XCTAssertEqual(try load(data, "numbers", sheet: "Клиенты · Филиалы").records.map(\.name), ["Склад"], "таблица в группе")
        XCTAssertEqual(try load(data, "numbers", sheet: "Архив").records.map(\.name), ["Склад"])
        XCTAssertEqual(try load(data, "numbers", sheet: "Архив · Таблица 1").records.count, 1)
        XCTAssertEqual(try load(data, "numbers", sheet: "Клиенты").records.map(\.name), ["Касса"], "на лист добавили таблицу после выбора")
        XCTAssertThrowsError(try load(data, "numbers", sheet: "Клиенты · Заметки")) {
            XCTAssertEqual($0 as? ConnectionsError, .missingColumns(found: ["Просто текст"]))
        }
        XCTAssertThrowsError(try load(data, "numbers", sheet: "Нет")) { XCTAssertEqual($0 as? ConnectionsError, .noSheet("Нет")) }
        let same = TableFixtures.numbers([("Л", [Table("Т", list), Table("Т", other)])])
        XCTAssertEqual(try NumbersSource.sheetNames(in: same), ["Л · Т", "Л · Т (2)"])
        XCTAssertEqual(try load(same, "numbers", sheet: "Л · Т (2)").records.map(\.name), ["Склад"])
    }

    func testNumbersCells() throws {
        var table = Table("Т", [[.text("Name"), .text("ID"), .text("Note")]])
        let cells: [(TableFixtures.NumbersCell, String)] = [
            (.rich("office@ad\u{2028}вторая\u{FFFC}"), "office@ad\nвторая"), (.bool(true), "TRUE"), (.bool(false), "FALSE"),
            (.number(mantissa: 1_234_567_890, exponent: -1), "123456789"), (.number(mantissa: 125, exponent: -2), "1.25"),
            (.number(mantissa: 5, exponent: -3), "0.005"), (.number(mantissa: 0, exponent: 0), "0"), (.number(mantissa: 12, exponent: 3), "12000"),
            (.number(mantissa: 1_234_567_890_123_456_789, exponent: 0), "1234567890123456789"),
            (.number(mantissa: 3_000_000_000_000_000_4, exponent: -17), "0.3"),
            (.date(86_400 * 365), "2002-01-01"), (.date(3_600), "2001-01-01 01:00"), (.error, ""), (.dangling, ""), (.empty, ""),
        ]
        // Пустые строки 1…9 не записаны: номера строк — как в самой таблице.
        for (i, c) in cells.enumerated() { table.rows[10 + i] = [.text("Имя"), .text("x"), c.0] }
        let rows = try NumbersSource().rows(in: TableFixtures.numbers([("Л", [table])]))
        XCTAssertEqual(rows.map(\.number), [1] + (0..<cells.count).map { 11 + $0 })
        XCTAssertEqual(rows.dropFirst().map { $0.cells.count > 2 ? $0.cells[2] : "" }, cells.map(\.1))
        // 2^113 - 1: вся мантисса занята.
        XCTAssertEqual(NumbersSource.decimalForTests(low: .max, high: 0x1_FFFF_FFFF_FFFF | 6176 << 49), "10384593717069655257060992658440191")
        XCTAssertEqual(NumbersSource.decimalForTests(low: 7, high: 1 << 63 | 6176 << 49), "-7")
    }

    func testNumbersErrors() throws {
        let parts = TableFixtures.numbersParts([("Л", [Table("Т", list)])])
        assertUnreadable(Data(), "numbers", "Это не документ Numbers")
        assertUnreadable(Data("Name;ID".utf8), "numbers", "Это не документ Numbers")
        assertUnreadable(Fixtures.xlsx(rows: Fixtures.cleanRows(2)), "numbers", "Это не документ Numbers")
        assertUnreadable(TableFixtures.zip(parts.merging([".iwpv2": Data([1])]) { $1 }), "numbers", "Файл защищён паролем")
        assertUnreadable(TableFixtures.zip(["index.apxl": Data("<x/>".utf8)]), "numbers",
                         "Документ сохранён старой версией Numbers. Откройте его в Numbers и сохраните заново")
        assertUnreadable(TableFixtures.numbers([("Л", [Table("Т", list)])], old: true), "numbers",
                         "Документ сохранён старой версией Numbers. Откройте его в Numbers и сохраните заново")
        assertUnreadable(TableFixtures.numbers([("Л", [])]), "numbers", "В документе Numbers нет таблиц")
        XCTAssertThrowsError(try load(TableFixtures.numbers([("Л", [Table("Т", list + [[.unknown]])])]), "numbers")) {
            guard case .unreadable = $0 as? ConnectionsError else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try load(TableFixtures.numbers([("Л", [Table("Т", [])])]), "numbers")) {
            XCTAssertEqual($0 as? ConnectionsError, .missingColumns(found: []))
        }
        var torn = parts
        torn["Index/Tables/Tile.iwa"] = nil
        XCTAssertThrowsError(try load(TableFixtures.zip(torn), "numbers")) {
            XCTAssertEqual($0 as? ConnectionsError, .corrupt("Повреждён документ Numbers"))
        }
    }

    func testSnappy() throws {
        // «abcd», копия 4 байта (1-байтное смещение), перекрывающаяся копия 6 байт (2-байтное), копия с 4-байтным.
        let packed: [UInt8] = [17, 3 << 2] + Array("abcd".utf8) + [0 << 2 | 1, 4, 5 << 2 | 2, 1, 0, 2 << 2 | 3, 14, 0, 0, 0]
        XCTAssertEqual(String(decoding: try IWAArchive.unpack([0, UInt8(packed.count), 0, 0] + packed), as: UTF8.self), "abcdabcdddddddabc")
        XCTAssertThrowsError(try IWAArchive.unpack([0, UInt8(packed.count), 0, 0] + packed, limit: 16)) { XCTAssertEqual($0 as? ConnectionsError, .tooLarge) }
        for bad: [UInt8] in [[1, 1, 0, 0, 0], [0, 9, 0, 0, 1], [0, 3, 0, 0, 4, 1, 9], [0, 3, 0, 0, 9, 0, 65], [0, 1, 0, 0, 0xFF], [0, 0]] {
            XCTAssertThrowsError(try IWAArchive.unpack(bad), "\(bad)")
        }
    }

    /// Документ-папка: `Index.zip` или россыпь файлов; права — 700, иначе её не открыть.
    func testNumbersPackageFolder() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("mu-numbers-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let parts = TableFixtures.numbersParts([("Л", [Table("Т", list)])])
        let zipped = dir.appendingPathComponent("a.numbers"), loose = dir.appendingPathComponent("b.numbers"), folder = dir.appendingPathComponent("c.numbers")
        for d in [zipped, loose.appendingPathComponent("Index/Tables"), folder] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        try TableFixtures.zip(parts).write(to: zipped.appendingPathComponent("Index.zip"))
        for (name, data) in parts { try data.write(to: loose.appendingPathComponent(name)) }
        for url in [zipped, loose] {
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            XCTAssertTrue(ConnectionsFilePermissions.isShared(url))
            try ConnectionsFilePermissions.restrict(url)
            XCTAssertFalse(ConnectionsFilePermissions.isShared(url))
            let snap = try ConnectionsFileStore.read(url: url, sheet: nil)
            XCTAssertEqual(snap.records.map(\.id), ["123456789"])
            XCTAssertEqual(try ConnectionsFileStore.sheetNames(url: url), ["Л"])
            XCTAssertEqual(try ConnectionsFileStore.password(for: snap.records[0], url: url, sheet: nil)?.withBytes { Array($0) }, Array("п".utf8))
        }
        XCTAssertThrowsError(try ConnectionsFileStore.read(url: folder, sheet: nil)) {
            XCTAssertEqual($0 as? ConnectionsError, .unreadable("Это не документ Numbers"))
        }
    }

    // MARK: Excel 97–2003

    func testXLSErrorsAndDisguises() throws {
        let rows = Fixtures.cleanRows(5)
        XCTAssertEqual(try load(Fixtures.xlsx(rows: rows), "xls").records.count, 5, "новая книга с расширением .xls")
        XCTAssertEqual(try load(TableFixtures.xls([("Л", rows)]), "xlsx").records.count, 5, "старая книга с расширением .xlsx")
        XCTAssertEqual(try XLSXSource.sheetNames(in: TableFixtures.xls([("Л", rows)])), ["Л"])
        assertUnreadable(TableFixtures.xls([("Л", rows)], protected: true), "xls", "Файл защищён паролем")
        assertUnreadable(TableFixtures.ole("EncryptedPackage", Data(count: 10)), "xlsx", "Файл защищён паролем")
        assertUnreadable(TableFixtures.ole("WordDocument", Data(count: 10)), "xls", "Это не книга Excel")
        assertUnreadable(Data("Name\tID".utf8), "xls", "Это не книга Excel")
        assertUnreadable(Data("\u{FEFF}\r\n<html><table></table></html>".utf8), "xls",
                         "Внутри .xls — веб-страница, а не книга. Откройте файл и сохраните его как .xlsx")
        let good = TableFixtures.xls([("Л", rows)])
        for size in stride(from: 8, to: good.count, by: 211) {
            XCTAssertThrowsError(try load(good.prefix(size), "xls"), "\(size)") { XCTAssertTrue($0 is ConnectionsError) }
        }
    }

    /// Испорченные байты — ошибка или другой список, но не падение и не зависание.
    func testDamagedBytesDoNotCrash() {
        var random = Repeatable()
        let rows = Fixtures.cleanRows(20)
        for (ext, good) in [("numbers", TableFixtures.numbers(rows: rows)), ("xls", TableFixtures.xls([("Л", rows)]))] {
            for _ in 0..<400 {
                var bad = good
                for _ in 0..<3 { bad[Int.random(in: 0..<bad.count, using: &random)] = UInt8.random(in: 0...255, using: &random) }
                do { _ = try load(bad, ext) } catch { XCTAssertTrue(error is ConnectionsError, "\(ext): \(error)") }
            }
        }
    }

    // MARK: Кривые файлы: ошибка или список, но быстро и без падения

    private func quickly<T>(_ seconds: TimeInterval = 5, line: UInt = #line, _ body: () throws -> T) rethrows -> T {
        let start = Date()
        defer { XCTAssertLessThan(Date().timeIntervalSince(start), seconds, line: line) }
        return try body()
    }

    /// Размер короткого сектора из файла: 64 — вечный цикл, 62 — переполнение.
    func testXLSMiniSectorSize() {
        for shift: UInt8 in [0, 5, 62, 64, 255] {
            var data = TableFixtures.xls([("Л", Fixtures.cleanRows(2))])
            data[32] = shift
            data.replaceSubrange(56..<60, with: [0, 0, 0xFF, 0]) // книга считается «коротким» потоком
            XCTAssertThrowsError(try quickly { try load(data, "xls") }, "\(shift)") {
                XCTAssertEqual($0 as? ConnectionsError, .corrupt("Повреждена книга Excel"))
            }
        }
    }

    func testXLSClaimedStringCount() throws {
        let data = TableFixtures.xls([("Л", Fixtures.cleanRows(5))], claimedStrings: 0xFFFF_FFFF, emptyParts: 1_000)
        XCTAssertEqual(try quickly { try load(data, "xls") }.records.count, 5)
    }

    /// Глубина групп — на фоновой очереди с её маленьким стеком, как при настоящем чтении.
    func testNumbersDeepGroups() {
        let data = TableFixtures.numbers([("Л", [Table("Т", list, groups: 10_000)])])
        let done = expectation(description: "прочитан")
        DispatchQueue(label: "test.numbers.deep").async {
            XCTAssertEqual(try? NumbersSource().load(data).records.map(\.name), ["Касса"])
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
    }

    func testNumbersRepeatedTile() {
        let data = TableFixtures.numbers([("Л", [Table("Т", list, tileCopies: 20_000)])])
        XCTAssertThrowsError(try quickly { try load(data, "numbers") }) {
            XCTAssertEqual($0 as? ConnectionsError, .corrupt("Повреждён документ Numbers"))
        }
    }

    /// Много кусков распаковываются за линейное время: при квадратичном — десятки гигабайт копирования.
    func testSnappyManyChunks() throws {
        let packed = [UInt8](TableFixtures.iwa(Data(count: 96 << 20)))
        XCTAssertEqual(try quickly(8) { try IWAArchive.unpack(packed) }.count, 96 << 20)
        XCTAssertThrowsError(try IWAArchive.unpack(packed, limit: 1 << 20)) { XCTAssertEqual($0 as? ConnectionsError, .tooLarge) }
    }

    /// Каждая часть архива в пределах, все вместе — нет.
    func testNumbersArchiveTotalSize() {
        var zip = ZipWriter()
        let part = Data(count: 32 << 20)
        for i in 0..<5 { zip.add("Index/\(i).iwa", part) }
        XCTAssertThrowsError(try quickly(20) { try load(zip.finish(), "numbers") }) { XCTAssertEqual($0 as? ConnectionsError, .tooLarge) }
    }

    func testODSManySpaces() throws {
        let cell = #"<table:table-cell office:value-type="string"><text:p>"# + String(repeating: #"<text:s text:c="1000"/>"#, count: 20_000)
            + "</text:p></table:table-cell>"
        let data = TableFixtures.ods(content: #"<table:table table:name="Л"><table:table-row>\#(cell)</table:table-row></table:table>"#)
        XCTAssertThrowsError(try quickly { try load(data, "ods") }) { XCTAssertEqual($0 as? ConnectionsError, .tooLarge) }
        XCTAssertEqual(try quickly { try ODSSource.sheetNames(in: data) }, ["Л"], "имена листов текст не собирают")
    }

    @MainActor func testSheetNamesLoadInBackground() async throws {
        let url = URL(fileURLWithPath: "/tmp/нет.numbers")
        let names = await ConnectionsFileStore.loadSheetNames(url: url) { _ in [Thread.isMainThread ? "главный" : "фон"] }
        XCTAssertEqual(names, ["фон"])
        let missing = await ConnectionsFileStore.loadSheetNames(url: url)
        XCTAssertEqual(missing, [])
    }

    /// Один битый байт не превращает UTF-8 в Windows-1251, а настоящая 1251 с «Кі», «Її» читается.
    func testCSVDamagedUTF8() throws {
        let reason = "Повреждён текст в UTF-8. Сохраните таблицу заново в формате CSV UTF-8"
        for text in ["Name;ID;Password\nA;123456789;pé\n", "Назва;ID;Пароль\nКаса;123456789;п\n", "Name;ID;Password\nA;123456789;ó\n"] {
            assertUnreadable(Data(text.utf8) + [0xFF], "csv", reason)
            assertUnreadable(Data(text.utf8) + [0xD0], "csv", reason)
        }
        let old = "Назва;ID;Пароль\nКіровоград «Її»;123456789;Кі№\n"
        let data = try XCTUnwrap(old.data(using: .windowsCP1251))
        let snap = try load(data, "csv")
        XCTAssertEqual(snap.records.map(\.name), ["Кіровоград «Її»"])
        XCTAssertEqual(try CSVSource().password(for: snap.records[0], in: data)?.withBytes { Array($0) }, Array("Кі№".utf8))
    }

    // MARK: ODS

    func testODSCells() throws {
        let content = """
            <table:table table:name="Л"><table:table-header-rows><table:table-row><table:table-cell office:value-type="string"><text:p>Name</text:p></table:table-cell>\
            <table:table-cell table:number-columns-repeated="2"/><table:table-cell office:value-type="string"><text:p>ID</text:p></table:table-cell></table:table-row></table:table-header-rows>\
            <table:table-row table:number-rows-repeated="3"><table:table-cell table:number-columns-repeated="1024"/></table:table-row>\
            <table:table-row table:number-rows-repeated="2"><table:table-cell office:value-type="string"><office:annotation><text:p>примечание</text:p></office:annotation>\
            <text:p>Кас<text:span>са</text:span><text:s text:c="2"/>1</text:p></table:table-cell><table:covered-table-cell table:number-columns-repeated="2"><text:p>скрыто</text:p></table:covered-table-cell>\
            <table:table-cell office:value-type="float" office:value="123456789"><text:p>123 456 789,00</text:p></table:table-cell>\
            <table:table-cell office:value-type="boolean" office:boolean-value="true"><text:p>ИСТИНА</text:p></table:table-cell>\
            <table:table-cell office:value-type="string" calcext:value-type="error"><text:p>#N/A</text:p></table:table-cell></table:table-row></table:table>
            """
        let rows = try ODSSource().rows(in: TableFixtures.ods(content: content))
        XCTAssertEqual(rows.map(\.number), [1, 5, 6])
        XCTAssertEqual(rows[1].cells, ["Касса  1", "", "", "123456789", "TRUE"])
        XCTAssertEqual(rows[2].cells, rows[1].cells)
        assertUnreadable(TableFixtures.ods(content: content, manifest: "<manifest:encryption-data/>"), "ods", "Файл защищён паролем")
        assertUnreadable(Data("x".utf8), "ods", "Это не таблица OpenDocument")
        assertUnreadable(Fixtures.xlsx(rows: Fixtures.cleanRows(1)), "ods", "Это не таблица OpenDocument")
    }

    // MARK: CSV

    func testCSVEncodingsAndSeparators() throws {
        let rows = [["Назва", "ID", "Пароль", "Примітка"], ["Їжак №1", "123456789", "a;b,c\"d", "две\nстроки"], ["", "", "", ""], ["Каса", "987 654 321", " п ", ""]]
        for separator in [";", ",", "\t", "|"] {
            let text = TableFixtures.csv(rows: rows, separator: separator)
            let encoded: [(String, Data?)] = [("utf8", Data(text.utf8)), ("bom", Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)),
                                              ("utf16", text.data(using: .utf16)), ("cp1251", text.data(using: .windowsCP1251))]
            for (name, data) in encoded {
                let snap = try load(XCTUnwrap(data), "csv")
                XCTAssertEqual(snap.records.map(\.name), ["Їжак №1", "Каса"], "\(name) \(separator)")
                XCTAssertEqual(snap.records.map(\.sourceRow), [2, 4], "\(name) \(separator)")
                let password = try CSVSource().password(for: snap.records[0], in: XCTUnwrap(data))
                XCTAssertEqual(password?.withBytes { Array($0) }, Array("a;b,c\"d".utf8), "\(name) \(separator)")
            }
        }
        let hinted = try load(Data("sep=,\r\nName,ID\r\nA;B,123456789".utf8), "csv")
        XCTAssertEqual(hinted.records.map(\.name), ["A;B"])
        XCTAssertEqual(hinted.records.map(\.sourceRow), [3])
    }

    func testCSVErrors() {
        assertUnreadable(Data([0x50, 0x4B, 3, 4, 0, 0]), "csv", "Это не текстовая таблица")
        assertUnreadable(Data("Name;ID;Пароль\nA;123456789;\"abc\nB;987654321;x\n".utf8), "csv", "В строке 2 не закрыта кавычка")
        XCTAssertThrowsError(try load(Data(), "csv")) { XCTAssertEqual($0 as? ConnectionsError, .missingColumns(found: [])) }
        XCTAssertThrowsError(try load(Data("Город,Улица\nA,B".utf8), "csv")) {
            XCTAssertEqual($0 as? ConnectionsError, .missingColumns(found: ["Город", "Улица"]))
        }
        // Кавычка посреди пароля — обычный знак.
        XCTAssertEqual(try CSVSource().rows(in: Data("Name;ID\nA\"B;1".utf8)).last?.cells, ["A\"B", "1"])
    }

    /// Причина ошибки и код журнала не содержат данных таблицы.
    func testErrorsDoNotLeakCells() {
        let secret = "СекретныйПароль"
        do { _ = try load(Data("Name;ID;Пароль\nA;1;\"\(secret)".utf8), "csv"); XCTFail("нет ошибки") } catch {
            XCTAssertFalse("\(error)".contains(secret))
            XCTAssertEqual((error as? ConnectionsError)?.code, .unreadable)
        }
    }
}
