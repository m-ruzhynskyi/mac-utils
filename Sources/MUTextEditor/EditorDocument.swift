import CryptoKit
import Foundation
import MUCore

/// Язык подсветки вкладки (меню «Синтаксис»).
package enum EditorLanguage: String, CaseIterable, Codable {
    case rtf, json, xml, plain

    package var title: String {
        switch self {
        case .rtf: return "RTF"
        case .json: return "JSON"
        case .xml: return "XML / HTML"
        case .plain: return L("Обычный текст")
        }
    }

    /// Коротко — для строки состояния.
    package var short: String {
        switch self {
        case .rtf: return "RTF"
        case .json: return "JSON"
        case .xml: return "XML"
        case .plain: return L("Текст")
        }
    }

    /// По расширению, а для остальных — по первым байтам (`{\rtf` → RTF).
    package static func detect(url: URL?, head: Data) -> EditorLanguage {
        switch url?.pathExtension.lowercased() ?? "" {
        case "frm", "rtf": return .rtf
        case "json": return .json
        case "xml", "html", "htm", "xhtml", "plist", "svg": return .xml
        default: break
        }
        var bytes = head.prefix(64)[...]
        for bom in [TextEncoding.bomUTF8, TextEncoding.bomUTF16LE, TextEncoding.bomUTF16BE] where bytes.starts(with: bom) {
            bytes = bytes.dropFirst(bom.count)
        }
        let start = String(decoding: bytes.drop { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }.prefix(8), as: UTF8.self)
        if start.hasPrefix("{\\rtf") { return .rtf }
        if start.hasPrefix("<?xml") || start.hasPrefix("<!") || start.hasPrefix("<html") { return .xml }
        return .plain
    }
}

/// Отпечаток файла на диске: размер, время изменения и SHA-256 первых 64 КБ. Меняется — файл изменили снаружи.
package struct FileStamp: Codable, Equatable {
    package let size: Int
    package let modified: Date
    package let headHash: String

    package init(size: Int, modified: Date, headHash: String) {
        self.size = size
        self.modified = modified
        self.headHash = headHash
    }

    package init?(url link: URL) {
        // По символической ссылке — отпечаток самого файла, а не ссылки.
        let url = link.resolvingSymlinksInPath()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.intValue,
              let modified = attributes[.modificationDate] as? Date,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 64 * 1024)) ?? Data()
        self.init(size: size, modified: modified, headHash: Self.hash(head))
    }

    package static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Перевод строки документа: один вид или смешанные (нормализуются только по явной команде).
package enum LineEndingMode: Equatable {
    case single(LineEnding)
    case mixed

    package var title: String {
        switch self {
        case .single(let ending): return ending.title
        case .mixed: return L("Смешанные")
        }
    }

    package static func of(_ text: NSString, default fallback: LineEnding) -> LineEndingMode {
        let counts = LineEnding.count(in: text)
        if counts.isMixed { return .mixed }
        return .single(counts.dominant ?? fallback)
    }

    package static func of(_ text: String, default fallback: LineEnding) -> LineEndingMode { of(text as NSString, default: fallback) }
}

/// Документ редактора без UI: байты с диска, кодировка, перевод строки и правило сохранения.
/// Главное: открыть и сохранить без правок — те же байты (пишутся исходные).
package struct EditorDocument {
    package var url: URL?
    /// Байты, из которых получен текст (с диска или из «Открыть заново в…»).
    package private(set) var original: Data
    /// Текст сразу после чтения `original` в `decodedEncoding`.
    package private(set) var decodedText: String
    package private(set) var decodedEncoding: TextEncoding
    /// Байты не подошли кодировке («Открыть заново в UTF-8» у cp1252): показаны знаком �.
    package private(set) var lossyDecode = false
    /// UTF-16: писать BOM. Файл, открытый в UTF-16 без BOM («Открыть заново в…»), и сохраняется без него;
    /// новый и «Преобразовать в UTF-16» — с BOM.
    package var utf16BOM = true
    /// Кодировка при сохранении («Преобразовать в…» меняет только её).
    package var encoding: TextEncoding
    /// Откуда взялась кодировка — показывает меню «Кодировка».
    package var reason: TextEncoding.Reason
    package var language: EditorLanguage
    package var fileStamp: FileStamp?

    /// Новый документ: пустой текст в кодировке по умолчанию.
    package init(newWith encoding: TextEncoding = .utf8) {
        url = nil
        original = Data()
        decodedText = ""
        decodedEncoding = encoding
        self.encoding = encoding
        reason = .fallback
        language = .plain
    }

    /// Открыть байты: автоопределение кодировки (BOM → UTF-8 → `\ansicpgNNNN` → Windows-1252; словарь `.dsl` — ещё по языку
    /// заголовка, `TextEncoding.detectDSL`).
    package init(data: Data, url: URL? = nil) {
        let detected = url?.pathExtension.lowercased() == "dsl" ? TextEncoding.detectDSL(data) : TextEncoding.detect(data)
        self.url = url
        original = data
        decodedEncoding = detected.encoding
        encoding = detected.encoding
        reason = detected.reason
        // Автоопределение выбирает только кодировку, которая читает эти байты.
        decodedText = detected.encoding.decode(data) ?? ""
        language = EditorLanguage.detect(url: url, head: data.prefix(64))
        fileStamp = url.flatMap(FileStamp.init(url:))
    }

    package enum OpenError: LocalizedError {
        case notRegularFile(String)

        package var errorDescription: String? {
            switch self {
            case .notRegularFile(let reason): return L("Открываются только обычные файлы: %@.", reason)
            }
        }
    }

    /// Читает только обычный файл: устройство (`/dev/zero`) или канал читались бы бесконечно.
    package static func open(_ url: URL) throws -> EditorDocument {
        let values = try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true else { throw OpenError.notRegularFile(L("это не обычный файл")) }
        let data = try Data(contentsOf: url)
        return EditorDocument(data: data, url: url)
    }

    package var title: String { url?.lastPathComponent ?? L("Без имени") }

    /// Сменили кодировку «Преобразовать в…» — сохранение даст другие байты.
    package var isConverted: Bool { encoding != decodedEncoding }

    /// «Открыть заново в…»: те же байты в другой кодировке. Неподходящие байты (неверный UTF-8) показываются знаком �
    /// и отмечаются `lossyDecode`; пока текст не правили, сохраняются исходные байты.
    package mutating func reinterpret(as newEncoding: TextEncoding) {
        if let text = newEncoding.decode(original) {
            decodedText = text
            lossyDecode = false
        } else {
            decodedText = newEncoding.lossyDecode(original)
            lossyDecode = true
        }
        decodedEncoding = newEncoding
        encoding = newEncoding
        reason = .manual
        switch newEncoding {
        case .utf16LE: utf16BOM = original.starts(with: TextEncoding.bomUTF16LE)
        case .utf16BE: utf16BOM = original.starts(with: TextEncoding.bomUTF16BE)
        default: utf16BOM = true
        }
    }

    package enum SaveError: LocalizedError, Equatable {
        case unrepresentable([Character])

        package var errorDescription: String? {
            switch self {
            case .unrepresentable(let characters):
                return L("Символов нет в выбранной кодировке: %@", characters.map(String.init).joined(separator: " "))
            }
        }
    }

    /// Байты для записи. Текст тот же, что прочитан, и кодировка не менялась — исходные байты (BOM, смешанные
    /// переводы строк и неопределённые байты не трогаются). `lossy` — заменить непредставимые символы на «?».
    package func data(for text: String, lossy: Bool = false) throws -> Data {
        // Сравнение побуквенное (`NSString`): у `String` «é» и «e + ◌́» равны, а байты у них разные.
        if encoding == decodedEncoding, (text as NSString).isEqual(to: decodedText) { return original }
        if let data = encoding.encode(text, utf16BOM: utf16BOM) { return data }
        guard lossy else { throw SaveError.unrepresentable(encoding.unrepresentable(in: text)) }
        return encoding.lossyEncode(text)
    }

    /// После записи: записанные байты становятся исходными.
    package mutating func didSave(_ data: Data, text: String, to url: URL) {
        self.url = url
        original = data
        decodedText = text
        decodedEncoding = encoding
        lossyDecode = false
        fileStamp = FileStamp(url: url)
    }

    /// Файл изменили снаружи (размер, время или начало файла).
    package var isChangedOnDisk: Bool {
        guard let url, let stamp = fileStamp, let now = FileStamp(url: url) else { return false }
        return now != stamp
    }
}

extension TextEncoding {
    /// Чтение с заменой неподходящих байтов на U+FFFD (для «Открыть заново в…» с неверным UTF-8 или UTF-16).
    package func lossyDecode(_ data: Data) -> String {
        if let text = decode(data) { return text }
        switch self {
        case .utf16LE, .utf16BE:
            let bom = self == .utf16LE ? Self.bomUTF16LE : Self.bomUTF16BE
            let bytes = Array(data.starts(with: bom) ? data.dropFirst(2) : data[...])
            let units = stride(from: 0, to: bytes.count - 1, by: 2).map { i -> UInt16 in
                let a = UInt16(bytes[i]), b = UInt16(bytes[i + 1])
                return self == .utf16LE ? a | b << 8 : a << 8 | b
            }
            // Лишний байт в конце — тоже замена.
            return String(decoding: units, as: UTF16.self) + (bytes.count % 2 == 1 ? "\u{FFFD}" : "")
        default:
            let bytes = self == .utf8BOM && data.starts(with: Self.bomUTF8) ? data.dropFirst(3) : data[...]
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    /// Запись с заменой непредставимых символов на «?» (только после согласия пользователя).
    package func lossyEncode(_ text: String) -> Data {
        if let data = encode(text) { return data }
        guard let table = SingleByteTable.table(for: self) else { return Data(text.utf8) }
        return Data(text.unicodeScalars.map { table.byte(for: $0.value) ?? 0x3F })
    }
}
