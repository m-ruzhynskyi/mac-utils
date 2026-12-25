import AppKit
import Carbon.HIToolbox
import MURemoteConnections
import OSLog
import UniformTypeIdentifiers
import MUCore
import MUDesign
import MUScreenshot
import MUTextEditor

/// Ключи настроек «Удалённых подключений». Паролей среди них нет и быть не может: только путь, лист, программа
/// по умолчанию и ID в избранном и недавних.
enum RemotePref {
    static let filePath = "remoteConnectionsFile"
    static let sheet = "remoteConnectionsSheet"
    static let favorites = "remoteConnectionsFavorites"
    static let recents = "remoteConnectionsRecents"
    static let defaultProgram = "remoteConnectionsDefaultProgram"
    /// Ставить в окне пароля галочку «входить автоматически».
    static let autologin = "remoteConnectionsAutologin"
    /// Сколько секунд ждать окно пароля.
    static let timeout = "remoteConnectionsTimeout"
    /// Показывать HUD «Подключено» (ошибки показываются всегда).
    static let notify = "remoteConnectionsNotify"
    /// Самому предлагать пароль админа, когда Windows на той стороне его просит.
    static let offerPassword = "remoteConnectionsOfferPassword"
    /// Вкладка «Удалённые» уже добавлена в панель 🔧 (один раз при обновлении).
    static let panelTabAdded = "panelTabsRemoteAdded"
}

/// Адаптер модуля к UserDefaults: выбор файла, избранное, недавние.
final class DefaultsRemoteStore: ConnectionsSettingsStore, RemotePreferencesStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var filePath: String? {
        get { defaults.string(forKey: RemotePref.filePath) }
        set { set(newValue, RemotePref.filePath) }
    }

    var sheetName: String? {
        get { defaults.string(forKey: RemotePref.sheet) }
        set { set(newValue, RemotePref.sheet) }
    }

    var favoriteIDs: [String] {
        get { defaults.stringArray(forKey: RemotePref.favorites) ?? [] }
        set { defaults.set(newValue, forKey: RemotePref.favorites) }
    }

    var recentIDs: [String] {
        get { defaults.stringArray(forKey: RemotePref.recents) ?? [] }
        set { defaults.set(newValue, forKey: RemotePref.recents) }
    }

    private func set(_ value: String?, _ key: String) {
        if let value, !value.isEmpty { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

/// Журнал модуля: события уже без ID, имён и путей — только числа и коды.
final class RemoteConnectionsLog: RemoteLogger {
    private let logger = Logger(subsystem: "com.mruzhynskyi.macutils", category: "remote")
    func log(_ event: RemoteLogEvent) {
        switch event {
        // Редкие и нужные для разбора позже: уровень info в журнале не хранится.
        case .adminOffer, .ctrlAltDel: logger.notice("\(event.message, privacy: .public)")
        default: logger.info("\(event.message, privacy: .public)")
        }
    }
}

/// Состояние «Удалённых подключений» для вкладки панели и палитры (⌃⌥⌘A). Вся логика — в модуле MURemoteConnections.
@MainActor
final class RemoteConnectionsCenter: ObservableObject {
    static let shared = RemoteConnectionsCenter()

    @Published private(set) var state: ConnectionsFileState = .noFile
    @Published private(set) var snapshot = ConnectionsSnapshot()
    @Published private(set) var favorites: [String] = []
    @Published private(set) var recents: [String] = []
    @Published private(set) var loadedAt: Date?
    private(set) var search = ConnectionSearch([])

    private let defaults: UserDefaults
    private let prefs: DefaultsRemoteStore
    private let store: ConnectionsFileStore
    private var started = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        prefs = DefaultsRemoteStore(defaults: defaults)
        store = ConnectionsFileStore(settings: prefs, logger: RemoteConnectionsLog())
        favorites = prefs.favoriteIDs
        recents = prefs.recentIDs
        store.onChange = { [weak self] in self?.sync() }
    }

    /// Первое обращение (вкладка, палитра) — начать читать файл и следить за ним.
    func start() {
        guard !started else { return }
        started = true
        store.start()
    }

    var fileURL: URL? { store.fileURL }
    var sheetName: String? { store.sheetName }

    /// Программа для строк без колонки «Программа». nil — AnyDesk, а если в файле есть обе программы — спросить.
    var defaultProgramSetting: RemoteProgram? {
        get { defaults.string(forKey: RemotePref.defaultProgram).flatMap(RemoteProgram.init(rawValue:)) }
        set {
            if let newValue { defaults.set(newValue.rawValue, forKey: RemotePref.defaultProgram) }
            else { defaults.removeObject(forKey: RemotePref.defaultProgram) }
            objectWillChange.send()
        }
    }

    /// Программа строки без колонки «Программа» — для значков и фильтра списка.
    var defaultProgram: RemoteProgram { defaultProgramSetting ?? .anyDesk }

    var autologin: Bool {
        get { defaults.bool(forKey: RemotePref.autologin) }
        set { defaults.set(newValue, forKey: RemotePref.autologin); objectWillChange.send() }
    }

    static let timeoutRange = 5...60

    var timeoutSeconds: Int {
        get {
            let value = defaults.integer(forKey: RemotePref.timeout)
            return value == 0 ? 20 : min(max(value, Self.timeoutRange.lowerBound), Self.timeoutRange.upperBound)
        }
        set { defaults.set(newValue, forKey: RemotePref.timeout); objectWillChange.send() }
    }

    /// `assuming` — программа строк без программы, если не та, что в настройках (выбор записи для открытого сеанса).
    func listing(query: String, filter: ProgramFilter, tags: Set<String> = [], assuming program: RemoteProgram? = nil) -> ConnectionListing {
        ConnectionListBuilder.build(search: search, query: query, filter: filter, defaultProgram: program ?? defaultProgram,
                                    favorites: favorites, recents: recents, tags: tags)
    }

    /// Подробности записи, открытые по ↩ (VPN, «Другое», RDP без адреса) — вкладка показывает их вместо списка.
    @Published var detailsRecord: ConnectionRecord?

    private func sync() {
        state = store.state
        // Подробности — той же записи из перечитанного файла; её больше нет — назад к списку.
        if let open = detailsRecord {
            detailsRecord = store.snapshot.records.first { $0.identity == open.identity && $0.name == open.name }
        }
        if snapshot != store.snapshot {
            snapshot = store.snapshot
            search = ConnectionSearch(snapshot.records)
        }
        if state == .ready { loadedAt = Date() }
    }

    // MARK: Файл

    func reload() {
        start()
        store.reload()
    }

    func setFile(_ url: URL?, sheet: String? = nil) {
        start()
        store.setFile(url, sheet: sheet)
    }

    func setSheet(_ name: String?) {
        store.setSheet(name)
        objectWillChange.send()
    }

    /// «Создать шаблон»: таблица с колонками и строкой-примером, права 600; затем — выбрать её файлом подключений.
    func createTemplate(xlsx: Bool) {
        let panel = NSSavePanel()
        panel.title = L("Шаблон файла подключений")
        panel.nameFieldStringValue = xlsx ? "connections.xlsx" : "connections.xml"
        panel.allowedContentTypes = [xlsx ? UTType(filenameExtension: "xlsx") : .xml].compactMap { $0 }
        ScreenOutput.activateApp(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let data = xlsx ? ConnectionsTemplate.xlsx() : ConnectionsTemplate.xml()
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            Toast.show(L("Не удалось сохранить шаблон"), symbol: "xmark.octagon.fill", tint: .red)
            return
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        setFile(url)
        NSWorkspace.shared.open(url)
    }

    // MARK: Правка записей (.xml)

    var fileFormat: ConnectionsFileFormat? { fileURL.flatMap(ConnectionsFileFormat.init) }

    /// Записи можно добавлять и править только в .xml; таблица правится в своей программе.
    var canEdit: Bool { fileFormat == .xml }

    /// Запись можно открыть в карточке: в .xml — править, в таблице — только смотреть.
    var canView: Bool { fileFormat != nil }

    /// Где править таблицу. nil — программу заранее не знаем (.csv, .tsv, .ods).
    var tableApp: String? {
        guard let fileFormat else { return nil }
        return fileFormat.isExcel ? "Excel" : fileFormat == .numbers ? "Numbers" : nil
    }

    /// Добавить (`record == nil`) или изменить запись. Файл читается заново, меняются только байты этой записи,
    /// перед записью — `.bak` с теми же правами.
    func save(_ draft: ConnectionDraft, replacing record: ConnectionRecord?) throws {
        try edit { data in
            if let record { return try XMLConnectionsEditor.update(record, with: draft, in: data) }
            return try XMLConnectionsEditor.add(draft, to: data)
        }
        // ID исправили — звезда и «Недавние» остаются за записью.
        if let record {
            ConnectionLists.rename(record.favoriteKey, to: draft.favoriteKey, in: prefs)
            favorites = prefs.favoriteIDs
            recents = prefs.recentIDs
        }
    }

    func delete(_ record: ConnectionRecord) throws {
        try edit { try XMLConnectionsEditor.delete(record, in: $0) }
        prefs.favoriteIDs.removeAll { $0 == record.favoriteKey }
        prefs.recentIDs.removeAll { $0 == record.favoriteKey }
        favorites = prefs.favoriteIDs
        recents = prefs.recentIDs
    }

    private func edit(_ change: (Data) throws -> Data) throws {
        guard canEdit, let url = fileURL else { throw XMLEditError.unsupported }
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw XMLEditError.readFailed }
        try XMLConnectionsEditor.write(try change(data), to: url)
        store.reload()
    }

    /// Выбор таблицы. Только путь; файл не копируется и не меняется.
    func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = L("Файл подключений")
        panel.message = L("Таблица или .xml со списком компьютеров: %@", ConnectionsFileFormat.list)
        panel.allowedContentTypes = Self.contentTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        ScreenOutput.activateApp(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setFile(url)
    }

    /// Типы для окна выбора. Документ Numbers бывает и файлом, и папкой-пакетом — у них разные типы.
    static let contentTypes: [UTType] = ConnectionsFileFormat.allCases.flatMap { format in
        [UTType(filenameExtension: format.rawValue), format == .numbers ? UTType(filenameExtension: format.rawValue, conformingTo: .package) : nil]
            .compactMap { $0 }
    }

    /// Файл перетащили на раздел. Неподходящий не заменяет уже выбранный.
    @discardableResult
    func drop(_ urls: [URL]) -> Bool {
        guard let url = urls.first(where: \.isFileURL) else { return false }
        guard ConnectionsFileFormat(url) != nil else {
            Toast.show(L("Этот формат не подходит. Нужен один из: %@", ConnectionsFileFormat.list),
                       symbol: "xmark.octagon.fill", tint: .red)
            return false
        }
        setFile(url)
        return true
    }

    /// Открыть таблицу в программе по умолчанию.
    func openFile() {
        guard let url = fileURL else { return chooseFile() }
        NSWorkspace.shared.open(url)
    }

    // MARK: Избранное и недавние

    func isFavorite(_ record: ConnectionRecord) -> Bool { favorites.contains(record.favoriteKey) }

    func toggleFavorite(_ record: ConnectionRecord) {
        ConnectionLists.toggleFavorite(record, in: prefs)
        favorites = prefs.favoriteIDs
    }

    // MARK: Программы

    func isInstalled(_ program: RemoteProgram) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: program.bundleID) != nil
    }

    /// Сообщение «Подключено» после ввода пароля. Ошибки показываются всегда.
    var notifySuccess: Bool {
        get { defaults.object(forKey: RemotePref.notify) as? Bool ?? true }
        set { defaults.set(newValue, forKey: RemotePref.notify); objectWillChange.send() }
    }

    /// Подсказка «Ввести пароль» у окна сеанса (`AdminOffer`). Без щелчка ничего не вводится.
    var offersAdminPassword: Bool {
        get { defaults.object(forKey: RemotePref.offerPassword) as? Bool ?? true }
        set { defaults.set(newValue, forKey: RemotePref.offerPassword); objectWillChange.send() }
    }

    /// Сейчас программа откроет сеанс: какие её окна уже есть. В тестах подменяется.
    var onConnecting: (RemoteProgram) -> Void = { AdminOffer.shared.connecting($0) }
    /// Сеанс открылся. В тестах подменяется.
    var onConnected: (ConnectionRecord, RemoteProgram) -> Void = { AdminOffer.shared.connected($0, $1) }

    // MARK: Подключение

    private lazy var launcher = WorkspaceLauncher()
    /// Окна, процессы и нажатия в тестах — двойники.
    lazy var connector = RemoteConnector(ax: SystemAXAccess(), launcher: launcher, keyboard: ProcessKeyboard(),
                                         logger: RemoteConnectionsLog())
    private(set) var connection: Task<Void, Never>?
    /// Номер подключения: сообщения и итог прежнего, уже отменённого, не показываются и новому не мешают.
    private var connectionNumber = 0
    /// HUD хода подключения; nil — убрать. В тестах подменяется.
    var showProgress: (RemoteHUDContent?, RemoteProgram, _ waiting: Bool) -> Void = { content, program, waiting in
        if let content { RemoteHUDController.shared.show(content, program: program, waiting: waiting) }
        else { RemoteHUDController.shared.dismiss() }
    }
    /// Ввод пароля администратора; окна, процессы и нажатия в тестах — двойники.
    lazy var adminTyper = AdminPasswordTyper(ax: SystemAXAccess(), launcher: launcher, keyboard: SessionProcessKeyboard(),
                                             logger: RemoteConnectionsLog())
    var adminTask: Task<Void, Never>?
    /// Окно и запись, про которые спросили «Отправить Ctrl+Alt+Del на …?».
    var ctrlAltDelPending: (AdminPasswordTyper.Session, ConnectionRecord)?
    /// Надписи пункта Ctrl+Alt+Del — из установленной программы. В тестах подменяется.
    lazy var ctrlAltDelLabels: (RemoteProgram) -> CtrlAltDelLabels = { [launcher] program in
        launcher.appURL(bundleID: program.bundleID).map { .load(appURL: $0, program: program) } ?? .builtIn(program)
    }
    /// Окно и запись, про которые спросили «Ввести пароль админа от …?».
    var adminPending: (session: AdminPasswordTyper.Session, record: ConnectionRecord)?
    var pickAdminRecord: (String, RemoteProgram, @escaping (ConnectionRecord) -> Void) -> Void = {
        RemotePaletteController.shared.pick(query: $0, program: $1, $2)
    }
    private var last: (record: ConnectionRecord, program: RemoteProgram, withPassword: Bool)?
    @Published private(set) var isConnecting = false

    /// ↩ на записи открывает подробности, а не подключение: VPN, «Другое», RDP без адреса.
    static func opensDetails(_ record: ConnectionRecord) -> Bool {
        guard let method = record.method else { return false }
        return !(method == .rdp && RDPLink.isValidHost(record.id))
    }

    /// Подключиться: пароль — из файла в момент подключения, ввод — в окно программы (HUD показывает ход).
    /// `withPassword: false` — ⌘↩, только открыть программу на этом ID.
    func connect(_ record: ConnectionRecord, withPassword: Bool = true, program chosen: RemoteProgram? = nil,
                 retry: Bool = false) {
        // RDP — в Windows App; VPN и «Другое» — подробности: AnyDesk/TeamViewer здесь ни при чём.
        if record.method != nil {
            if Self.opensDetails(record) { detailsRecord = record } else { openRDP(record) }
            return
        }
        let previous = connection
        previous?.cancel()
        connectionNumber += 1
        let number = connectionNumber
        RemoteHUDController.shared.onAction = { [weak self] action in self?.handle(action) }
        let ambiguous = snapshot.diagnostics.ambiguousProgramRows.contains(record.sourceRow)
        guard let program = chosen ?? record.resolvedProgram(default: defaultProgramSetting, ambiguous: ambiguous) else {
            last = (record, .anyDesk, withPassword)
            isConnecting = false
            showProgress(.make(.finished(.failed(.programNotSpecified)), program: .anyDesk, record: record), .anyDesk, false)
            return
        }
        last = (record, program, withPassword)
        let request = ConnectRequest(record: record, program: program, withPassword: withPassword, autologin: autologin,
                                     timeoutSeconds: timeoutSeconds, reuseOpenWindow: retry)
        let provider = RemoteProviders.provider(for: program, texts: texts(for: program))
        let store = self.store
        isConnecting = true
        connection = Task { [weak self] in
            // Прежнее подключение сначала заканчивается: у них общие окна программы и общий `connector`.
            await previous?.value
            guard !Task.isCancelled else { return }
            self?.onConnecting(program)
            var opened = false
            let outcome = await self?.connector.connect(request, provider: provider, password: {
                try await store.lookupPassword(for: record)
            }, accountPassword: {
                try await store.lookupSecret(.accountPassword, for: record)
            }, progress: { [weak self] phase in
                if phase == .opening { opened = true }
                guard let self, number == self.connectionNumber else { return }
                self.show(phase, program: program, record: record)
            })
            guard let self, let outcome, number == self.connectionNumber else { return }
            self.isConnecting = false
            // В «Недавние» — только то, что открылось: «не подтверждено» и «сеанс закрыт» туда не попадают.
            if opened, outcome.isSuccess {
                ConnectionLists.noteConnected(record, in: self.prefs)
                self.recents = self.prefs.recentIDs
            }
            // «Не подтверждено» — обычный итог TeamViewer, хотя сеанс открыт: подсказка сама проверит окно и спросит.
            if opened, Self.mayHaveSession(outcome) { self.onConnected(record, program) }
            if outcome == .failed(.entryGone) { self.store.reload() }
            // Запасной путь — вставить ID вручную. Только ID: пароль в буфер обмена не попадает никогда.
            if outcome == .unconfirmed(copyID: true) { self.writePlain(record.id) }
        }
    }

    static func mayHaveSession(_ outcome: ConnectionOutcome) -> Bool {
        switch outcome {
        case .submitted, .unconfirmed: return true
        default: return outcome.isSuccess
        }
    }

    private func show(_ phase: ConnectionPhase, program: RemoteProgram, record: ConnectionRecord) {
        var waiting = false
        switch phase {
        case .waiting: waiting = true
        case .finished(.cancelled): return showProgress(nil, program, false)
        case .finished(let outcome) where outcome.isSuccess && !notifySuccess: return showProgress(nil, program, false)
        default: break
        }
        var content = RemoteHUDContent.make(phase, program: program, record: record)
        // Не подтвердилось или сеанс не выбран — «Диагностика»: роли окон программы и ключи надписей, без текстов.
        if case .finished = phase { content = content.withDiagnostics(connector.lastDiagnostics) }
        showProgress(content, program, waiting)
    }

    /// «Отмена»: сразу, без итога отменённого подключения («Ввод прерван» после своей же отмены сбивает с толку).
    private func cancelConnection() {
        connection?.cancel()
        connectionNumber += 1
        isConnecting = false
        showProgress(nil, last?.program ?? .anyDesk, false)
    }

    func appURL(_ program: RemoteProgram) -> URL? { launcher.appURL(bundleID: program.bundleID) }

    // MARK: RDP, учётка, «Доступ»

    /// Windows App (или прежний Microsoft Remote Desktop); нет — адрес в буфер и нейтральный тост.
    func openRDP(_ record: ConnectionRecord) { openRDP(record, host: record.id, account: record.account) }

    /// `host`/`account` — из записи или из разобранного «Доступа» (запись AnyDesk с RDP в «Доступе»).
    func openRDP(_ record: ConnectionRecord, host: String, account: String) {
        guard let contents = RDPLink.file(host: host, account: account) else { detailsRecord = record; return }
        let who = "\(record.name) · \(host)"
        guard let app = RDPLink.bundleIDs.lazy.compactMap({ self.dialer.appURL(bundleID: $0) }).first else {
            return copyRDPHost(host, title: L("Windows App не установлен — адрес скопирован"))
        }
        guard let file = Self.writeRDPFile(contents, name: record.name) else {
            return copyRDPHost(host, title: L("Windows App не открылся — адрес скопирован"))
        }
        if notifySuccess { showHUD(RemoteHUDContent(tone: .success, title: L("Открываю %@…", "Windows App"), detail: who)) }
        dialer.open(file, withApplicationAt: app) { [weak self] ok in
            guard let self else { return }
            guard ok else { return self.copyRDPHost(host, title: L("Windows App не открылся — адрес скопирован")) }
            ConnectionLists.noteConnected(record, in: self.prefs)
            self.recents = self.prefs.recentIDs
        }
    }

    /// Запасной путь для RDP: адрес — в буфер, причина — в заголовке.
    private func copyRDPHost(_ host: String, title: String) {
        writePlain(host)
        showHUD(RemoteHUDContent(tone: .neutral, title: title,
                                 detail: L("Вставьте адрес в программу удалённого рабочего стола."), actions: [.close]))
    }

    /// `.rdp` во временной папке только для владельца; через минуту удаляется (Windows App его уже прочитал).
    private static func writeRDPFile(_ contents: Data, name: String) -> URL? {
        removeOldRDPFiles(in: FileManager.default.temporaryDirectory)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mu-rdp-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let url = dir.appendingPathComponent(RDPLink.fileName(for: name))
            guard FileManager.default.createFile(atPath: url.path, contents: contents, attributes: [.posixPermissions: 0o600]) else { return nil }
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { try? FileManager.default.removeItem(at: dir) }
            return url
        } catch {
            return nil
        }
    }

    /// Остались от прошлого запуска, если Mac Utils закрыли раньше, чем через минуту: в них адрес и логин.
    static func removeOldRDPFiles(in dir: URL, now: Date = Date()) {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? []
        where url.lastPathComponent.hasPrefix("mu-rdp-") {
            guard let made = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                  now.timeIntervalSince(made) > 60 else { continue }
            try? fm.removeItem(at: url)
        }
    }

    func copyAddress(_ record: ConnectionRecord) { copyPlain(record.id, title: L("Адрес скопирован")) }

    /// HUD и обычная запись в буфер — подменяются в тестах (тесты ничего не показывают и буфер не трогают).
    var showHUD: (RemoteHUDContent) -> Void = { RemoteHUDController.shared.show($0) }
    var writePlain: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    /// Звонки — через UniTalk, `.rdp` — через Windows App; в тестах двойник.
    var dialer: RemoteDialer = WorkspaceDialer()

    /// Не секрет (адрес, телефон) — обычной строкой.
    func copyPlain(_ text: String, title: String) {
        writePlain(text)
        showHUD(RemoteHUDContent(tone: .success, title: title, detail: nil))
    }

    /// Позвонить через UniTalk (`tel:+380…`, обработчик по умолчанию не меняется). UniTalk не установлен, не открылся или номер
    /// не распознан — номер копируется. В журнал номер не пишется.
    @discardableResult
    func call(_ phone: String) -> PhoneCall.Plan {
        let app = dialer.appURL(bundleID: PhoneCall.uniTalkBundleID)
        let plan = PhoneCall.plan(phone, uniTalkInstalled: app != nil)
        switch plan {
        case .call(let url):
            let number = phone.trimmingCharacters(in: .whitespaces)
            if let app {
                dialer.open(url, withApplicationAt: app) { [weak self] ok in
                    if !ok { self?.copyPlain(number, title: L("UniTalk не открылся — номер скопирован")) }
                }
            }
        case .copy(let number, let reason):
            copyPlain(number, title: reason == .noUniTalk ? L("UniTalk не найден — номер скопирован") : L("Номер скопирован"))
        }
        return plan
    }

    /// Секретное поле (пароль, пароль учётки, «Доступ», «Контакты») — из файла сейчас. Вызывающий затирает.
    func readSecret(_ field: ConnectionField, of record: ConnectionRecord) async -> SecretBuffer? {
        try? await store.lookupSecret(field, for: record).secret
    }

    /// Почему секрет не прочитался: записи уже нет (файл поменяли) — так и сказать и обновить список; иначе — про файл.
    private func explainMissingSecret(_ field: ConnectionField, of record: ConnectionRecord) async {
        if case .entryGone? = try? await store.lookupSecret(field, for: record) {
            store.reload()
            showHUD(RemoteHUDContent(tone: .warning, title: L("Записи больше нет в файле"),
                                     detail: L("Файл изменился — запись не найдена. Список обновлён."), actions: [.close]))
        } else {
            showReadFailure()
        }
    }

    /// Пароль учётной записи Windows — из файла сейчас; затирает `AdminPasswordTyper`.
    func lookupAdminPassword(for record: ConnectionRecord) async throws -> PasswordLookup {
        let found = try await store.lookupSecret(.accountPassword, for: record)
        if case .entryGone = found { store.reload() }
        return found
    }

    func showReadFailure() {
        showHUD(RemoteHUDContent(tone: .warning, title: L("Не удалось прочитать файл"),
                                 detail: L("Проверьте, что файл на месте, и повторите."), actions: [.close]))
    }

    /// Скопировать секрет: скрыто от истории буфера, через 30 с буфер очищается, если в нём всё ещё он.
    func copySecret(_ field: ConnectionField, of record: ConnectionRecord) {
        Task { @MainActor [weak self] in
            _ = await self?.copySecretValue(field, of: record,
                                            title: field == .access ? L("«Доступ» скопирован") : L("Пароль учётки скопирован"))
        }
    }

    /// То же с ответом; `title` nil — без HUD (подпись показывает карточка). false — файл не прочитался.
    func copySecretValue(_ field: ConnectionField, of record: ConnectionRecord, title: String? = nil) async -> Bool {
        guard let secret = await readSecret(field, of: record) else {
            await explainMissingSecret(field, of: record)
            return false
        }
        defer { secret.wipe() }
        copyConcealed(secret.withBytes { String(decoding: $0, as: UTF8.self) }, title: title)
        return true
    }

    /// Секрет в буфер: скрыт от истории буфера, через 30 с очищается, если в буфере всё ещё он. `title` nil — без HUD.
    func copyConcealed(_ text: String, title: String?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pasteboard.writeObjects([item])
        let stamp = pasteboard.changeCount
        if let title { showHUD(RemoteHUDContent(tone: .success, title: title, detail: L("Буфер очистится через 30 с."))) }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if NSPasteboard.general.changeCount == stamp { NSPasteboard.general.clearContents() }
        }
    }

    /// Надписи окна пароля — из установленной программы, на всех её языках.
    private func texts(for program: RemoteProgram) -> ProviderTexts {
        guard let url = launcher.appURL(bundleID: program.bundleID) else {
            return ProviderTexts.builtIn(keys: RemoteProviders.keys(for: program))
        }
        return ProviderTexts.load(appURL: url, keys: RemoteProviders.keys(for: program))
    }

    func handle(_ action: RemoteHUDAction) {
        let hud = RemoteHUDController.shared
        switch action {
        case .cancel:
            cancelConnection()
        case .close:
            hud.dismiss()
        case .openAccessibility:
            hud.dismiss()
            Permissions.open(.accessibility)
        case .download:
            hud.dismiss()
            if let program = last?.program { NSWorkspace.shared.open(program.downloadURL) }
        case .diagnostics:
            // Структура — в буфер (только роли, глубина и ключи надписей программы: секретов в ней нет) и в HUD.
            if let lines = hud.current?.structure, !lines.isEmpty { writePlain(lines.joined(separator: "\n")) }
            hud.toggleStructure()
        case .openFile:
            hud.dismiss()
            openFile()
        case .retry:
            guard let last else { return hud.dismiss() }
            connect(last.record, withPassword: last.withPassword, program: last.program, retry: true)
        case .typeAdminPassword:
            hud.dismiss()
            confirmAdminPassword()
        case .sendCtrlAltDel:
            hud.dismiss()
            confirmCtrlAltDel()
        case .choose(let program):
            guard let last else { return hud.dismiss() }
            connect(last.record, withPassword: last.withPassword, program: program)
        }
    }

    /// Глобальные клавиши палитры и пароля администратора — только когда выбран файл подключений: без него функция не нужна,
    /// а зарегистрированная клавиша отнимала бы сочетание у всех программ. Вызывается на каждую смену настроек.
    static func syncHotKey(defaults: UserDefaults = .standard) {
        let hotKeys = HotKeyCenter.shared
        guard hasFile(defaults: defaults) else {
            hotKeys.unregister(id: HotKeyID.remoteConnections)
            hotKeys.unregister(id: HotKeyID.adminPassword)
            return
        }
        let palette = HotKeyAction.remoteConnections.defaultCombo, password = HotKeyAction.adminPassword.defaultCombo
        hotKeys.register(id: HotKeyID.remoteConnections, keyCode: palette.keyCode, modifiers: palette.modifiers) {
            AppRouter.shared.runHotKey(HotKeyID.remoteConnections)
        }
        hotKeys.register(id: HotKeyID.adminPassword, keyCode: password.keyCode, modifiers: password.modifiers) {
            AppRouter.shared.runHotKey(HotKeyID.adminPassword)
        }
    }

    static func hasFile(defaults: UserDefaults = .standard) -> Bool {
        !(defaults.string(forKey: RemotePref.filePath) ?? "").isEmpty
    }

    /// Новая вкладка «Удалённые» — один раз, сразу после «Редактора» (или в конец).
    static func addPanelTabOnce(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: RemotePref.panelTabAdded) else { return }
        defaults.set(true, forKey: RemotePref.panelTabAdded)
        var tabs = (defaults.string(forKey: Pref.toolsPanelTabs) ?? PanelTabs.defaultValue).split(separator: ",").map(String.init)
        guard !tabs.contains(SettingsSection.remote.rawValue) else { return }
        tabs.insert(SettingsSection.remote.rawValue, at: tabs.firstIndex(of: "textEditor").map { $0 + 1 } ?? tabs.count)
        defaults.set(tabs.joined(separator: ","), forKey: Pref.toolsPanelTabs)
    }
}
