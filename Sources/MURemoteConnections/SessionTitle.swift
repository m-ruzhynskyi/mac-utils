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

    /// Группы цифр, разделённые одиночными пробелами: «Сеанс 123 456 789» → [["123", "456", "789"]].
    private static func digitRuns(_ title: String) -> [[String]] {
        let spaces: Set<Character> = [" ", "\u{00A0}", "\u{2009}", "\u{202F}"]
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

    private static func names(_ title: String, alias: String) -> Bool {
        let word: (Character) -> Bool = { $0.isLetter || $0.isNumber || "._-@".contains($0) }
        return title.lowercased().split { !word($0) }.contains { $0 == alias }
    }

    public static func relation(of title: String, to record: ConnectionRecord) -> Relation {
        if record.isAlias { return names(title, alias: record.id.lowercased()) ? .exact : .unnamed }
        let runs = digitRuns(title)
        let whole = runs.map { $0.joined() }
        if whole.contains(record.id) { return .exact }
        for groups in runs {
            for from in groups.indices {
                for to in from..<groups.count where groups[from...to].joined() == record.id { return .similar }
            }
        }
        return whole.contains { (9...10).contains($0.count) } ? .other : .unnamed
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
        let numeric = relations.filter { !$0.0.isAlias }.map(\.1)
        if !own.isEmpty, numeric.count == own.count, numeric.allSatisfy({ $0 == .other }) { return .notInFile }
        return .ask(query: "")
    }
}
