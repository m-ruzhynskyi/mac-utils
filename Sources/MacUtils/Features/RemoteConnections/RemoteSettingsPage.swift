import AppKit
import MURemoteConnections
import SwiftUI
import UniformTypeIdentifiers
import MUCore
import MUDesign
import MUScreenShare
import MUScreenshot
import MUTextEditor

/// Раздел «Удалённые подключения» в настройках (m15): файл, лист, шаблон, программа по умолчанию, клавиша, ожидание,
/// автологин, уведомление, язык, программы и «Универсальный доступ». Список компьютеров — во вкладке «Удалённые».
struct RemoteSettingsPage: View {
    @ObservedObject private var center: RemoteConnectionsCenter
    @ObservedObject private var permissions = PermissionsModel.shared
    /// Сочетание в подписи — словами; после переназначения — новое.
    @ObservedObject private var changes = DefaultsChanges.shared
    @State private var sheets: [String] = []
    @State private var sheetsTask: Task<Void, Never>?
    @State private var shared = false
    @State private var diagnosticsExpanded = false
    @State private var adding: RemoteEditTarget?

    init(center: RemoteConnectionsCenter? = nil) {
        _center = ObservedObject(wrappedValue: center ?? .shared)
    }

    var body: some View {
        SettingsPage(.remote, subtitle: L("Выберите компьютер из своей таблицы — AnyDesk или TeamViewer откроется и подключится, пароль введётся сам.")) {
            Banner(.warning, title: L("Пароли лежат в вашем файле открытым текстом"),
                   message: L("Mac Utils их не хранит и не копирует. Держите файл на зашифрованном диске (FileVault), права 600, не отправляйте его по почте.")) {
                EmptyView()
            }
            if shared, let url = center.fileURL {
                Banner(.danger, title: L("Файл доступен другим пользователям"),
                       message: L("Его могут прочитать другие учётные записи этого Mac. Права 600 оставят доступ только вам.")) {
                    Button(L("Поставить 600")) {
                        try? ConnectionsFilePermissions.restrict(url)
                        refresh()
                    }
                    .buttonStyle(.graphite(.primary, size: .compact))
                }
            }
            fileGroup
            if center.state == .ready { fileStateGroup }
            connectionGroup
            programsGroup
            GroupLabel(L("Разрешения"))
            ListCard {
                Row(L("Универсальный доступ"),
                    subtitle: L("Нужен, чтобы ввести пароль в окно программы. Без него программа откроется, пароль вводите сами."),
                    systemImage: "hand.raised") {
                    HStack(spacing: DS.Space.s) {
                        Pill(Permissions.accessibility ? .success : .warning,
                             Permissions.accessibility ? L("Разрешено") : L("Не разрешено"))
                        Button(L("Открыть настройки")) { Permissions.open(.accessibility) }
                            .buttonStyle(.graphite(.secondary, size: .compact))
                    }
                }
            }
        }
        .sheet(item: $adding) { RemoteEditSheet(center: center, record: $0.record) }
        .onAppear(perform: refresh)
        .onChange(of: center.fileURL) { _, _ in sheets = []; refresh() }
        .onChange(of: center.state) { _, _ in refresh() }
    }

    private func refresh() {
        center.start()
        sheetsTask?.cancel()
        if let url = center.fileURL {
            sheetsTask = Task {
                let names = await ConnectionsFileStore.loadSheetNames(url: url)
                if !Task.isCancelled { sheets = names }
            }
        } else {
            sheets = []
        }
        shared = center.fileURL.map(ConnectionsFilePermissions.isShared) ?? false
    }

    // MARK: Файл

    @ViewBuilder private var fileGroup: some View {
        GroupLabel(L("Файл подключений"))
        ListCard {
            Row(L("Файл"), subtitle: L("Только путь; пароли читаются в момент подключения"), systemImage: "doc") {
                HStack(spacing: DS.Space.s) {
                    if let url = center.fileURL {
                        Text(url.path)
                            .font(DS.Font.mono(12, relativeTo: .caption)).foregroundStyle(.dsText)
                            .lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: 240, alignment: .leading)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .capsuleFill(Color.dsField, border: Color.dsLine)
                            .help(url.path)
                    }
                    Button(L("Выбрать…")) { center.chooseFile() }.buttonStyle(.graphite(.secondary, size: .compact))
                    if let url = center.fileURL {
                        Button { center.openFile() } label: { Label(center.tableApp ?? L("Открыть"), systemImage: "tablecells") }
                            .buttonStyle(.graphite(.secondary, size: .compact))
                            .help(L("Открыть файл подключений"))
                        IconButton(L("Показать в Finder"), systemImage: "folder", compact: true) {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                }
            }
            .dropDestination(for: URL.self) { urls, _ in center.drop(urls) }
            Row(L("Лист"), subtitle: L("Если в файле несколько листов или таблиц"), systemImage: "tablecells") {
                Picker(L("Лист"), selection: Binding(get: { center.sheetName ?? "" },
                                                      set: { center.setSheet($0.isEmpty ? nil : $0) })) {
                    Text(L("Первый")).tag("")
                    ForEach(sheets, id: \.self) { Text($0).tag($0) }
                }
                .graphitePicker()
                .disabled(sheets.isEmpty)
            }
            Row(L("Шаблон файла"), subtitle: L("Пустая таблица с нужными колонками и примером"), systemImage: "doc.badge.plus") {
                HStack(spacing: DS.Space.s) {
                    Button(".xlsx") { center.createTemplate(xlsx: true) }.buttonStyle(.graphite(.secondary, size: .compact))
                    Button(".xml") { center.createTemplate(xlsx: false) }.buttonStyle(.graphite(.secondary, size: .compact))
                }
            }
        }
    }

    // MARK: Проверка файла (перенесено из нижней строки вкладки)

    @ViewBuilder private var fileStateGroup: some View {
        GroupLabel(L("Проверка файла"))
        ListCard {
            Row(L("Записи"), subtitle: nil, systemImage: "checklist") {
                HStack(spacing: DS.Space.s) {
                    RemoteDiagnosticsSummary(diagnostics: center.snapshot.diagnostics, expanded: $diagnosticsExpanded,
                                             vpn: center.snapshot.records.filter(\.needsVPN).count,
                                             rdp: center.snapshot.records.filter(\.usesRDP).count)
                    IconButton(L("Перечитать"), systemImage: "arrow.clockwise", compact: true) { center.reload() }
                    if center.canEdit {
                        IconButton(L("Добавить запись"), systemImage: "plus", compact: true) { adding = RemoteEditTarget(record: nil) }
                    }
                }
            }
            if diagnosticsExpanded {
                RemoteDiagnosticsList(diagnostics: center.snapshot.diagnostics, defaultProgram: center.defaultProgram,
                                      records: center.snapshot.records)
                    .padding(DS.Space.m)
            }
        }
        .onChange(of: center.snapshot.diagnostics.isClean) { _, clean in if clean { diagnosticsExpanded = false } }
    }

    // MARK: Подключение

    @ViewBuilder private var connectionGroup: some View {
        GroupLabel(L("Подключение"))
        ListCard {
            Row(L("Программа по умолчанию"),
                subtitle: L("Если в колонке «Программа» пусто. «Спрашивать» — выбор при подключении, когда в файле есть обе программы"),
                systemImage: "app.badge") {
                Segmented(selection: Binding(get: { center.defaultProgramSetting?.rawValue ?? "" },
                                             set: { center.defaultProgramSetting = RemoteProgram(rawValue: $0) }),
                          options: RemoteProgram.allCases.map { ($0.rawValue, $0.title) } + [("", L("Спрашивать"))])
            }
            Row(L("Горячая клавиша"), subtitle: L("Открывает окно поиска из любого приложения. Работает, когда выбран файл подключений"), systemImage: "keyboard") {
                Keycap(action: .remoteConnections)
            }
            Row(L("Ввести пароль админа"),
                subtitle: L("%@. Во время сеанса поставьте курсор в поле пароля на удалённом экране и нажмите: пароль учётной записи из файла введётся сам",
                            HotKeyRegistry.combo(for: .adminPassword).spelled),
                systemImage: "key") {
                Keycap(action: .adminPassword)
            }
            ToggleRow(L("Предлагать пароль админа"),
                      subtitle: Permissions.screenRecording
                          ? L("Когда в сеансе появится вход в Windows или запрос прав. Без вашего щелчка ничего не вводится")
                          : L("Сразу после подключения. С разрешением «Запись экрана» — именно когда Windows просит пароль"),
                      systemImage: "key.viewfinder",
                      isOn: Binding(get: { center.offersAdminPassword }, set: { center.offersAdminPassword = $0; AdminOffer.shared.sync() }))
            Row(L("Ждать окно пароля"), subtitle: L("Если окно не появилось — считаем автологином"), systemImage: "timer") {
                Segmented(selection: Binding(get: { center.timeoutSeconds }, set: { center.timeoutSeconds = $0 }),
                          options: [10, 20, 40].map { ($0, L("%@ с", "\($0)")) })
            }
            ToggleRow(L("Входить автоматически"), subtitle: L("Ставить галочку «Входить автоматически» в окне AnyDesk"),
                      systemImage: "arrow.triangle.2.circlepath",
                      isOn: Binding(get: { center.autologin }, set: { center.autologin = $0 }))
            ToggleRow(L("Уведомление о подключении"), subtitle: L("Короткое сообщение после ввода пароля"), systemImage: "bell",
                      isOn: Binding(get: { center.notifySuccess }, set: { center.notifySuccess = $0 }))
        }
    }

    // MARK: Программы

    @ViewBuilder private var programsGroup: some View {
        GroupLabel(L("Программы"))
        ListCard {
            ForEach(RemoteProgram.allCases, id: \.self) { program in
                let installed = center.isInstalled(program)
                Row(program.title, subtitle: programDetails(program), systemImage: installed ? "app.badge.checkmark" : "app.dashed") {
                    HStack(spacing: DS.Space.s) {
                        Pill(installed ? .success : .neutral, installed ? L("Найден") : L("Не найден"))
                        if !installed {
                            Button(L("Скачать")) { NSWorkspace.shared.open(program.downloadURL) }
                                .buttonStyle(.graphite(.secondary, size: .compact))
                        }
                    }
                }
            }
            Row(L("RustDesk и другие"), subtitle: L("Поставщик подключается отдельным модулем — файл и список менять не придётся"),
                systemImage: "puzzlepiece.extension") {
                Pill(.neutral, L("Скоро"))
            }
        }
    }

    private func programDetails(_ program: RemoteProgram) -> String {
        let path = center.appURL(program)?.path ?? "/Applications/\(program.title).app"
        let how = program == .anyDesk ? L("anydesk:ID + ввод пароля через Универсальный доступ")
                                      : L("ввод пароля через Универсальный доступ")
        return "\(path) · \(program.bundleID) · \(how)"
    }
}
