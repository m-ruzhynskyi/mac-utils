import MURemoteConnections
import SwiftUI
import MUCore
import MUDesign
import MUScreenshot
import MUTextEditor

// MARK: - Части строки

extension RemoteProgram {
    var shortTitle: String { self == .anyDesk ? "AD" : "TV" }
    var dot: Color { self == .anyDesk ? Color(nsColor: DS.rgb(0xE8523F)) : .dsBlue }
}

/// Капсула программы «● AD» / «● TV» (логотипы не копируем).
struct RemoteProgramBadge: View {
    let program: RemoteProgram
    var dimmed = false

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(program.dot).frame(width: 6, height: 6)
            Text(program.shortTitle).font(DS.Font.keycapCompact).foregroundStyle(.dsText)
        }
        .padding(.vertical, 3).padding(.horizontal, 7)
        .background(Color.dsPanel, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.dsLine, lineWidth: 1))
        .opacity(dimmed ? DS.State.disabledOpacity : 1)
        .help(dimmed ? L("%@ не установлен", "\(program.title)") : program.title)
        .accessibilityLabel(program.title)
    }
}

/// Значок ключа: пароль в файле есть или нет. Сам пароль нигде не показывается.
struct RemotePasswordBadge: View {
    let has: Bool

    var body: some View {
        Image(systemName: has ? "key.fill" : "key.slash")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(has ? Color.dsAccText : Color.dsMute)
            .frame(width: 26, height: 26)
            .background(Color.dsPanel, in: Circle())
            .overlay(Circle().strokeBorder(has ? Color.dsAccLine : Color.dsLine, lineWidth: 1))
            .help(has ? L("Пароль есть в файле") : L("В файле нет пароля — введите вручную"))
            .accessibilityLabel(has ? L("Пароль есть") : L("Пароля нет"))
    }
}

/// Текст с подсвеченными совпадениями поиска.
private func highlighted(_ text: String, _ ranges: [Range<String.Index>]) -> AttributedString {
    var out = AttributedString(text)
    for r in ranges {
        guard let lo = AttributedString.Index(r.lowerBound, within: out),
              let hi = AttributedString.Index(r.upperBound, within: out) else { continue }
        out[lo..<hi].foregroundColor = .dsAccText
        out[lo..<hi].underlineStyle = .single
    }
    return out
}

/// Строка записи (макет rc-tags-design): название и значки VPN/RDP; ID (никогда не переносится) и логин учётки;
/// метки одной строкой; заметка; справа — программа, «i» (подробности) и ключ. Выбранная — с лаймовой рамкой.
struct RemoteRow: View {
    let record: ConnectionRecord
    let program: RemoteProgram
    var query = ""
    var selected = false
    var showGroup = false
    var favorite = false
    var dimmed = false
    var connectTitle = L("Подключиться")
    var onFavorite: () -> Void
    var onConnect: () -> Void
    var onDetails: () -> Void = {}

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        HStack(alignment: .top, spacing: 12) {
            RowTile(systemImage: "display", kind: selected ? .accent : .neutral)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(highlighted(record.name, ConnectionSearch.highlights(in: record.name, query: query)))
                        .font(DS.Font.rowTitle).foregroundStyle(.dsText).lineLimit(1)
                    ForEach(record.badges, id: \.title) { badge in
                        Button(action: onDetails) { RemoteMethodBadge(kind: badge) }.buttonStyle(.plain)
                    }
                }
                HStack(spacing: 8) {
                    // ID не переносится никогда: ужимаются логин и группа.
                    idText.lineLimit(1).fixedSize().layoutPriority(1)
                    if !record.account.isEmpty {
                        Label {
                            Text(highlighted(record.account, ConnectionSearch.highlights(in: record.account, query: query)))
                                .lineLimit(1).truncationMode(.tail)
                        } icon: {
                            Image(systemName: "person").font(.system(size: 10, weight: .semibold))
                        }
                        .labelStyle(CompactLabelStyle())
                        .font(DS.Font.rowSub).foregroundStyle(.dsMute)
                        .help(L("Учётка Windows"))
                    } else if showGroup, !record.group.isEmpty {
                        Text("· \(record.group)").font(DS.Font.rowSub).foregroundStyle(.dsMute)
                            .lineLimit(1).truncationMode(.tail)
                    }
                }
                if !record.labels.isEmpty { RemoteLabelStrip(labels: record.labels) }
                if !note.isEmpty {
                    Label {
                        Text(highlighted(note, ConnectionSearch.highlights(in: note, query: query)))
                            .lineLimit(1).truncationMode(.tail)
                    } icon: {
                        Image(systemName: "note.text").font(.system(size: 11, weight: .semibold))
                    }
                    .labelStyle(CompactLabelStyle())
                    .font(DS.Font.manrope(12.5, .regular, relativeTo: .subheadline)).foregroundStyle(.dsMute)
                    .help(record.note)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 8) {
                RemoteKindBadge(record: record, program: program, dimmed: dimmed)
                HStack(spacing: 6) {
                    Button(action: onDetails) {
                        Image(systemName: "info")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.dsMute)
                            .frame(width: 26, height: 26)
                            .background(Color.dsPanel, in: Circle())
                            .overlay(Circle().strokeBorder(Color.dsLine, lineWidth: 1))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L("Подробности"))
                    .accessibilityLabel(L("Подробности"))
                    RemotePasswordBadge(has: record.hasPassword)
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(selected ? Color.dsPanel : .clear, in: shape)
        .overlay(shape.strokeBorder(selected ? Color.dsAccLine : .clear, lineWidth: selected ? DS.State.focusRing : 0))
        .contentShape(shape)
        .onTapGesture(count: 2, perform: onConnect)
        .opacity(dimmed ? 0.75 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(named: connectTitle, onConnect)
        .accessibilityAction(named: L("Подробности"), onDetails)
        .accessibilityAction(named: favorite ? L("Убрать из избранного") : L("В избранное"), onFavorite)
    }

    @ViewBuilder private var idText: some View {
        if record.id.isEmpty {
            Text(L("без ID")).font(DS.Font.mono(12, relativeTo: .caption)).foregroundStyle(.dsMute)
        } else {
            Text(highlighted(record.displayID, ConnectionSearch.highlightsInID(record.displayID, query: query)))
                .font(DS.Font.mono(12, relativeTo: .caption)).foregroundStyle(.dsText)
        }
    }

    /// Заметка одной строкой: переводы строк — пробелы. Полная — в подсказке.
    private var note: String {
        record.note.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// Значок и текст вплотную (4 pt), значок по центру строки.
private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon; configuration.title }
    }
}

struct RemoteSectionLabel: View {
    let title: String
    let symbol: String
    var count: Int?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.dsAccText)
            Text(title.uppercased()).font(DS.Font.groupLabel).tracking(DS.Font.tracking(0.12, size: 11)).foregroundStyle(.dsMute)
            if let count { Text("\(count)").font(DS.Font.keycapCompact).foregroundStyle(.dsMute) }
            Spacer()
        }
        .padding(.horizontal, 6)
        .padding(.top, DS.Space.s)
        .accessibilityAddTraits(.isHeader)
    }
}

extension ConnectionSection {
    var title: String {
        switch kind {
        case .favorites: return L("Избранное")
        case .recents: return L("Недавние")
        case .group(let name): return name
        case .ungrouped: return L("Без группы")
        case .results: return L("Найдено")
        }
    }

    var symbol: String {
        switch kind {
        case .favorites: return "star.fill"
        case .recents: return "clock"
        case .group, .ungrouped: return "folder"
        case .results: return "magnifyingglass"
        }
    }
}

/// Поле поиска с подсказкой клавиши и плашкой раскладки («ctdth → север»).
struct RemoteSearchField: View {
    @Binding var text: String
    var placeholder = L("Название, ID, группа, метка…")
    var large = false
    var hint: ConnectionSearch.LayoutHint?
    var programPill: String?
    var focused: FocusState<Bool>.Binding
    var trailingKeys: [String]?
    var hotKey: HotKeyAction?
    var onClearProgram: (() -> Void)?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: large ? 18 : 14, weight: .medium)).foregroundStyle(.dsMute)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(large ? DS.Font.manrope(19, .semibold, relativeTo: .title3) : DS.Font.bodyStrong)
                .foregroundStyle(.dsText)
                .focused(focused)
                .accessibilityLabel(L("Поиск подключений"))
            if let programPill {
                Button { onClearProgram?() } label: { Pill(.neutral, "\(programPill) ✕") }
                    .buttonStyle(.plain)
                    .help(L("Показать все программы"))
            }
            if let hint { Pill(.info, "\(hint.typed) → \(hint.converted)") }
            if let trailingKeys { Keycap(trailingKeys, compact: true, onPanel: true) }
            if let hotKey { Keycap(action: hotKey, compact: true, onPanel: true) }
        }
        .padding(.horizontal, DS.Space.m)
        .frame(height: large ? 52 : DS.Size.button + 2)
        .background(Color.dsField, in: shape)
        .overlay(shape.strokeBorder(focused.wrappedValue ? Color.dsAccLine : Color.dsLine,
                                    lineWidth: focused.wrappedValue ? DS.State.focusRing : 1))
    }
}

/// Список секций с выбором; общий для вкладки и палитры.
struct RemoteSectionsList: View {
    @ObservedObject var model: RemoteListModel
    @ObservedObject var center: RemoteConnectionsCenter
    let listing: ConnectionListing
    var showSectionLabels = true
    var dimmed: Set<RemoteProgram> = []
    /// Правка записи (.xml) или просмотр (таблица); nil — пункта «Изменить…» нет.
    var onEdit: ((ConnectionRecord) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let selectedID = model.selectedRow(in: listing)?.id
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(listing.sections) { section in
                        if showSectionLabels {
                            RemoteSectionLabel(title: section.title, symbol: section.symbol,
                                               count: section.kind == .favorites ? nil : section.records.count)
                        }
                        ListCard(style: .field) {
                            ForEach(section.records, id: \.identity) { record in
                                let row = ConnectionRow(sectionID: section.id, record: record)
                                let program = record.program(default: model.assumedProgram)
                                RemoteRow(record: record, program: program, query: listing.effectiveQuery,
                                          selected: row.id == selectedID,
                                          showGroup: section.kind == .results || section.kind == .recents || section.kind == .favorites,
                                          favorite: center.isFavorite(record), dimmed: dimmed.contains(program), connectTitle: model.primaryActionTitle,
                                          onFavorite: { center.toggleFavorite(record) },
                                          onConnect: { model.select(row); model.connectSelected() },
                                          onDetails: { model.select(row); model.showDetails(record) })
                                    .id(row.id)
                                    .onTapGesture { model.select(row) }
                                    .contextMenu {
                                        Button(model.primaryActionTitle) { model.select(row); model.connectSelected() }
                                        if model.onPick == nil {
                                            Button(L("Открыть без пароля")) { model.select(row); model.connectSelected(withPassword: false) }
                                        }
                                        Button(center.isFavorite(record) ? L("Убрать из избранного") : L("В избранное")) {
                                            center.toggleFavorite(record)
                                        }
                                        Button(L("Подробности")) { model.showDetails(record) }
                                        if record.method == nil, model.onPick == nil {
                                            Button(L("Отправить Ctrl+Alt+Del")) { center.sendCtrlAltDel(to: record) }
                                        }
                                        if record.hasAccountPassword {
                                            if record.method == nil, model.onPick == nil {
                                                Button(L("Ввести пароль админа")) { center.typeAdminPassword(for: record) }
                                            }
                                            Button(L("Скопировать пароль учётки")) { center.copySecret(.accountPassword, of: record) }
                                        }
                                        if let onEdit {
                                            Divider()
                                            Button(L("Изменить…")) { onEdit(record) }
                                        }
                                    }
                            }
                        }
                    }
                }
                .padding(.bottom, DS.Space.xs)
            }
            .onChange(of: selectedID) { _, id in
                guard let id else { return }
                withAnimation(DS.Motion.animation(DS.Motion.quick, reduceMotion: reduceMotion)) { proxy.scrollTo(id) }
            }
        }
    }
}

// MARK: - Диагностика в списке

extension SkippedRow {
    var message: String {
        switch reason {
        case .missingName: return L("Нет названия — запись пропущена")
        case .missingID: return L("Нет ID — запись пропущена")
        case .invalidID: return L("ID «%@» — не 9–10 цифр и не алиас — пропущена", "\(value)")
        case .unknownProgram: return L("Программа «%@» не распознана — запись пропущена", "\(value)")
        case .aliasNotSupported: return L("Алиас «%@» у TeamViewer — нужен числовой ID", "\(value)")
        }
    }
}

extension ConnectionField {
    var columnTitle: String {
        switch self {
        case .name: return L("Название")
        case .id: return "ID"
        case .password: return L("Пароль")
        case .group: return L("Группа")
        case .tags: return L("Теги")
        case .note: return L("Заметка")
        case .program: return L("Программа")
        case .account: return L("Учётная запись")
        case .accountPassword: return L("Пароль учётной записи")
        case .access: return L("Доступ")
        case .contacts: return L("Контакты")
        }
    }
}

/// Сводка внизу списка: «Загружено 214 · пропущено 3 · дубликатов 1 ›». Если всё чисто — только «Загружено 214».
struct RemoteDiagnosticsSummary: View {
    let diagnostics: ConnectionsDiagnostics
    @Binding var expanded: Bool
    var vpn = 0
    var rdp = 0

    private var text: String {
        var parts = [L("Загружено %@", "\(diagnostics.loaded)")]
        if vpn > 0 { parts.append("VPN \(vpn)") }
        if rdp > 0 { parts.append("RDP \(rdp)") }
        if !diagnostics.skipped.isEmpty { parts.append(L("пропущено %@", "\(diagnostics.skipped.count)")) }
        if diagnostics.duplicateCount > 0 { parts.append(L("дубликатов %@", "\(diagnostics.duplicateCount)")) }
        let other = diagnostics.unrecognizedColumns.count + diagnostics.lossyIDRows.count + diagnostics.ambiguousProgramRows.count
        if other > 0 { parts.append(L("замечаний %@", "\(other)")) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        if diagnostics.isClean {
            Text(text).font(DS.Font.rowSub).foregroundStyle(.dsMute).lineLimit(1)
        } else {
            Button { expanded.toggle() } label: {
                HStack(spacing: 4) {
                    Text(text).font(DS.Font.rowSub).foregroundStyle(.dsMute).underline(true, color: .dsLine)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.dsMute)
                }
            }
            .buttonStyle(.plain)
            .help(expanded ? L("Скрыть подробности") : L("Показать пропущенные строки и дубликаты"))
            .accessibilityHint(L("Подробности проверки файла"))
        }
    }
}

/// Подробности проверки — раскрываются прямо в списке, отдельного окна нет.
struct RemoteDiagnosticsList: View {
    let diagnostics: ConnectionsDiagnostics
    let defaultProgram: RemoteProgram
    let records: [ConnectionRecord]

    private struct Issue: Identifiable {
        let id: String
        let text: String
        let detail: String
    }

    private var issues: [Issue] {
        var out = diagnostics.skipped.map { Issue(id: "s\($0.row)", text: $0.message, detail: L("строка %@", "\($0.row)")) }
        out += diagnostics.duplicates.map { d in
            let names = d.names.map { "«\($0)»" }.joined(separator: ", ")
            let display = ConnectionRecord(sourceRow: 0, name: "", id: d.id).displayID
            return Issue(id: "d\(d.id)", text: L("%@ — %@ — показаны все", "\(display)", "\(names)"),
                         detail: L("строки ") + d.rows.map(String.init).joined(separator: ", "))
        }
        out += diagnostics.lossyIDRows.map {
            Issue(id: "l\($0)", text: L("ID записан как 1,23E+08 — цифры могли потеряться; сделайте ячейку текстовой"),
                  detail: L("строка %@", "\($0)"))
        }
        out += diagnostics.ambiguousProgramRows.map {
            Issue(id: "a\($0)", text: L("Программа пуста — взята по умолчанию (%@)", "\(defaultProgram.title)"), detail: L("строка %@", "\($0)"))
        }
        if !diagnostics.unrecognizedColumns.isEmpty {
            out.append(Issue(id: "c", text: L("Не распознаны колонки: ") + diagnostics.unrecognizedColumns.map { "«\($0)»" }.joined(separator: ", "),
                             detail: L("их значения не читаются")))
        }
        return out
    }

    private var columnsLine: String {
        diagnostics.columns.map { c in
            "\(c.field.columnTitle) — \(c.columnLetter.map { "\($0) " } ?? "")«\(c.title)»"
        }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            RemoteSectionLabel(title: L("Проверка файла"), symbol: "stethoscope")
            ListCard(style: .field) {
                ForEach(issues) { issue in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DS.Tone.warning.ink)
                            .frame(width: 26, height: 26)
                            .background(DS.Tone.warning.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(issue.text).font(DS.Font.rowTitle).foregroundStyle(.dsText)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(issue.detail).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 6).padding(.horizontal, 10)
                    .accessibilityElement(children: .combine)
                }
                if !diagnostics.columns.isEmpty {
                    Text(L("Колонки: %@", "\(columnsLine)")).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 6).padding(.horizontal, 10)
                }
            }
            Text(L("Пароли здесь и в журнале не показываются: только номера строк и причины."))
                .font(DS.Font.rowSub).foregroundStyle(.dsMute).padding(.horizontal, 6)
        }
    }
}

// MARK: - Пустые состояния

/// Нет файла, недоступен, нет колонок, повреждён, читается.
struct RemoteFileStateView: View {
    @ObservedObject var center: RemoteConnectionsCenter

    var body: some View {
        content.dropDestination(for: URL.self) { urls, _ in center.drop(urls) }
    }

    @ViewBuilder private var content: some View {
        switch center.state {
        case .noFile:
            panel(L("Файл подключений не выбран"), "doc.badge.plus",
                  L("Выберите или перетащите сюда таблицу со своими компьютерами (AnyDesk, TeamViewer): Excel, Numbers, .ods, .csv или .xml — Mac Utils её только читает."),
                  primary: (L("Выбрать файл подключений"), center.chooseFile))
        case .loading:
            EmptyState.loading(L("Читаю файл подключений…")).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .cloudNotDownloaded:
            panel(L("Файл ещё скачивается"), "icloud.and.arrow.down",
                  L("%@ скачивается из облака. Список появится сам, как только файл будет на диске.", "\(fileName)"),
                  primary: (L("Выбрать файл"), center.chooseFile))
        case .unavailable:
            panel(L("Файл подключений недоступен"), "externaldrive.badge.xmark",
                  L("%@ не открывается: диск отключён или файл ещё не скачан из облака. Повторю сам, как только он появится.", "\(filePath)"),
                  primary: (L("Выбрать файл"), center.chooseFile), secondary: (L("Повторить попытку"), center.reload))
        case .failed(let error):
            failed(error)
        case .ready:
            EmptyView()
        }
    }

    private var fileName: String { center.fileURL?.lastPathComponent ?? L("Файл") }
    private var filePath: String { (center.fileURL?.path as NSString?)?.abbreviatingWithTildeInPath ?? L("Файл") }

    @ViewBuilder private func failed(_ error: ConnectionsError) -> some View {
        switch error {
        case .missingColumns(let found):
            panel(L("Не нашёл нужные колонки"), "tablecells.badge.ellipsis",
                  found.isEmpty ? L("Лист пуст: в первой строке нужны «Название» и «ID».")
                      : L("В первой строке нет «Название» и «ID/Адрес». Нашёл заголовки:"),
                  primary: (L("Открыть файл"), center.openFile), secondary: (L("Выбрать другой"), center.chooseFile),
                  pills: found)
        case .noSheet(let name):
            panel(L("Нет листа «%@»", "\(name)"), "tablecells",
                  L("В книге %@ нет выбранного листа. Будет прочитан первый лист.", "\(fileName)"),
                  primary: (L("Читать первый лист"), { center.setSheet(nil) }), secondary: (L("Открыть файл"), center.openFile))
        case .locked:
            panel(L("Файл занят"), "lock",
                  L("%@ не читается — другая программа держит его или ещё сохраняет. Повторю, когда он изменится.", "\(fileName)"),
                  primary: (L("Повторить попытку"), center.reload))
        case .unsupportedType:
            panel(L("Этот формат не подходит"), "doc.questionmark",
                  L("Подходят %@. Сохраните список в одном из этих форматов.", ConnectionsFileFormat.list),
                  primary: (L("Выбрать файл"), center.chooseFile))
        case .tooLarge:
            panel(L("Файл слишком большой"), "doc.badge.ellipsis",
                  L("%@ больше 64 МБ — это не похоже на список подключений.", "\(fileName)"),
                  primary: (L("Выбрать файл"), center.chooseFile))
        case .corrupt(let reason):
            panel(L("Файл повреждён"), "exclamationmark.triangle",
                  L("%@. Прежний список не сохранён — исправьте файл, список обновится сам.", "\(reason)"),
                  primary: (L("Открыть файл"), center.openFile), secondary: (L("Выбрать другой"), center.chooseFile))
        case .unreadable(let reason):
            panel(L("Не могу прочитать файл"), "doc.questionmark", reason + ".",
                  primary: (L("Открыть файл"), center.openFile), secondary: (L("Выбрать другой"), center.chooseFile))
        case .noFile, .unavailable, .cloudNotDownloaded:
            EmptyView()
        }
    }

    private func panel(_ title: String, _ symbol: String, _ message: String,
                       primary: (String, () -> Void), secondary: (String, () -> Void)? = nil,
                       pills: [String] = []) -> some View {
        VStack(spacing: DS.Space.m) {
            Spacer(minLength: 0)
            HeaderTile(systemImage: symbol)
            Text(title).font(DS.Font.dialogTitle).foregroundStyle(.dsText).multilineTextAlignment(.center)
            Text(message).font(DS.Font.body).foregroundStyle(.dsMute).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 28)
            if !pills.isEmpty {
                FlowLayout { ForEach(pills, id: \.self) { Pill(.neutral, $0) } }.padding(.horizontal, 28)
            }
            HStack {
                Button(primary.0, action: primary.1).buttonStyle(.graphite(.primary))
                if let secondary { Button(secondary.0, action: secondary.1).buttonStyle(.graphite(.secondary)) }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Вкладка «Удалённые»

struct RemoteConnectionsPanel: View {
    @StateObject private var model: RemoteListModel
    @ObservedObject private var center: RemoteConnectionsCenter
    @FocusState private var searchFocused: Bool
    @State private var installed: Set<RemoteProgram> = Set(RemoteProgram.allCases)
    @State private var editing: RemoteEditTarget?

    /// `center`, `query` — для снимков интерфейса; в приложении — общий центр и пустой поиск.
    init(center: RemoteConnectionsCenter? = nil, query: String = "") {
        let center = center ?? .shared
        let model = RemoteListModel(center: center)
        model.query = query
        _center = ObservedObject(wrappedValue: center)
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        let listing = model.listing
        VStack(spacing: DS.Space.s) {
if center.detailsRecord == nil {
            RemoteSearchField(text: $model.query, hint: listing.hint, focused: $searchFocused, hotKey: .remoteConnections)
                .disabled(center.state != .ready)
                .opacity(center.state == .ready ? 1 : DS.State.disabledOpacity)
                .onKeyPress(.downArrow) { model.move(1); return .handled }
                .onKeyPress(.upArrow) { model.move(-1); return .handled }
                .onKeyPress(.return, phases: .down) { press in
                    model.connectSelected(withPassword: !press.modifiers.contains(.command)) ? .handled : .ignored
                }
                .padding(.horizontal, DS.Space.l)
            }
            if let record = center.detailsRecord, center.state == .ready {
                RemoteDetailsView(record: record, center: center) { center.detailsRecord = nil }
                    .padding(.horizontal, DS.Space.l)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else if center.state == .ready {
                FlowLayout(spacing: 6) {
                    ForEach(model.filters(listing.counts), id: \.self) { f in
                        Chip(model.chipTitle(f, counts: listing.counts), selected: model.filter == f) { model.filter = f }
                            .help(f == .other ? L("RDP, VPN и записи без программы подключения") : "")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DS.Space.l)
                RemoteTagFilterRow(tags: listing.tags, selected: $model.tags)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DS.Space.l)
                missingProgramBanner(listing).padding(.horizontal, DS.Space.l)
                Group {
                    if listing.isEmpty {
                        emptyList
                    } else {
                        RemoteSectionsList(model: model, center: center, listing: listing,
                                           dimmed: Set(RemoteProgram.allCases).subtracting(installed),
                                           onEdit: center.canView ? { editing = RemoteEditTarget(record: $0) } : nil)
                    }
                }
                .padding(.horizontal, DS.Space.l)
                .frame(maxHeight: .infinity)
            } else {
                RemoteFileStateView(center: center)
            }
            bottomBar
        }
        .padding(.top, DS.Space.xxs)
        .onAppear {
            center.start()
            installed = Set(RemoteProgram.allCases.filter(center.isInstalled))
            searchFocused = true
        }
        .sheet(item: $editing) { RemoteEditSheet(center: center, record: $0.record) }
    }

    @ViewBuilder private var emptyList: some View {
        if center.snapshot.records.isEmpty {
            EmptyState(L("В файле нет записей"), systemImage: "tray",
                       message: L("Добавьте строки с названием и ID — список обновится сам."), compact: true)
        } else {
            EmptyState(L("Ничего не найдено"), systemImage: "magnifyingglass",
                       message: L("Поиск идёт по названию, ID, группе, тегам и заметке. Раскладка уже учтена."), compact: true)
        }
    }

    /// Программы, чьи записи есть в списке, но самой программы на этом Mac нет.
    @ViewBuilder private func missingProgramBanner(_ listing: ConnectionListing) -> some View {
        let missing = RemoteProgram.allCases.filter { !installed.contains($0) && (listing.counts[.program($0)] ?? 0) > 0 }
        if let program = missing.first {
            let others = RemoteProgram.allCases.filter { installed.contains($0) }.map(\.title)
            Banner(.danger, title: L("%@ не установлен", "\(program.title)"),
                   message: L("Записи %@ (%@) приглушены.", "\(program.title)", "\(listing.counts[.program(program)] ?? 0)")
                       + (others.isEmpty ? "" : L(" %@ работает.", "\(others.joined(separator: ", "))"))) {
                Button(L("Скачать %@", "\(program.title)")) { NSWorkspace.shared.open(program.downloadURL) }
                    .buttonStyle(.graphite(.primary, size: .compact))
            }
        }
    }

    /// В трее внизу — только «Обновить»: файл, Excel, добавление и проверка файла — в разделе настроек.
    private var bottomBar: some View {
        VStack(spacing: DS.Space.s) {
            Divider().overlay(Color.dsLine)
            HStack {
                IconButton(L("Обновить"), systemImage: "arrow.clockwise", compact: true) { center.reload() }
                    .disabled(center.fileURL == nil)
                Spacer()
            }
            .padding(.horizontal, DS.Space.l)
        }
        .padding(.bottom, DS.Space.m)
    }
}
