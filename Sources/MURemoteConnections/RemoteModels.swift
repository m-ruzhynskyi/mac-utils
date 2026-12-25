import Foundation

/// Программа удалённого доступа, через которую открывается запись.
public enum RemoteProgram: String, Codable, CaseIterable, Sendable {
    case anyDesk
    case teamViewer

    public var bundleID: String {
        switch self {
        case .anyDesk: return "com.philandro.anydesk"
        case .teamViewer: return "com.teamviewer.TeamViewer"
        }
    }

    /// Team ID подписи разработчика: ввод пароля только в программу, подписанную им (сверено с AnyDesk 9.8
    /// и TeamViewer 15.82: `codesign -dv`).
    public var teamID: String {
        switch self {
        case .anyDesk: return "KHRWM533LU"
        case .teamViewer: return "H7UGFBUGV6"
        }
    }

    /// Требование к подписи работающей программы — одним целым: выдана Apple этому разработчику именно для этой программы.
    public var signatureRequirement: String {
        "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"\(teamID)\""
    }

    public var title: String {
        switch self {
        case .anyDesk: return "AnyDesk"
        case .teamViewer: return "TeamViewer"
        }
    }

    /// Ссылка, которая открывает подключение без пароля. AnyDesk: `anydesk:<ID или алиас>` (документирована с 6.3.1).
    /// TeamViewer: `teamviewer10://control?device=<ID>` — официально не документирована; схема `teamviewer10`
    /// зарегистрирована в Info.plist TeamViewer 15, обработчик `control` с параметром `device` есть в самой программе.
    /// Пароль в ссылке не передаём никогда (у TeamViewer есть параметр `password` — он попал бы в журналы системы).
    /// ID уже нормализован (цифры или алиас из латиницы, цифр и `._-@`), экранировать нечего.
    public func connectURL(id: String) -> URL? {
        switch self {
        case .anyDesk: return URL(string: "anydesk:\(id)")
        case .teamViewer: return id.contains("@") ? nil : URL(string: "teamviewer10://control?device=\(id)")
        }
    }

    /// Страница загрузки программы (для ошибки «не установлена»).
    public var downloadURL: URL {
        switch self {
        case .anyDesk: return URL(string: "https://anydesk.com/download")!
        case .teamViewer: return URL(string: "https://www.teamviewer.com/download/")!
        }
    }

    /// Поддерживает ли программа алиасы вида `имя@ad`.
    public var supportsAliases: Bool { self == .anyDesk }

    private static let names: [String: RemoteProgram] = [
        "anydesk": .anyDesk, "ad": .anyDesk, "энидеск": .anyDesk, "анидеск": .anyDesk, "енідеск": .anyDesk,
        "teamviewer": .teamViewer, "tv": .teamViewer, "тимвьюер": .teamViewer, "тимвьювер": .teamViewer,
        "тімвюер": .teamViewer, "тімвювер": .teamViewer,
    ]

    /// Значение ячейки «Программа» → программа. Регистр, пробелы и знаки не важны; nil — не распознано.
    public static func parse(_ raw: String) -> RemoteProgram? {
        names[ConnectionHeaders.key(raw)]
    }
}

/// Записи не через AnyDesk/TeamViewer: удалённый рабочий стол, только VPN, другое (телефон и т. п.).
/// У них ID может быть пустым; для RDP в ID — адрес компьютера.
public enum ConnectionMethod: String, Codable, CaseIterable, Sendable {
    case rdp, vpn, other

    public var title: String {
        switch self {
        case .rdp: return "RDP"
        case .vpn: return "VPN"
        case .other: return L("Другое")
        }
    }

    private static let names: [String: ConnectionMethod] = [
        "rdp": .rdp, "рдп": .rdp, "remotedesktop": .rdp, "mstsc": .rdp, "windowsapp": .rdp,
        "vpn": .vpn, "впн": .vpn,
        "другое": .other, "другие": .other, "інше": .other, "other": .other, "прочее": .other, "иное": .other,
        "телефон": .other, "phone": .other,
    ]

    public static func parse(_ raw: String) -> ConnectionMethod? {
        names[ConnectionHeaders.key(raw)]
    }
}

/// Запись о подключении в памяти. Пароля здесь нет и быть не должно:
/// он читается из файла в момент подключения (`ConnectionsFileStore.password(for:)`).
public struct ConnectionRecord: Equatable, Identifiable, Sendable {
    /// Номер строки листа (XLSX) или строка файла (XML), на которой запись начинается.
    public let sourceRow: Int
    public let name: String
    /// Нормализованный ID: 9–10 цифр или алиас в нижнем регистре.
    public let id: String
    public let group: String
    public let tags: [String]
    public let note: String
    /// nil — в файле программа не указана: берётся программа по умолчанию из настроек.
    public let program: RemoteProgram?
    public let hasPassword: Bool
    /// RDP, VPN или «Другое» вместо AnyDesk/TeamViewer; тогда `program` — nil, ID может быть пустым.
    public let method: ConnectionMethod?
    /// Логин учётки Windows (не секрет: показывается в строке).
    public let account: String
    public let hasAccountPassword: Bool
    /// Сколько строк в «Доступе» — самого текста в памяти нет.
    public let accessLines: Int
    /// В «Контактах» что-то есть (сам текст — только в карточке, по запросу).
    public let hasContacts: Bool

    public init(sourceRow: Int, name: String, id: String, group: String = "", tags: [String] = [],
                note: String = "", program: RemoteProgram? = nil, hasPassword: Bool = false,
                method: ConnectionMethod? = nil, account: String = "", hasAccountPassword: Bool = false, accessLines: Int = 0,
                hasContacts: Bool = false) {
        self.sourceRow = sourceRow
        self.name = name
        self.id = id
        self.group = group
        self.tags = tags
        self.note = note
        self.program = method == nil ? program : nil
        self.hasPassword = hasPassword
        self.method = method
        self.account = account
        self.hasAccountPassword = hasAccountPassword
        self.accessLines = accessLines
        self.hasContacts = hasContacts
    }

    /// Нужен VPN: программа «VPN» или метка VPN.
    public var needsVPN: Bool { method == .vpn || tags.contains { ConnectionTag.key($0) == ConnectionTag.vpn } }
    /// Подключение через удалённый рабочий стол: программа «RDP» или метка RDP.
    public var usesRDP: Bool { method == .rdp || tags.contains { ConnectionTag.key($0) == ConnectionTag.rdp } }
    /// Метки для показа: без VPN и RDP — они значками.
    public var labels: [String] { tags.filter { !ConnectionTag.isBadge($0) } }

    /// Уникален в списке: один и тот же ID может встретиться дважды (дубликат показываются оба).
    public var identity: String { "\(sourceRow):\(id)" }

    /// Ключ избранного и недавних — нормализованный ID (номер строки меняется при правке файла); без ID — название.
    public var favoriteKey: String { id.isEmpty ? "name:" + name : id }

    public var isAlias: Bool { id.contains("@") }

    /// Программа для подключения: из файла, иначе алиас — AnyDesk, иначе программа по умолчанию.
    /// У записей RDP/VPN/«Другое» не используется (`method`).
    public func program(default fallback: RemoteProgram) -> RemoteProgram {
        program ?? (isAlias ? .anyDesk : fallback)
    }
}

// MARK: - Диагностика

public struct SkippedRow: Equatable, Sendable {
    public enum Reason: String, Equatable, Sendable {
        case missingName
        case missingID
        case invalidID
        case unknownProgram
        /// Алиас `имя@ad` у программы, которая алиасов не знает (TeamViewer).
        case aliasNotSupported
    }
    public let row: Int
    public let reason: Reason
    /// Что было в ячейке (ID или программа) — показывается в меню, в журнал не пишется.
    public let value: String
}

public struct DuplicateGroup: Equatable, Sendable {
    public let id: String
    public let rows: [Int]
    public let names: [String]
}

/// Колонка XLSX (или тег XML) и поле, которому она соответствует.
public struct MatchedColumn: Equatable, Sendable {
    public let title: String
    public let field: ConnectionField
    /// Номер колонки листа с нуля (XLSX); у XML — nil.
    public let column: Int?

    /// Буква колонки («A», «AB»); у XML — nil.
    public var columnLetter: String? {
        guard var n = column.map({ $0 + 1 }) else { return nil }
        var s = ""
        while n > 0 {
            let r = (n - 1) % 26
            s = String(UnicodeScalar(UInt8(65 + r))) + s
            n = (n - 1) / 26
        }
        return s
    }
}

/// Итог проверки файла. Всё показывается в меню подключений, отдельного окна нет.
public struct ConnectionsDiagnostics: Equatable, Sendable {
    public var loaded = 0
    public var withPassword = 0
    public var columns: [MatchedColumn] = []
    public var skipped: [SkippedRow] = []
    public var duplicates: [DuplicateGroup] = []
    public var unrecognizedColumns: [String] = []
    /// Строки, где ID записан как 1.23E+08 и цифры могли потеряться.
    public var lossyIDRows: [Int] = []
    /// Строки без программы в файле, где встречаются и AnyDesk, и TeamViewer: возьмётся программа по умолчанию.
    public var ambiguousProgramRows: [Int] = []

    public init() {}

    /// Сколько записей повторяют ID, уже встретившийся выше.
    public var duplicateCount: Int { duplicates.reduce(0) { $0 + $1.rows.count - 1 } }

    /// Чисто: показывается только «Загружено N».
    public var isClean: Bool {
        skipped.isEmpty && duplicates.isEmpty && unrecognizedColumns.isEmpty
            && lossyIDRows.isEmpty && ambiguousProgramRows.isEmpty
    }
}

public struct ConnectionsSnapshot: Equatable, Sendable {
    public var records: [ConnectionRecord]
    public var diagnostics: ConnectionsDiagnostics

    public init(records: [ConnectionRecord] = [], diagnostics: ConnectionsDiagnostics = ConnectionsDiagnostics()) {
        self.records = records
        self.diagnostics = diagnostics
    }
}

// MARK: - Ошибки

public enum ConnectionsError: Error, Equatable, Sendable {
    case noFile
    case unavailable
    case cloudNotDownloaded
    /// Файл занят или недописан (Excel сохраняет): стоит повторить.
    case locked
    case unsupportedType
    case tooLarge
    case noSheet(String)
    /// Нет обязательных колонок: в ошибке — заголовки, которые нашлись, чтобы пользователь увидел, что не так.
    case missingColumns(found: [String])
    case corrupt(String)
    /// Файл цел, но прочитать его нельзя (пароль на открытие, старая версия, внутри другой формат): причина для пользователя.
    case unreadable(String)

    /// Код для журнала: без имён листов, заголовков и причин из файла.
    public enum Code: String, Sendable {
        case noFile, unavailable, cloud, locked, type, tooLarge, noSheet, missingColumns, corrupt, unreadable
    }

    public var code: Code {
        switch self {
        case .noFile: return .noFile
        case .unavailable: return .unavailable
        case .cloudNotDownloaded: return .cloud
        case .locked: return .locked
        case .unsupportedType: return .type
        case .tooLarge: return .tooLarge
        case .noSheet: return .noSheet
        case .missingColumns: return .missingColumns
        case .corrupt: return .corrupt
        case .unreadable: return .unreadable
        }
    }
}
