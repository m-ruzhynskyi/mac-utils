import MURemoteConnections
import SwiftUI
import MUCore
import MUDesign
import MUTextEditor

/// Что правим: новая запись или существующая.
struct RemoteEditTarget: Identifiable {
    let record: ConnectionRecord?
    var id: String { record?.identity ?? "new" }
}

/// «Правка записи» и «Добавить запись» (m16/m17). Для .xml правки сразу пишутся в файл; для таблицы —
/// та же карточка только для просмотра: правка — в её программе, в таблицу ничего не пишется.
/// Пароль существующей записи не читается и не показывается: поле пустое — пароль в файле не меняется.
struct RemoteEditSheet: View {
    let center: RemoteConnectionsCenter
    let record: ConnectionRecord?
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ConnectionDraft
    @State private var password = ""
    @State private var removePassword = false
    @State private var confirmDelete = false
    @State private var error: String?
    @State private var showProblems = false

    init(center: RemoteConnectionsCenter, record: ConnectionRecord?) {
        self.center = center
        self.record = record
        var draft = record.map(ConnectionDraft.init) ?? ConnectionDraft()
        if record == nil { draft.program = center.defaultProgram }
        _draft = State(initialValue: draft)
    }

    /// Таблица: смотреть можно, записывать — нет.
    private var readOnly: Bool { !center.canEdit }
    private var program: RemoteProgram { draft.program ?? center.defaultProgram }
    private var problems: [ConnectionDraft.Problem] { draft.problems }
    private var fileName: String { center.fileURL?.lastPathComponent ?? "connections.xml" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                HeaderTile(systemImage: readOnly ? "doc.text.magnifyingglass" : record == nil ? "plus" : "pencil")
                VStack(alignment: .leading, spacing: 2) {
                    Text(readOnly ? L("Запись") : record == nil ? L("Добавить запись") : L("Правка записи"))
                        .font(DS.Font.dialogTitle).foregroundStyle(.dsText).accessibilityAddTraits(.isHeader)
                    Text(readOnly ? center.tableApp.map { L("%@ · правка — в %@", fileName, $0) } ?? L("%@ · только просмотр", fileName) : L("%@ · правки записываются сразу в файл", "\(fileName)"))
                        .font(DS.Font.rowSub).foregroundStyle(.dsMute)
                }
            }
            form.disabled(readOnly)
            if readOnly { viewerFooter } else { editorFooter }
        }
        .padding(20)
        .frame(width: 480)
        .background(Color.dsBg)
        .onDisappear { password = "" }
    }

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            field(L("Название"), problem: showProblems && problems.contains(.missingName) ? L("Укажите название") : nil) {
                TextField(L("Название"), text: $draft.name).textFieldStyle(.graphite)
            }
            field(L("Программа")) {
                Segmented(selection: Binding(get: { program }, set: { draft.program = $0 }),
                          options: RemoteProgram.allCases.map { ($0, $0.title) })
            }
            field(L("ID или алиас"), problem: idProblem) {
                TextField("123 456 789", text: $draft.id).textFieldStyle(.graphiteMono)
            }
            field(L("Пароль")) {
                VStack(alignment: .leading, spacing: 6) {
                    SecureField(passwordPlaceholder, text: $password).textFieldStyle(.graphite).disabled(removePassword)
                    if record?.hasPassword == true, !readOnly {
                        Toggle(L("Убрать пароль из файла"), isOn: $removePassword).toggleStyle(.checkbox)
                            .font(DS.Font.rowSub)
                    }
                }
            }
            HStack(alignment: .top, spacing: DS.Space.m) {
                field(L("Группа")) { TextField(L("Группа"), text: $draft.group).textFieldStyle(.graphite) }
                field(L("Теги")) { TextField(L("через запятую"), text: $draft.tags).textFieldStyle(.graphite) }
            }
            field(L("Заметка")) {
                TextField("—", text: $draft.note, axis: .vertical).lineLimit(1...4).textFieldStyle(.graphite)
            }
        }
    }

    /// Таблица: подсказка и «Открыть в …»; записи в неё нет.
    private var viewerFooter: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(L("Правьте саму таблицу: изменения появятся здесь сами."), systemImage: "tablecells")
                .font(DS.Font.rowSub).foregroundStyle(.dsMute)
            HStack(spacing: DS.Space.s) {
                Spacer()
                Button(L("Закрыть")) { close() }.buttonStyle(.graphite(.secondary)).keyboardShortcut(.cancelAction)
                Button(center.tableApp.map { L("Открыть в %@", $0) } ?? L("Открыть файл")) { center.openFile(); close() }
                    .buttonStyle(.graphite(.primary)).keyboardShortcut(.defaultAction)
            }
        }
    }

    private var editorFooter: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(L("Перед записью создаётся %@.bak с теми же правами.", "\(fileName)"), systemImage: "doc.on.doc")
                .font(DS.Font.rowSub).foregroundStyle(.dsMute)
            if let error {
                Banner(.danger, title: error) { EmptyView() }
            }
            HStack(spacing: DS.Space.s) {
                if let record {
                    Button(confirmDelete ? L("Точно удалить?") : L("Удалить запись")) {
                        if confirmDelete { perform { try center.delete(record) } } else { confirmDelete = true }
                    }
                    .buttonStyle(.graphite(.danger))
                }
                Spacer()
                Button(L("Отмена")) { close() }.buttonStyle(.graphite(.secondary)).keyboardShortcut(.cancelAction)
                Button(record == nil ? L("Добавить") : L("Сохранить")) { save() }
                    .buttonStyle(.graphite(.primary)).keyboardShortcut(.defaultAction)
            }
        }
    }

    private var passwordPlaceholder: String {
        if readOnly { return record?.hasPassword == true ? L("Есть в файле") : L("В файле нет") }
        if record?.hasPassword == true { return L("Не меняется") }
        return L("Постоянный пароль %@", "\(program.title)")
    }

    private var idProblem: String? {
        guard showProblems || !draft.id.isEmpty else { return nil }
        if problems.contains(.invalidID), !draft.id.isEmpty || showProblems { return L("ID — 9–10 цифр или алиас вида имя@ad") }
        if problems.contains(.aliasNotSupported) { return L("%@ не открывает алиасы — нужен числовой ID", "\(program.title)") }
        return nil
    }

    private func field<Content: View>(_ title: String, problem: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(DS.Font.manrope(12, .semibold, relativeTo: .caption)).foregroundStyle(.dsMute)
            content()
                .overlay {
                    if problem != nil {
                        RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                            .strokeBorder(DS.Tone.danger.text, lineWidth: DS.State.focusRing)
                            .allowsHitTesting(false)
                    }
                }
            if let problem {
                Label(problem, systemImage: "xmark.circle.fill")
                    .font(DS.Font.rowSub).foregroundStyle(DS.Tone.danger.text)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func save() {
        guard !readOnly else { return }
        showProblems = true
        guard problems.isEmpty else { return }
        // Программу пишем, только если её выбрали: пустая в файле так и остаётся «по умолчанию».
        let draft = self.draft.withPassword(password, remove: removePassword)
        perform { try center.save(draft, replacing: record) }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            close()
        } catch let e as XMLEditError {
            error = Self.message(e)
        } catch {
            self.error = L("Файл не записан")
        }
    }

    private func close() {
        password = ""
        dismiss()
    }

    static func message(_ error: XMLEditError) -> String {
        switch error {
        case .invalid: return L("Проверьте название и ID")
        case .entryNotFound: return L("Записи больше нет в файле — список обновлён")
        case .unsupported: return L("Этот файл нельзя править без потерь: нужен .xml в UTF-8 с корнем <connections>")
        case .corrupt: return L("После правки файл не читался бы — ничего не записано")
        case .readFailed: return L("Не удалось прочитать файл")
        case .writeFailed: return L("Файл не записан: нет прав или места. Исходный файл не тронут")
        }
    }
}
