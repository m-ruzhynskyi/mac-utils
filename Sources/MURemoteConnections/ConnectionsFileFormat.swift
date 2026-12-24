import Foundation

/// Форматы файла подключений: таблицы (Excel, Numbers, OpenDocument, текстовые) и свой .xml.
/// Один список для чтения, окна выбора файла и перетаскивания.
public enum ConnectionsFileFormat: String, CaseIterable, Sendable {
    case xlsx, xlsm, xls, numbers, ods, csv, tsv, xml

    public init?(_ url: URL) { self.init(fileExtension: url.pathExtension) }

    init?(fileExtension: String) { self.init(rawValue: fileExtension.lowercased()) }

    /// В файле бывает несколько листов (в Numbers — ещё и таблиц на листе).
    public var hasSheets: Bool {
        switch self {
        case .xlsx, .xlsm, .xls, .numbers, .ods: return true
        case .csv, .tsv, .xml: return false
        }
    }

    /// Книга Excel: править её — в Excel.
    public var isExcel: Bool { self == .xlsx || self == .xlsm || self == .xls }

    /// «.xlsx, .xlsm, …» — для сообщений.
    public static var list: String { allCases.map { "." + $0.rawValue }.joined(separator: ", ") }

    func source(sheet: String?) -> ConnectionsSource {
        switch self {
        case .xlsx, .xlsm: return XLSXSource(sheet: sheet)
        case .xls: return XLSSource(sheet: sheet)
        case .numbers: return NumbersSource(sheet: sheet)
        case .ods: return ODSSource(sheet: sheet)
        case .csv, .tsv: return CSVSource()
        case .xml: return XMLSource()
        }
    }

    func sheetNames(in data: Data) throws -> [String] {
        switch self {
        case .xlsx, .xlsm: return try XLSXSource.sheetNames(in: data)
        case .xls: return try XLSSource.sheetNames(in: data)
        case .numbers: return try NumbersSource.sheetNames(in: data)
        case .ods: return try ODSSource.sheetNames(in: data)
        case .csv, .tsv, .xml: return []
        }
    }
}
