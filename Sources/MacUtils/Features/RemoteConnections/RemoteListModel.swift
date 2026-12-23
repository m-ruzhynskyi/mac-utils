import MURemoteConnections
import SwiftUI
import MUCore
import MUDesign
import MUTextEditor

/// Состояние списка для вкладки и палитры: запрос, фильтр по программе, выбранная строка.
@MainActor
final class RemoteListModel: ObservableObject {
    @Published var query = "" { didSet { if query != oldValue { selection = 0 } } }
    @Published var filter: ProgramFilter = .all { didSet { if filter != oldValue { selection = 0 } } }
    /// Выбранные метки (ключи `ConnectionTag.key`): записи со всеми ими.
    @Published var tags: Set<String> = [] { didSet { if tags != oldValue { selection = 0 } } }
    /// Номер выбранной строки. Сама строка — в `anchor`: список над ней может вырасти.
    @Published var selection = 0 { didSet { anchor = nil } }
    /// Выбранная стрелками или мышью строка: звезда, «Недавние» и перечитанный файл сдвигают номера, а выбор остаётся
    /// на том же компьютере — иначе ↩ подключил бы к соседнему.
    private var anchor: ConnectionRow?
    /// Палитра закрывается перед подключением: не держит фокус, когда программа выходит вперёд.
    var beforeConnect: (() -> Void)?
    /// Палитра сама подробностей не показывает — отдаёт их вкладке «Удалённые». nil — вкладка и есть.
    var openDetails: ((ConnectionRecord) -> Void)?
    /// Палитра открыта, чтобы выбрать запись, а не подключиться («Ввести пароль админа»).
    @Published var onPick: ((ConnectionRecord) -> Void)?
    /// Программа открытого сеанса при выборе: строки без программы относятся и к ней, что бы ни стояло в настройках.
    var pickProgram: RemoteProgram?
    /// Программа для строк, где она не указана.
    var assumedProgram: RemoteProgram { pickProgram ?? center.defaultProgram }
    /// Что делает ↩, двойной щелчок и первый пункт меню строки.
    var primaryActionTitle: String { onPick == nil ? L("Подключиться") : L("Ввести пароль админа") }

    let center: RemoteConnectionsCenter

    init(center: RemoteConnectionsCenter? = nil) { self.center = center ?? .shared }

    var listing: ConnectionListing { center.listing(query: query, filter: filter, tags: tags, assuming: pickProgram) }

    func selectedRow(in listing: ConnectionListing) -> ConnectionRow? {
        let rows = listing.rows
        return index(in: rows).map { rows[$0] }
    }

    private func index(in rows: [ConnectionRow]) -> Int? {
        guard !rows.isEmpty else { return nil }
        if let anchor {
            // Та же запись: номер строки файла мог поменяться, ID и название — нет.
            let same = { (row: ConnectionRow) in
                row.record.id == anchor.record.id && row.record.name == anchor.record.name
            }
            if let i = rows.firstIndex(where: { $0.id == anchor.id && same($0) })
                ?? rows.firstIndex(where: { $0.sectionID == anchor.sectionID && same($0) })
                ?? rows.firstIndex(where: same) { return i }
        }
        return min(max(selection, 0), rows.count - 1)
    }

    private func choose(_ i: Int, in rows: [ConnectionRow]) {
        selection = i
        anchor = rows[i]
    }

    func move(_ delta: Int) {
        let rows = listing.rows
        guard let i = index(in: rows) else { return }
        choose((i + delta + rows.count) % rows.count, in: rows)
    }

    func select(_ row: ConnectionRow) {
        let rows = listing.rows
        if let i = rows.firstIndex(of: row) { choose(i, in: rows) }
    }

    /// Подробности записи: во вкладке — вместо списка, из палитры — открыв вкладку.
    func showDetails(_ record: ConnectionRecord) {
        if let openDetails { openDetails(record) } else { center.detailsRecord = record }
    }

    /// Чипы — только программа подключения: «Все», AnyDesk, TeamViewer и — если такие записи есть — «Другое»
    /// (RDP, VPN и записи не через программу; значки VPN/RDP остаются в строке).
    func filters(_ counts: [ProgramFilter: Int]) -> [ProgramFilter] {
        [.all] + RemoteProgram.allCases.map { .program($0) } + [ProgramFilter.other].filter { (counts[$0] ?? 0) > 0 || filter == $0 }
    }

    /// ⇥ в палитре: Все → AnyDesk → TeamViewer (→ Другое) → Все.
    func cycleFilter() {
        let order = filters(listing.counts)
        filter = order[((order.firstIndex(of: filter) ?? 0) + 1) % order.count]
    }

    /// Подключиться к выбранной строке; `withPassword: false` — ⌘↩, без ввода пароля. false — выбрать нечего.
    @discardableResult
    func connectSelected(withPassword: Bool = true) -> Bool {
        guard let row = selectedRow(in: listing) else { return false }
        if let onPick {
            if withPassword { onPick(row.record) }
            return true
        }
        beforeConnect?()
        if RemoteConnectionsCenter.opensDetails(row.record) { showDetails(row.record) }
        else { center.connect(row.record, withPassword: withPassword) }
        return true
    }

    func toggleFavoriteSelected() {
        let rows = listing.rows
        guard let i = index(in: rows) else { return }
        choose(i, in: rows)
        center.toggleFavorite(rows[i].record)
    }

    /// Подпись чипа: «Все 7», «AnyDesk 4».
    func chipTitle(_ filter: ProgramFilter, counts: [ProgramFilter: Int]) -> String {
        let n = counts[filter] ?? 0
        switch filter {
        case .all: return L("Все %@", "\(n)")
        case .program(let p): return "\(p.title) \(n)"
        case .other: return L("Другое %@", "\(n)")
        }
    }
}
