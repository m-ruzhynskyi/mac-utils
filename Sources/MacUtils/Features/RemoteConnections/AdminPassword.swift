import MURemoteConnections
import MUCore
import MUDesign

/// «Ввести пароль админа» (⌃⌥⌘U, меню 🔧, запись в списке и её карточка): пароль учётной записи из файла — в открытый
/// сеанс AnyDesk/TeamViewer. Проверки окна и ввод — в `AdminPasswordTyper`, здесь — чьё подключение и сообщения.
extension RemoteConnectionsCenter {
    /// `chosen` — запись, у которой нажали кнопку; nil — сеанс, который сейчас впереди.
    func typeAdminPassword(for chosen: ConnectionRecord? = nil) {
        guard adminTask == nil else { return }
        RemoteHUDController.shared.onAction = { [weak self] in self?.handle($0) }
        adminPending = nil
        runAdmin { await $0.startAdminPassword(chosen) }
    }

    /// «Ввести пароль админа» в вопросе: в то же окно и для той же записи, что были названы.
    func confirmAdminPassword() {
        guard adminTask == nil, let (session, record) = adminPending else { return }
        adminPending = nil
        runAdmin { await $0.enterAdminPassword(session, record, confirmed: true) }
    }

    private func runAdmin(_ work: @escaping (RemoteConnectionsCenter) async -> Void) {
        adminTask = Task { [weak self] in
            if let self { await work(self) }
            self?.adminTask = nil
        }
    }

    private func startAdminPassword(_ chosen: ConnectionRecord?) async {
        guard fileURL != nil else {
            return showHUD(RemoteHUDContent(tone: .warning, title: L("Файл подключений не выбран"),
                                            detail: L("Пароль берётся из вашего файла подключений — выберите его."),
                                            actions: [.openFile, .close]))
        }
        // Окно запоминаем сразу: пока читается файл, человек мог бы переключиться.
        let found = chosen == nil ? adminTyper.frontSession()
                                  : await adminTyper.session(of: chosen!.program(default: defaultProgram))
        let session: AdminPasswordTyper.Session
        switch found {
        case .success(let s): session = s
        case .failure(let error): return showHUD(.adminPassword(error.failure, record: chosen))
        }
        if let chosen { return await enterAdminPassword(session, chosen) }
        guard await recordsReady() else { return showHUD(.adminPassword(.fileUnavailable(.unavailable), record: nil)) }
        switch SessionTitle.match(session.title, program: session.program, records: snapshot.records) {
        case .one(let record): await enterAdminPassword(session, record)
        case .notInFile: showHUD(.adminPassword(.notInFile, record: nil))
        case .ask(let query):
            pickAdminRecord(query, session.program) { [weak self] record in
                guard let self, self.adminTask == nil else { return }
                self.runAdmin { await $0.enterAdminPassword(session, record) }
            }
        }
    }

    private func enterAdminPassword(_ session: AdminPasswordTyper.Session, _ record: ConnectionRecord, confirmed: Bool = false) async {
        let failure = await adminTyper.type(into: session, record: record, among: snapshot.records, confirmed: confirmed) {
            try await self.lookupAdminPassword(for: record)
        }
        if failure == .needsConfirmation {
            adminPending = (session, record)
            return showHUD(.adminPasswordQuestion(record, window: session.title))
        }
        if let failure { return showHUD(.adminPassword(failure, record: record)) }
        if notifySuccess { showHUD(.adminPasswordTyped(record)) }
    }

    /// Из подсказки (`AdminOffer`) после щелчка человека: те же проверки, что и по кнопке.
    func typeOfferedPassword(into session: AdminPasswordTyper.Session, record: ConnectionRecord, confirmed: Bool,
                             stillAsked: @escaping () async -> Bool) async -> AdminPasswordFailure? {
        guard adminTask == nil else { return .interrupted(partial: false) }
        var failure: AdminPasswordFailure?
        runAdmin { center in
            failure = await center.adminTyper.type(into: session, record: record, among: center.snapshot.records, confirmed: confirmed,
                                                   stillAsked: stillAsked) { try await center.lookupAdminPassword(for: record) }
        }
        await adminTask?.value
        return failure
    }

    // MARK: Ctrl+Alt+Del

    /// Кнопка в карточке записи: действием самой программы, в её открытый сеанс.
    func sendCtrlAltDel(to record: ConnectionRecord) {
        guard adminTask == nil else { return }
        RemoteHUDController.shared.onAction = { [weak self] in self?.handle($0) }
        ctrlAltDelPending = nil
        runAdmin { center in
            switch await center.adminTyper.session(of: record.program(default: center.defaultProgram)) {
            case .success(let session): await center.sendCtrlAltDel(session, record)
            case .failure(let error): center.showHUD(.ctrlAltDel(error.failure, record: record))
            }
        }
    }

    func confirmCtrlAltDel() {
        guard adminTask == nil, let (session, record) = ctrlAltDelPending else { return }
        ctrlAltDelPending = nil
        runAdmin { await $0.sendCtrlAltDel(session, record, confirmed: true) }
    }

    private func sendCtrlAltDel(_ session: AdminPasswordTyper.Session, _ record: ConnectionRecord, confirmed: Bool = false) async {
        let failure = await adminTyper.sendCtrlAltDel(into: session, record: record, among: snapshot.records,
                                                      labels: ctrlAltDelLabels(session.program), confirmed: confirmed)
        if failure == .needsConfirmation {
            ctrlAltDelPending = (session, record)
            return showHUD(.ctrlAltDelQuestion(record, window: session.title))
        }
        if let failure { return showHUD(.ctrlAltDel(failure, record: record)) }
        if notifySuccess { showHUD(.ctrlAltDelSent(record)) }
    }

    /// Из подсказки (`AdminOffer`) после щелчка человека.
    func sendOfferedCtrlAltDel(into session: AdminPasswordTyper.Session, record: ConnectionRecord, confirmed: Bool,
                               stillAsked: @escaping () async -> Bool) async -> AdminPasswordFailure? {
        guard adminTask == nil else { return .interrupted(partial: false) }
        var failure: AdminPasswordFailure?
        runAdmin { center in
            failure = await center.adminTyper.sendCtrlAltDel(into: session, record: record, among: center.snapshot.records,
                                                             labels: center.ctrlAltDelLabels(session.program), confirmed: confirmed,
                                                             stillAsked: stillAsked)
        }
        await adminTask?.value
        return failure
    }

    /// Список может ещё читаться: сочетание нажали сразу после запуска.
    private func recordsReady() async -> Bool {
        start()
        for _ in 0..<100 {
            switch state {
            case .ready: return true
            case .noFile, .loading: try? await Task.sleep(for: .milliseconds(50))
            case .unavailable, .cloudNotDownloaded, .failed: return false
            }
        }
        return false
    }
}

extension RemoteHUDContent {
    static func adminPasswordTyped(_ record: ConnectionRecord) -> RemoteHUDContent {
        RemoteHUDContent(tone: .success, title: L("Пароль админа введён"),
                         detail: L("%@. Не подошёл? Включите на том компьютере английскую раскладку.", record.name))
    }

    /// Заголовок окна не называет запись точно: решает человек, видя и её название, и заголовок.
    static func adminPasswordQuestion(_ record: ConnectionRecord, window: String) -> RemoteHUDContent {
        RemoteHUDContent(tone: .warning, title: L("Ввести пароль админа от «%@»?", record.name),
                         detail: L("В заголовке окна «%@» нет точного ID этой записи. Убедитесь, что открыт тот самый компьютер.", window),
                         actions: [.typeAdminPassword, .close])
    }

    static func ctrlAltDelSent(_ record: ConnectionRecord) -> RemoteHUDContent {
        RemoteHUDContent(tone: .success, title: L("Ctrl+Alt+Del отправлен"), detail: record.name)
    }

    static func ctrlAltDelQuestion(_ record: ConnectionRecord, window: String) -> RemoteHUDContent {
        RemoteHUDContent(tone: .warning, title: L("Отправить Ctrl+Alt+Del на «%@»?", record.name),
                         detail: L("В заголовке окна «%@» нет точного ID этой записи. Убедитесь, что открыт тот самый компьютер.", window),
                         actions: [.sendCtrlAltDel, .close])
    }

    static func ctrlAltDel(_ failure: AdminPasswordFailure, record: ConnectionRecord) -> RemoteHUDContent {
        let title = L("Ctrl+Alt+Del не отправлен")
        switch failure {
        case .noAccessibility:
            return RemoteHUDContent(tone: .warning, title: title, detail: L("Нет доступа «Универсальный доступ»."), actions: [.openAccessibility, .close])
        case .noSession, .mainWindow, .notRemoteScreen:
            return RemoteHUDContent(tone: .warning, title: title, detail: L("Откройте окно сеанса, щёлкните по удалённому экрану и повторите."), actions: [.close])
        case .otherSession:
            return RemoteHUDContent(tone: .warning, title: title, detail: L("Впереди не «%@».", record.name), actions: [.close])
        case .noCtrlAltDel(let program):
            return RemoteHUDContent(tone: .warning, title: title, detail: L("Не удалось нажать этот пункт в %@. Выберите его сами в меню «Действия» окна сеанса.", program.title),
                                    actions: [.close])
        case .untrustedProgram: return adminPassword(failure, record: record)
        default:
            return RemoteHUDContent(tone: .warning, title: title, detail: L("Окно или экран сменились. Повторите."), actions: [.close])
        }
    }

    static func adminPassword(_ failure: AdminPasswordFailure, record: ConnectionRecord?) -> RemoteHUDContent {
        let name = record?.name ?? ""
        switch failure {
        case .noAccessibility:
            return RemoteHUDContent(tone: .warning, title: L("Пароль не введён"),
                                    detail: L("Нет доступа «Универсальный доступ». Введите пароль вручную."),
                                    actions: [.openAccessibility, .close])
        case .noSession:
            return RemoteHUDContent(tone: .warning, title: L("Нет открытого сеанса"),
                                    detail: L("Откройте окно сеанса AnyDesk или TeamViewer, поставьте курсор в поле пароля и повторите."),
                                    actions: [.close])
        case .notRemoteScreen(let program):
            return RemoteHUDContent(tone: .warning, title: L("Щёлкните по удалённому экрану"),
                                    detail: L("Сейчас впереди поле или окно самого %@. Поставьте курсор в поле пароля на удалённом экране и повторите.", program.title),
                                    actions: [.close])
        case .mainWindow(let program):
            return RemoteHUDContent(tone: .warning, title: L("Впереди главное окно %@", program.title),
                                    detail: L("Это не сеанс — пароль не введён. Откройте окно подключения, поставьте курсор в поле пароля и повторите."),
                                    actions: [.close])
        case .needsConfirmation:
            return RemoteHUDContent(tone: .warning, title: L("Пароль не введён"), actions: [.close])
        case .untrustedProgram(let program):
            return RemoteHUDContent(tone: .danger, title: L("Подпись %@ не подтверждена", program.title),
                                    detail: L("Пароль не введён: запущенная программа подписана не разработчиком %@.", program.title),
                                    actions: [.close])
        case .promptGone:
            return RemoteHUDContent(tone: .warning, title: L("Запроса пароля уже нет"),
                                    detail: L("Экран изменился, пока вы нажимали. Ничего не введено."), actions: [.close])
        case .noCtrlAltDel: return RemoteHUDContent(tone: .warning, title: L("Ctrl+Alt+Del не отправлен"), actions: [.close])
        case .notInFile:
            return RemoteHUDContent(tone: .warning, title: L("Этого подключения нет в файле"),
                                    detail: L("Пароль не введён. Добавьте компьютер с этим ID в файл подключений."),
                                    actions: [.openFile, .close])
        case .otherSession:
            return RemoteHUDContent(tone: .warning, title: L("Открыт другой сеанс"),
                                    detail: L("Впереди не «%@» — пароль не введён.", name), actions: [.close])
        case .noPassword:
            return RemoteHUDContent(tone: .warning, title: L("Пароля админа нет в файле"),
                                    detail: L("Заполните «Пароль учётной записи» для «%@».", name), actions: [.openFile, .close])
        case .entryGone:
            return RemoteHUDContent(tone: .warning, title: L("Записи больше нет в файле"),
                                    detail: L("Файл изменился — запись не найдена. Список обновлён."), actions: [.close])
        case .fileUnavailable(let code):
            return RemoteHUDContent(tone: .danger, title: L("Файл подключений не прочитан"),
                                    detail: code == .locked ? L("Файл занят другой программой — попробуйте ещё раз.")
                                                            : L("Проверьте, что файл на месте, и повторите."), actions: [.close])
        case .unsupportedCharacters:
            return RemoteHUDContent(tone: .warning, title: L("Введите пароль вручную"),
                                    detail: L("В пароле есть символы, которых нет на английской раскладке. Ничего не введено."),
                                    actions: [.close])
        case .capsLock:
            return RemoteHUDContent(tone: .warning, title: L("Выключите Caps Lock"),
                                    detail: L("С ним пароль введётся неверно. Ничего не введено."), actions: [.close])
        case .modifiersHeld:
            return RemoteHUDContent(tone: .warning, title: L("Отпустите клавиши и повторите"),
                                    detail: L("Пока зажаты Control, Option, Command или Shift, пароль вводить нельзя."), actions: [.close])
        case .interrupted(let partial):
            return RemoteHUDContent(tone: .warning, title: L("Ввод прерван"),
                                    detail: partial ? L("Окно или фокус сменились. Enter не нажат — сотрите в поле начало пароля и повторите.")
                                                    : L("Окно или фокус сменились. Ничего не введено."), actions: [.close])
        }
    }
}
