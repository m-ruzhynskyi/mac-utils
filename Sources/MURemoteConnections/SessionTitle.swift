import Foundation

/// Какое подключение называет заголовок окна сеанса. Строже, чем у обычного подключения: здесь по заголовку решается,
/// чей пароль уйдёт, поэтому похожее — не совпадение.
public enum SessionTitle {
    public enum Relation: Equatable, Sendable {
        /// Заголовок содержит именно этот ID или алиас.
        case exact
        /// Похоже, но не наверняка (к цифрам ID прилипли другие).
        case similar
        /// Заголовок называет другой ID.
        case other
        /// Подключение не названо.
        case unnamed
    }

    /// Чьё это окно.
    public enum Match: Equatable, Sendable {
        case one(ConnectionRecord)
        /// Не ясно — спросить. `query` — ID для поиска, если записей с ним несколько.
        case ask(query: String)
        /// Заголовок называет ID, которого в файле нет.
        case notInFile
    }

    /// Можно ли вводить пароль записи в окно с таким заголовком.
    public enum Permission: Equatable, Sendable {
        /// Заголовок называет именно её.
        case granted
        /// Наверняка не ясно — человек подтверждает, видя название записи и заголовок окна.
        case askFirst
        /// Заголовок называет другое подключение.
        case refused
    }

    /// Группы цифр, разделённые одиночными пробелами или дефисами: «Сеанс 123 456 789» → [["123", "456", "789"]].
    private static func digitRuns(_ title: String) -> [[String]] {
        let spaces: Set<Character> = [" ", "\u{00A0}", "\u{2009}", "\u{202F}", "-", "\u{2011}"]
        var runs: [[String]] = []
        var groups: [String] = []
        var gap = 0
        for c in title {
            if c.isASCII, c.isNumber {
                if groups.isEmpty || gap > 0 { groups.append("") }
                groups[groups.count - 1].append(c)
                gap = 0
            } else if spaces.contains(c), gap == 0, !groups.isEmpty {
                gap = 1
            } else {
                if !groups.isEmpty { runs.append(groups) }
                groups = []
                gap = 0
            }
        }
        if !groups.isEmpty { runs.append(groups) }
        return runs
    }

    /// Все ID (9–10 цифр) в заголовке.
    private static func ids(_ title: String) -> Set<String> {
        Set(digitRuns(title).map { $0.joined() }.filter { (9...10).contains($0.count) })
    }

    /// Все алиасы `имя@ad` в заголовке.
    private static func aliases(_ title: String) -> Set<String> {
        let word: (Character) -> Bool = { $0.isLetter || $0.isNumber || "._-@".contains($0) }
        return Set(title.lowercased().split { !word($0) }.map(String.init).filter { w in
            let parts = w.split(separator: "@", omittingEmptySubsequences: false)
            return parts.count == 2 && parts.allSatisfy { !$0.isEmpty }
        })
    }

    /// Заголовок называет хоть какое-то подключение: у главного окна программы ID и алиаса в нём нет.
    static func namesConnection(_ title: String) -> Bool { !ids(title).isEmpty || !aliases(title).isEmpty }

    /// В заголовке только название программы (и версия) или ничего.
    static func isOnlyProgramName(_ title: String, _ program: RemoteProgram) -> Bool {
        !title.lowercased().replacingOccurrences(of: program.title.lowercased(), with: "").contains(where: \.isLetter)
            && !namesConnection(title)
    }

    public static func relation(of title: String, to record: ConnectionRecord) -> Relation {
        let ids = ids(title), aliases = aliases(title)
        let id = record.id.lowercased()
        // Кроме своего названо ещё одно подключение (имя окна может задавать та сторона) — уже не наверняка.
        if ids.contains(id) || aliases.contains(id) { return ids.count + aliases.count == 1 ? .exact : .similar }
        if record.isAlias {
            if !aliases.isEmpty { return .other }
            // Программа может показывать компьютер с алиасом под его цифровым ID.
            return ids.isEmpty ? .unnamed : .similar
        }
        for groups in digitRuns(title) {
            for from in groups.indices {
                for to in from..<groups.count where groups[from...to].joined() == id { return .similar }
            }
        }
        if !ids.isEmpty { return .other }
        return aliases.isEmpty ? .unnamed : .similar
    }

    /// `records` — весь список: заголовок, который точно называет другую его запись, — отказ, а не вопрос.
    public static func permission(_ title: String, program: RemoteProgram, record: ConnectionRecord,
                                  among records: [ConnectionRecord]) -> Permission {
        guard fits(record, program) else { return .refused }
        switch relation(of: title, to: record) {
        case .exact: return .granted
        case .other: return .refused
        case .similar, .unnamed:
            return records.contains { $0.id != record.id && fits($0, program) && relation(of: title, to: $0) == .exact }
                ? .refused : .askFirst
        }
    }

    /// Записи этой программы: RDP, VPN и «Другое» здесь ни при чём; без программы — подходит любая.
    static func fits(_ record: ConnectionRecord, _ program: RemoteProgram) -> Bool {
        guard record.method == nil, !record.id.isEmpty else { return false }
        return (record.program ?? (record.isAlias ? .anyDesk : program)) == program
    }

    public static func match(_ title: String, program: RemoteProgram, records: [ConnectionRecord]) -> Match {
        let own = records.filter { fits($0, program) }
        let relations = own.map { ($0, relation(of: title, to: $0)) }
        let exact = relations.filter { $0.1 == .exact }.map(\.0)
        if exact.count == 1 { return .one(exact[0]) }
        // Один ID в нескольких строках — выбрать среди них; разные ID в одном заголовке — среди всех.
        if exact.count > 1 { return .ask(query: Set(exact.map(\.id)).count == 1 ? exact[0].id : "") }
        // Записи по алиасу программа может показывать под цифровым ID — тогда «нет в файле» не утверждаем.
        if !own.isEmpty, relations.allSatisfy({ $0.1 == .other }) { return .notInFile }
        return .ask(query: "")
    }
}
