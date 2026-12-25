import Foundation

/// Что подключить.
public struct ConnectRequest: Sendable {
    public var record: ConnectionRecord
    public var program: RemoteProgram
    /// false — ⌘↩ «без пароля»: только открыть программу на этом ID.
    public var withPassword: Bool
    /// Поставить в окне пароля галочку «входить автоматически» (если она есть).
    public var autologin: Bool
    /// Сколько ждать окно пароля или открытый сеанс. Пока открыто промежуточное окно программы, время не идёт.
    public var timeoutSeconds: Int
    /// Повтор после «Ввод прерван»: вводить можно и в окно пароля, которое открыло прерванное подключение
    /// к этой же записи. Другие открытые окна пароля по-прежнему не наши.
    public var reuseOpenWindow: Bool

    public init(record: ConnectionRecord, program: RemoteProgram, withPassword: Bool = true, autologin: Bool = false,
                timeoutSeconds: Int = 20, reuseOpenWindow: Bool = false) {
        self.record = record
        self.program = program
        self.withPassword = withPassword
        self.autologin = autologin
        self.timeoutSeconds = timeoutSeconds
        self.reuseOpenWindow = reuseOpenWindow
    }
}

/// Ход подключения для HUD.
public enum ConnectionPhase: Equatable, Sendable {
    case opening
    /// Жду окно пароля: прошло `elapsed` из `timeout` секунд.
    case waiting(elapsed: Int, timeout: Int)
    /// Программа показала промежуточное окно; таймаут стоит, пока оно открыто.
    case intermediate(IntermediateWindow)
    /// Ссылка не подставила ID — вписываю его в поле программы и нажимаю «Connect».
    case typingID
    /// Пароль введён и отправлен, жду ответа программы.
    case entered
    case finished(ConnectionOutcome)
}

public enum IntermediateWindow: Equatable, Sendable {
    /// «Terminal Session»: «Console» выбран, «Connect» нажат.
    case sessionChoice
    /// «Terminal Session» само не прошло (нет «Connect», «Console» не выбрался или окно не ушло) — пусть пользователь
    /// выберет «Console» и нажмёт «Connect»; пароль введём после.
    case chooseConsole
    /// Программа соединяется или ждёт, пока та сторона примет запрос.
    case remoteSide
    /// Незнакомое окно — ничего не нажимаем, ждём.
    case unknown
}

public enum ConnectionOutcome: Equatable, Sendable {
    /// Окно пароля закрылось после ввода, отказа нет.
    case connected
    /// Пароль отправлен, а признака открытого сеанса нет (окно ещё открыто или программа молчит). Не успех.
    case submitted
    /// Пароль отправлен, а программа закрыла сеанс не из-за пароля (сеть, отказ той стороны и т. п.).
    case sessionClosed
    /// Окна пароля не было, сеанс открыт: программа помнит этот компьютер.
    case connectedWithoutPassword
    /// К таймауту нет ни окна пароля, ни открытого сеанса. `copyID` — посоветовать вставить ID вручную.
    case unconfirmed(copyID: Bool)
    /// Программа открыта на этом ID, пароль не вводился.
    case openedWithoutPassword(NoPasswordReason)
    /// «Terminal Session» не закрылось за `promptTimeout` (до пароля или после него): сеанс не выбран. Не успех.
    case sessionNotChosen
    case cancelled
    case failed(ConnectionFailure)

    public enum NoPasswordReason: String, Equatable, Sendable {
        /// ⌘↩.
        case userChoice
        /// В файле у записи пароля нет.
        case notInFile
    }

    /// Код для журнала.
    public var code: String {
        switch self {
        case .connected: return "connected"
        case .submitted: return "submitted"
        case .sessionClosed: return "closed"
        case .connectedWithoutPassword: return "auto"
        case .unconfirmed: return "unconfirmed"
        case .openedWithoutPassword(let r): return "opened_\(r == .userChoice ? "user" : "nopassword")"
        case .sessionNotChosen: return "sessionchoice"
        case .cancelled: return "cancelled"
        case .failed(let f): return "failed_\(f.code)"
        }
    }

    public var isSuccess: Bool {
        switch self {
        case .connected, .connectedWithoutPassword, .openedWithoutPassword: return true
        case .submitted, .sessionClosed, .unconfirmed, .sessionNotChosen, .cancelled, .failed: return false
        }
    }
}

/// Ошибки из дизайна (m07/m07b).
public enum ConnectionFailure: Equatable, Sendable {
    /// Программа открыта, но «Универсального доступа» нет — пароль не введён.
    case noAccessibility
    case notInstalled
    case launchFailed
    /// Алиас `имя@ad` у программы без алиасов.
    case aliasNotSupported
    /// В файле обе программы, у строки программа не указана — выбрать.
    case programNotSpecified
    /// Окно пароля есть, поля нет (или в него не попасть). `structure` — роли элементов окна, без надписей и значений.
    case fieldNotFound(structure: [String])
    case wrongPassword
    /// Впереди оказалась другая программа или фокус ушёл из поля — ввод прерван, пароль не отправлен.
    case focusLost
    /// Процесс с нужным bundle id подписан не тем разработчиком (или подпись не проверилась) — пароль не вводится.
    case untrustedProgram
    /// Записи больше нет в файле.
    case entryGone
    /// Файл не прочитался в момент подключения.
    case fileUnavailable(ConnectionsError.Code)

    public var code: String {
        switch self {
        case .noAccessibility: return "accessibility"
        case .notInstalled: return "notinstalled"
        case .launchFailed: return "launch"
        case .aliasNotSupported: return "alias"
        case .programNotSpecified: return "program"
        case .fieldNotFound: return "nofield"
        case .wrongPassword: return "wrongpassword"
        case .focusLost: return "focus"
        case .untrustedProgram: return "untrusted"
        case .entryGone: return "entrygone"
        case .fileUnavailable(let c): return "file_\(c.rawValue)"
        }
    }
}

/// Подключение с вводом пароля в окно программы. Порядок:
/// 1) программа установлена, ссылка есть; 2) пароль — из файла сейчас, в `SecretBuffer`; 3) открыть ссылку;
/// 4) ждать окно с защищённым полем у процесса с нужным bundle id. Промежуточные окна проходятся сами («Terminal
/// Session» — всегда «Console» и «Connect»; отмену не нажимаем никогда), пока они открыты, таймаут стоит.
/// Вводится пароль программы; пароль учётки — только если его нет, а окно явно просит пароль учётки.
/// Без пароля подключено, только когда виден открытый сеанс; к таймауту его нет — «не подтверждено»;
/// 5) программа впереди, поле её — `AXValue`, не взялось — посимвольно, с проверкой фокуса перед каждым символом;
/// 6) галочка автологина, «ОК»; 7) поле закрылось — подключено, отказ или новое окно пароля — неверный пароль.
/// Пароль затирается при любом исходе.
@MainActor
public final class RemoteConnector {
    public struct Timing: Sendable {
        public var poll = 250
        /// Сколько ждать, пока программа выйдет вперёд.
        public var activation = 1500
        /// Окно пароля без поля дольше этого — «поле не найдено».
        public var fieldGrace = 2000
        /// Сколько после «ОК» ждать ответа программы.
        public var confirm = 8000
        /// Поле закрылось — столько ещё смотрим, не придёт ли отказ.
        public var settle = 1500
        /// Окно этого подключения без диалогов столько времени — сеанс открыт. С запасом: ложный успех хуже, чем «не подтверждено».
        public var sessionSettle = 5000
        /// Программа запущена, а ссылка за это время ничего не открыла — вписать ID в поле самим.
        public var formGrace = 3000
        /// Нажатое нами «Connect» не закрыло промежуточное окно за это время — дальше ждём, ничего не нажимая.
        public var promptGrace = 3000
        /// «Terminal Session» открыто дольше этого — сеанс не выбран, HUD не висит.
        public var promptTimeout = 60_000
        /// Дольше этого не ждём даже с промежуточными окнами: пароль не держится в памяти без конца.
        public var limit = 180_000

        public init() {}
    }

    private let ax: AXAccess
    private let launcher: AppLauncher
    private let keyboard: KeyboardSender
    private let clock: RemoteClock
    private let logger: RemoteLogger?
    public var timing = Timing()
    /// Окно пароля, ввод в которое прервался («Ввод прерван»): «Повторить» для той же записи может вводить только в него.
    private var interrupted: (recordID: String, program: RemoteProgram, pid: Int32, field: AXNode)?
    /// Пароль учётки текущего подключения (читается из файла, только когда его попросят).
    private var accountPassword: (() async throws -> PasswordLookup)?
    /// Окна программы к концу последнего подключения, если оно не подтвердилось или сеанс не выбран: только роли,
    /// глубина, состояние галочек и ключи совпавших надписей программы (`AXTree.diagnostics`). Пусто — нечего показать.
    public private(set) var lastDiagnostics: [String] = []

    public init(ax: AXAccess, launcher: AppLauncher, keyboard: KeyboardSender, clock: RemoteClock = SystemClock(),
                logger: RemoteLogger? = nil) {
        self.ax = ax
        self.launcher = launcher
        self.keyboard = keyboard
        self.clock = clock
        self.logger = logger
    }

    /// `password` вызывается один раз, только если пароль действительно будет вводиться. `accountPassword` —
    /// пароль учётки Windows: только если программа попросит именно его.
    public func connect(_ request: ConnectRequest, provider: RemoteProvider,
                        password: () async throws -> PasswordLookup,
                        accountPassword: (() async throws -> PasswordLookup)? = nil,
                        progress: (ConnectionPhase) -> Void) async -> ConnectionOutcome {
        let started = clock.milliseconds
        var opened = false
        lastDiagnostics = []
        self.accountPassword = request.record.hasAccountPassword ? accountPassword : nil
        defer { self.accountPassword = nil }
        let outcome = await run(request, provider, password, progress, opened: &opened)
        logger?.log(.connection(result: outcome.code, typed: opened, milliseconds: clock.milliseconds - started))
        progress(.finished(outcome))
        return outcome
    }

    // MARK: - Шаги

    private func run(_ request: ConnectRequest, _ provider: RemoteProvider,
                     _ password: () async throws -> PasswordLookup,
                     _ progress: (ConnectionPhase) -> Void, opened: inout Bool) async -> ConnectionOutcome {
        let bundleID = provider.program.bundleID
        guard launcher.isInstalled(bundleID: bundleID) else { return .failed(.notInstalled) }
        guard let url = provider.connectURL(id: request.record.id) else { return .failed(.aliasNotSupported) }

        let trusted = ax.isTrusted
        let typing = request.withPassword && trusted
        // Ссылка может не подставить ID (TeamViewer на главном экране) — тогда смотрим и без ввода пароля.
        let watching = trusted && (typing || provider.fillsConnectForm)
        // До ссылки — только проверка, что запись на месте и пароль в ней есть (прочитан и сразу затёрт): удалённую
        // запись не открываем. Для ввода пароль читается заново, когда найдено его поле, — паузы на промежуточных
        // окнах его в памяти не держат.
        var secret: SecretBuffer?
        defer { secret?.wipe() }
        var hasSecret = false
        if typing {
            switch await readPassword(password) {
            case .success(let s): hasSecret = !s.isEmpty; s.wipe()
            case .failure(let outcome) where outcome == .openedWithoutPassword(.notInFile): hasSecret = false
            case .failure(let outcome): return outcome
            }
        }
        if Task.isCancelled { return .cancelled }

        progress(.opening)
        // Поля пароля, открытые до нас, — не наши (например, окно другого подключения). Исключение — «Повторить»:
        // окно, которое открыло прерванное подключение к этой же записи.
        let retry = request.reuseOpenWindow
            ? interrupted.flatMap { $0.recordID == request.record.id && $0.program == provider.program ? $0 : nil } : nil
        interrupted = nil
        let known = watching ? secureFields(bundleID).filter { f in !(retry.map { $0.field.isSame(as: f) } ?? false) } : []
        let before = watching ? uiProcess(bundleID)?.windows ?? [] : []
        let leftovers = Leftovers(before, provider.texts)
        trace("start", ["typing=\(typing ? 1 : 0)", "watching=\(watching ? 1 : 0)", "secret=\(hasSecret ? 1 : 0)",
                        "processes=\(processes(bundleID).count)", "windows=\(before.count)", "known=\(known.count)"])
        guard launcher.open(url) else { return .failed(.launchFailed) }
        let unconfirmed = ConnectionOutcome.unconfirmed(copyID: provider.copiesIDWhenUnconfirmed)
        guard request.withPassword else {
            return watching ? await openOnly(.userChoice, request, provider, known, before, leftovers, progress) : .openedWithoutPassword(.userChoice)
        }
        guard trusted else { return .failed(.noAccessibility) }
        guard hasSecret || accountPassword != nil else {
            return provider.fillsConnectForm ? await openOnly(.notInFile, request, provider, known, before, leftovers, progress)
                                             : .openedWithoutPassword(.notInFile)
        }

        let target: Target
        let waited = await waitForField(request, provider, known: known, before: before, leftovers, expectsPassword: true, progress)
        trace("waited", ["result=\(waited.code)"])
        switch waited {
        case .found(let t): target = t
        case .session: return .connectedWithoutPassword
        case .timeout: noteDiagnostics(provider); return unconfirmed
        case .neverStarted: return .failed(.launchFailed)
        case .untrusted: return .failed(.untrustedProgram)
        case .noField(let structure): return .failed(.fieldNotFound(structure: structure))
        case .sessionNotChosen: noteDiagnostics(provider); return .sessionNotChosen
        case .cancelled: return .cancelled
        }

        // В защищённое поле окна пароля — пароль программы из записи, что бы окно ни просило: после «Console» AnyDesk
        // может написать «Administrator account password required» — пароль записи вводится и туда (решение
        // пользователя, rc-console; раньше здесь было «пароля нет в файле»).
        // Пароль учётки Windows (и логин, если поле пустое) — только когда пароля программы в записи нет, а окно явно
        // просит пароль учётки. В обычное окно пароля программы пароль учётки не вводится никогда.
        var accountSecret: SecretBuffer?
        defer { accountSecret?.wipe() }
        if hasSecret {
            switch await readPassword(password) {
            case .success(let s) where !s.isEmpty: secret = s
            case .success(let s): s.wipe(); return .openedWithoutPassword(.notInFile)
            case .failure(let outcome): return outcome
            }
        } else if let accountPassword, provider.texts.shows(provider.texts.accountPasswordTexts, in: target.window) != nil {
            switch await readPassword(accountPassword) {
            case .success(let s) where !s.isEmpty: accountSecret = s
            case .success(let s): s.wipe(); return .openedWithoutPassword(.notInFile)
            case .failure(let outcome): return outcome
            }
            fillLogin(request.record.account, in: target, provider.texts)
        } else {
            return .openedWithoutPassword(.notInFile)
        }
        guard let typed = accountSecret ?? secret else { return .openedWithoutPassword(.notInFile) }

        opened = true
        let outcome: ConnectionOutcome
        if let failure = await enter(typed, into: target, request, provider) {
            outcome = .failed(failure)
        } else {
            typed.wipe()
            progress(.entered)
            outcome = await confirm(target, provider, request.record, known: known, before: before, leftovers)
        }
        if outcome == .failed(.focusLost) {
            interrupted = (request.record.id, provider.program, target.pid, target.field)
        }
        return outcome
    }

    private enum Read { case success(SecretBuffer), failure(ConnectionOutcome) }

    /// Пароль из файла: пустой/нет пароля — `openedWithoutPassword(.notInFile)`, записи нет, файл не читается — свой исход.
    private func readPassword(_ password: () async throws -> PasswordLookup) async -> Read {
        do {
            switch try await password() {
            case .found(let s): return .success(s)
            case .noPassword: return .failure(.openedWithoutPassword(.notInFile))
            case .entryGone: return .failure(.failed(.entryGone))
            }
        } catch let error as ConnectionsError {
            return .failure(.failed(.fileUnavailable(error.code)))
        } catch {
            return .failure(Task.isCancelled ? .cancelled : .failed(.fileUnavailable(.unavailable)))
        }
    }

    /// Без ввода пароля, но с проверкой, что программа открылась на этом ID (иначе — вписать его самим).
    private func openOnly(_ reason: ConnectionOutcome.NoPasswordReason, _ request: ConnectRequest, _ provider: RemoteProvider,
                          _ known: [AXNode], _ before: [AXNode], _ leftovers: Leftovers,
                          _ progress: (ConnectionPhase) -> Void) async -> ConnectionOutcome {
        let waited = await waitForField(request, provider, known: known, before: before, leftovers, expectsPassword: false, progress)
        trace("waited", ["result=\(waited.code)"])
        switch waited {
        case .found, .noField: return .openedWithoutPassword(reason)
        case .session: return .connectedWithoutPassword
        case .sessionNotChosen: noteDiagnostics(provider); return .sessionNotChosen
        case .timeout: noteDiagnostics(provider); return .unconfirmed(copyID: provider.copiesIDWhenUnconfirmed)
        case .neverStarted: noteDiagnostics(provider); return .unconfirmed(copyID: provider.copiesIDWhenUnconfirmed)
        case .untrusted: return .failed(.untrustedProgram)
        case .cancelled: return .cancelled
        }
    }

    /// «Диагностика» для итога — всегда, даже без процесса и окон: процессы программы (только нужный bundle id), у каждого
    /// число окон и код ошибки AX, затем окна (роли, глубина, ключи надписей). Без надписей, значений, имён и ID.
    /// Та же сводка — строкой в журнал.
    private func noteDiagnostics(_ provider: RemoteProvider) {
        let bundleID = provider.program.bundleID
        let pids = processes(bundleID)
        var lines = ["# processes: \(pids.count)" + (pids.isEmpty ? ", pid found: no" : ", pid found: yes")]
        var all: [AXNode] = []
        for (index, pid) in pids.enumerated() {
            let windows = ax.windows(ofProcess: pid)
            let error = ax.windowsError(ofProcess: pid)
            let team = launcher.teamID(ofProcess: pid) == provider.program.teamID
            lines.append("# process \(index + 1): windows \(windows.count)\(error.map { ", ax error \($0)" } ?? ""), "
                         + "signature \(team ? "ok" : "no")")
            lines += AXTree.diagnostics(of: windows, texts: provider.texts)
            all += windows
        }
        lastDiagnostics = lines
        let scan = AXTree.summary(of: all, texts: provider.texts)
        trace("scan", ["processes=\(pids.count)", "windows=\(all.count)", "nodes=\(scan.nodes)", "depth=\(scan.depth)",
                       "full=\(scan.full ? 1 : 0)"] + scan.keys.prefix(16).map { "key=" + Self.logKey($0) })
    }

    /// Процессы программы с нужным bundle id: сначала обычное приложение (`AppLauncher.runningProcesses`).
    private func processes(_ bundleID: String) -> [Int32] {
        launcher.runningProcesses(bundleID: bundleID).filter { launcher.bundleID(ofProcess: $0) == bundleID }
    }

    /// Процесс интерфейса программы: первый с окнами (у AnyDesk процессы `--control` и `--local-service` с тем же
    /// bundle id окон не имеют — с ними карточка «Terminal Session» не находилась, rc-console3); окон нет ни у кого —
    /// первый. `index` — его номер среди `count` процессов (для журнала).
    private func uiProcess(_ bundleID: String) -> (pid: Int32, windows: [AXNode], index: Int, count: Int)? {
        let pids = processes(bundleID)
        for (index, pid) in pids.enumerated() {
            let windows = ax.windows(ofProcess: pid)
            if !windows.isEmpty { return (pid, windows, index, pids.count) }
        }
        return pids.first.map { ($0, [], 0, pids.count) }
    }

    /// Строка журнала: этап и поля из чисел и кодов.
    private func trace(_ stage: String, _ fields: [String]) {
        logger?.log(.trace(stage: stage, fields: fields))
    }

    /// Ключ строки программы для журнала: только буквы, цифры и «_» (`ad.dlg.terminal.title` → `ad_dlg_terminal_title`).
    static func logKey(_ key: String) -> String {
        String(key.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "_" })
    }

    /// Поле логина в окне пароля учётки: только если оно пустое и стоит рядом с полем пароля (не адресная строка
    /// главного окна).
    private func fillLogin(_ account: String, in target: Target, _ texts: ProviderTexts) {
        guard !account.isEmpty,
              let login = AXTree.nearest(to: target.field, in: Self.passwordScope(target, texts), where: AXTree.isTextInput),
              login.processID == target.pid, login.valueLength == 0 else { return }
        _ = login.setText(account)
    }

    /// Процесс — та программа: bundle id и Team ID действительной подписи.
    private func isGenuine(_ pid: Int32, _ program: RemoteProgram) -> Bool {
        launcher.bundleID(ofProcess: pid) == program.bundleID && launcher.teamID(ofProcess: pid) == program.teamID
    }

    private struct Target {
        let pid: Int32
        let window: AXNode
        let field: AXNode
        /// Окна этого подключения, замеченные до пароля (окно сеанса AnyDesk с диалогами внутри).
        var tracked: [AXNode] = []
    }

    private enum Wait {
        case found(Target)
        /// Сеанс открыт без окна пароля.
        case session
        case timeout
        case neverStarted
        case noField([String])
        case untrusted
        /// «Terminal Session» открыто дольше `promptTimeout`.
        case sessionNotChosen
        case cancelled

        var code: String {
            switch self {
            case .found: return "field"
            case .session: return "session"
            case .timeout: return "timeout"
            case .neverStarted: return "noprocess"
            case .noField: return "nofield"
            case .untrusted: return "untrusted"
            case .sessionNotChosen: return "sessionchoice"
            case .cancelled: return "cancelled"
            }
        }
    }

    /// Поля пароля, открытые до ссылки, — во всех процессах программы.
    private func secureFields(_ bundleID: String) -> [AXNode] {
        processes(bundleID).flatMap(ax.windows(ofProcess:)).flatMap { AXTree.all(in: $0, where: AXTree.isSecureField) }
    }

    /// Ждём окно пароля. Пока открыто промежуточное окно программы, время ожидания не идёт (но не дольше `limit`).
    /// `expectsPassword`: пароль в файле есть и ждётся его окно. Тогда тишина в окне — не сеанс: AnyDesk может
    /// ещё соединяться, ничего не показывая, а окно пароля придёт позже. Сеанс — только надпись программы
    /// («Waiting for image») или, к концу таймаута, спокойное новое окно с ID в заголовке.
    private func waitForField(_ request: ConnectRequest, _ provider: RemoteProvider, known: [AXNode], before: [AXNode],
                              _ leftovers: Leftovers, expectsPassword: Bool, _ progress: (ConnectionPhase) -> Void) async -> Wait {
        let bundleID = provider.program.bundleID
        let texts = provider.texts
        let timeout = max(request.timeoutSeconds, 1) * 1000
        let start = clock.milliseconds
        var last = start
        var counted = 0
        var paused = false
        var shownSecond = -1
        var shownWindow: IntermediateWindow?
        var sawProcess = false
        var processSince: Int?
        var passwordWindowSince: Int?
        var calmSince: Int?
        var formFilled = false
        var calmEnough = false
        var promptSince: Int?
        var watch = SessionWatch()
        var traced = ""
        var promptStep: PromptResult?
        while true {
            let now = clock.milliseconds
            if !paused { counted += now - last }
            last = now
            var intermediate: IntermediateWindow?
            let ui = uiProcess(bundleID)
            if let ui {
                let pid = ui.pid
                guard launcher.teamID(ofProcess: pid) == provider.program.teamID else { return .untrusted }
                sawProcess = true
                let firstSeen = processSince ?? now
                processSince = firstSeen
                let windows = ui.windows
                let fresh = leftovers.drop(from: windows, texts)
                var bare: AXNode?
                var blocked = false
                var prompted = false
                for window in windows {
                    // Промежуточное окно — раньше поля: в «Terminal Session» может быть своё поле, не для нашего пароля.
                    if let marker = texts.shows(texts.promptTexts, in: window) {
                        watch.track(window)
                        blocked = true
                        prompted = true
                        let result = continuePrompt(marker, in: window, texts, &watch, now: now)
                        if result != promptStep {
                            promptStep = result
                            trace("prompt", result.fields + ["key=" + Self.logKey(texts.matchedKeys[ProviderTexts.key(
                                AXTree.names(of: marker).first ?? "")] ?? "none")])
                        }
                        intermediate = result.continues ? .sessionChoice : .chooseConsole
                        continue
                    }
                    let fields = AXTree.all(in: window, where: AXTree.isSecureField)
                    if let field = fields.first(where: { f in !known.contains { $0.isSame(as: f) } }) {
                        return .found(Target(pid: pid, window: window, field: field, tracked: watch.windows))
                    }
                    if !fields.isEmpty { continue }   // окно пароля другого подключения
                    if texts.isPasswordWindow(window) {
                        bare = window
                        watch.track(window)
                        continue
                    }
                    let isLeftover = !fresh.contains { $0.isSame(as: window) }
                    if !isLeftover, texts.shows(texts.sessionTexts, in: window) != nil { return .session }
                    if texts.shows(texts.progressTexts, in: window) != nil {
                        watch.track(window)
                        blocked = true
                        intermediate = intermediate ?? .remoteSide
                        continue
                    }
                    if texts.shows(texts.closedTexts, in: window) != nil || texts.isRejection(window) {
                        if isLeftover { continue }   // осталось от прошлой попытки — не про это подключение
                        blocked = true   // сеанс не открылся — ждём до таймаута, успехом не считаем
                        continue
                    }
                    let isNew = !before.contains { $0.isSame(as: window) }
                    if isNew, Self.isDialog(window) {
                        blocked = true
                        intermediate = intermediate ?? .unknown
                        continue
                    }
                    if isNew, Self.title(of: window, matches: request.record) { watch.track(window, titled: true) }
                }
                // «Terminal Session» не уходит — не висим вечно: пользователю — подсказка, итог не успех.
                if prompted {
                    let since = promptSince ?? now
                    promptSince = since
                    if now - since >= timing.promptTimeout { return .sessionNotChosen }
                } else {
                    promptSince = nil
                }
                if let bare {
                    let since = passwordWindowSince ?? now
                    passwordWindowSince = since
                    if now - since >= timing.fieldGrace { return .noField(AXTree.structure(of: bare)) }
                } else {
                    passwordWindowSince = nil
                }

                // Окно этого подключения открыто и без диалогов — сеанс (пока ждём пароль — только окно с ID в заголовке).
                let calm = !blocked && bare == nil
                    && fresh.contains { w in watch.isTracked(w) && (!expectsPassword || watch.isTitled(w)) }
                if calm {
                    let since = calmSince ?? now
                    calmSince = since
                    if !expectsPassword, now - since >= timing.sessionSettle { return .session }
                } else {
                    calmSince = nil
                }
                calmEnough = calmSince.map { now - $0 >= timing.sessionSettle } ?? false

                // Ссылка ничего не открыла — вписать ID в поле главного окна и нажать «Connect».
                if provider.fillsConnectForm, !formFilled, !watch.any, !blocked, bare == nil,
                   now - firstSeen >= timing.formGrace, let form = connectForm(in: windows, texts) {
                    formFilled = true
                    progress(.typingID)
                    shownSecond = -1
                    if await fill(form, id: request.record.id, pid: pid, provider) { counted = 0 }
                    last = clock.milliseconds
                    if Task.isCancelled { return .cancelled }
                    continue
                }
            }
            paused = intermediate != nil
            let state = "processes=\(ui?.count ?? 0) ui=\(ui.map { $0.index + 1 } ?? 0) windows=\(ui?.windows.count ?? 0) "
                + "state=\(intermediate.map { "\($0)" } ?? "waiting")"
            if state != traced {
                traced = state
                trace("wait", [state, "ms=\(clock.milliseconds - start)", "counted=\(counted)"])
            }
            if clock.milliseconds - start >= timing.limit || counted >= timeout {
                if promptSince != nil { return .sessionNotChosen }
                if expectsPassword, calmEnough { return .session }
                return sawProcess ? .timeout : .neverStarted
            }
            if let intermediate {
                if intermediate != shownWindow { progress(.intermediate(intermediate)) }
                shownWindow = intermediate
            } else {
                if shownWindow != nil { shownWindow = nil; shownSecond = -1 }
                if counted / 1000 != shownSecond {
                    shownSecond = counted / 1000
                    progress(.waiting(elapsed: shownSecond, timeout: max(request.timeoutSeconds, 1)))
                }
            }
            do { try await clock.sleep(milliseconds: timing.poll) } catch { return .cancelled }
            if Task.isCancelled { return .cancelled }
        }
    }

    /// Окна этого подключения и кнопки, которые мы уже нажали.
    private struct SessionWatch {
        private(set) var windows: [AXNode] = []
        /// Новые окна с ID записи в заголовке.
        private(set) var titled: [AXNode] = []
        var pressed: [(button: AXNode, at: Int)] = []

        init(_ windows: [AXNode] = []) { self.windows = windows }

        var any: Bool { !windows.isEmpty }
        mutating func track(_ window: AXNode, titled isTitled: Bool = false) {
            if !isTracked(window) { windows.append(window) }
            if isTitled, !self.isTitled(window) { titled.append(window) }
        }
        func isTracked(_ window: AXNode) -> Bool { windows.contains { $0.isSame(as: window) } }
        func isTitled(_ window: AXNode) -> Bool { titled.contains { $0.isSame(as: window) } }
    }

    /// Диалог или лист, открытый после ссылки.
    private static func isDialog(_ window: AXNode) -> Bool {
        if ["AXDialog", "AXSystemDialog"].contains(window.subrole ?? "") { return true }
        return window.children.contains { $0.role == "AXSheet" }
    }

    /// Заголовок окна называет этот компьютер: ID (группы цифр через пробел или дефис) или алиас — целиком.
    /// 234 567 890 внутри «1 234 567 890» — другой компьютер: иначе чужое окно сошло бы за открытый сеанс.
    static func title(of window: AXNode, matches record: ConnectionRecord) -> Bool {
        guard let title = window.label?.lowercased(), !title.isEmpty else { return false }
        let id = record.id.lowercased()
        if record.isAlias {
            return title.split { !($0.isLetter || $0.isNumber || "._-@".contains($0)) }.contains { $0 == id }
        }
        guard id.count >= 6, id.allSatisfy(\.isNumber) else { return false }
        let grouped = id.map(String.init).joined(separator: #"[\s\-]?"#)
        let pattern = #"(?<!\d)(?:"# + id + #"|(?<!\d[\s\-])"# + grouped + #")(?!\d)"#
        return title.range(of: pattern, options: .regularExpression) != nil
    }

    /// Окна с отказом, «сеанс закрыт» или «жду изображение», открытые ещё до ссылки (от прошлой попытки): об этом
    /// подключении они ничего не говорят. Надпись из окна ушла — окно снова обычное.
    private final class Leftovers {
        private var windows: [AXNode]

        init(_ before: [AXNode], _ texts: ProviderTexts) { windows = before.filter { Self.speaks($0, texts) } }

        private static func speaks(_ window: AXNode, _ texts: ProviderTexts) -> Bool {
            texts.isRejection(window) || texts.shows(texts.closedTexts, in: window) != nil
                || texts.shows(texts.sessionTexts, in: window) != nil
        }

        /// Окна, чьим надписям об отказе и сеансе можно верить: `current` без оставшихся.
        func drop(from current: [AXNode], _ texts: ProviderTexts) -> [AXNode] {
            guard !windows.isEmpty else { return current }
            windows = windows.compactMap { old in current.first { $0.isSame(as: old) } }.filter { Self.speaks($0, texts) }
            return current.filter { w in !windows.contains { $0.isSame(as: w) } }
        }
    }

    /// «Terminal Session»: всегда «Console» (нажать, если он не выбран), затем «Connect».
    /// «User account» не выбираем никогда — даже если у записи есть логин учётки (решение пользователя, rc-console).
    /// Только кнопки из `promptContinueTitles` и только внутри карточки — «Connect» адресной строки и плиток главного
    /// окна AnyDesk не наши; отмену и закрытие не нажимаем никогда.
    /// «Connect» — когда «Console» читается выбранным, или его состояние не читается, а все другие выборы карточки
    /// читаются невыбранными (в группе радиокнопок это и есть «Console»). Другой выбор выбран или тоже не читается,
    /// «Console» точно не выбран — «Connect» не жмём: следующий опрос попробует снова (rc-console FIX 1, rc-console2 FIX 1).
    /// false — кнопки нет, «Console» не нашёлся или не выбрался, нажатое «Connect» не помогло: ждём пользователя.
    /// Что сделали с «Terminal Session» на этом опросе — для HUD (`continues`) и журнала (`fields`).
    struct PromptResult: Equatable {
        enum Step: String { case pressed, pending, notClosed, noButton, noConsole, consoleOff, othersOn, othersUnknown, pressFailed }
        var step: Step
        /// Состояние «Console»: 1 — выбран, 0 — нет, -1 — не читается, -2 — не найден.
        var console = -2
        var others = 0
        var othersOn = 0

        /// «Connect» нажат сейчас или недавно (ждём, пока окно уйдёт).
        var continues: Bool { step == .pressed || step == .pending }
        var fields: [String] { ["step=\(step.rawValue)", "console=\(console)", "others=\(others)", "othersOn=\(othersOn)"] }
    }

    private func continuePrompt(_ marker: AXNode, in window: AXNode, _ texts: ProviderTexts,
                                _ watch: inout SessionWatch, now: Int) -> PromptResult {
        let isContinue: (AXNode) -> Bool = { $0.role == "AXButton" && ProviderTexts.named($0, texts.promptContinueTitles) }
        let isRadio: (AXNode) -> Bool = { $0.role == "AXRadioButton" }
        let console = Self.consoleChoice(near: marker, in: window, texts)
        // Карточка — ближайший общий контейнер «Console» и надписи окна; без «Console» — три уровня над надписью.
        let card = console.flatMap { console in
            AXTree.path(to: console, in: window)?.reversed().first { AXTree.path(to: marker, in: $0) != nil }
        }
        let button = card.flatMap { AXTree.first(in: $0, where: isContinue) }
            ?? (console == nil ? AXTree.nearest(to: marker, in: window, levels: 3, where: isContinue) : nil)
        guard let button else { return PromptResult(step: .noButton) }
        if let done = watch.pressed.first(where: { $0.button.isSame(as: button) }) {
            return PromptResult(step: now - done.at < timing.promptGrace ? .pending : .notClosed)
        }
        var result = PromptResult(step: .pressed)
        if let console, let card {
            if console.isChecked != true { _ = console.press() }
            var others: [AXNode] = []
            for radio in AXTree.all(in: card, where: isRadio)
                + AXTree.all(in: window, where: { isRadio($0) && ProviderTexts.named($0, texts.promptOtherTitles) })
            where !radio.isSame(as: console) && !others.contains(where: { $0.isSame(as: radio) }) {
                others.append(radio)
            }
            let state = console.isChecked
            result.console = state.map { $0 ? 1 : 0 } ?? -1
            result.others = others.count
            result.othersOn = others.filter { $0.isChecked == true }.count
            switch state {
            case true?: guard result.othersOn == 0 else { result.step = .othersOn; return result }
            case nil:
                guard result.othersOn == 0 else { result.step = .othersOn; return result }
                guard !others.isEmpty, others.allSatisfy({ $0.isChecked == false }) else { result.step = .othersUnknown; return result }
            case false?: result.step = .consoleOff; return result
            }
        } else if AXTree.first(in: window, where: isRadio) != nil {
            result.step = .noConsole   // выбор есть, а «Console» среди него не узнали — не жмём
            return result
        }
        guard button.press() else { result.step = .pressFailed; return result }
        watch.pressed.append((button, now))
        return result
    }

    /// Радиокнопка «Console» — только по своей подписи (заголовок, описание; «Console (active)» — тоже). Радиокнопку
    /// без подписи не угадываем по соседней надписи: так легко взять «User account» (ревью rc-console2, FIX 2).
    static func consoleChoice(near marker: AXNode, in window: AXNode, _ texts: ProviderTexts) -> AXNode? {
        AXTree.nearest(to: marker, in: window) { node in
            node.role == "AXRadioButton" && AXTree.names(of: node).contains { name in
                texts.promptDefaultTitles.contains { ProviderTexts.key(name).hasPrefix($0) }
            }
        }
    }

    /// Где искать «ОК», галочку автологина и поле логина окна пароля (rc-console2 FIX 3 и SCOPE): отдельное окно-диалог
    /// или лист — целиком. Иначе от поля вверх — самый высокий предок, который ещё похож на окно пароля: не больше
    /// `passwordScopeNodes` узлов, без панели инструментов и вкладок, без поля ID главного экрана (`connectFieldTexts`).
    /// Отдельное маленькое окно пароля (`AXStandardWindow` AnyDesk/TeamViewer) проходит целиком — как в 1.10.2, на любой
    /// глубине «OK»; диалог во вкладке главного окна AnyDesk — только сам диалог: «Connect» адресной строки и плитки не наши.
    private static func passwordScope(_ target: Target, _ texts: ProviderTexts) -> AXNode {
        if isDialog(target.window) { return target.window }
        guard let path = AXTree.path(to: target.field, in: target.window), path.count >= 2 else { return target.window }
        if let sheet = path.last(where: { $0.role == "AXSheet" }) { return sheet }
        var scope = path[path.count - 2]
        for ancestor in path.dropLast().reversed() {
            guard looksLikePasswordDialog(ancestor, texts) else { break }
            scope = ancestor
        }
        return scope
    }

    /// Предел размера окна пароля: у AnyDesk и TeamViewer в нём десятки узлов, у главного окна — сотни и тысячи.
    static let passwordScopeNodes = 300

    /// Поддерево — ещё окно пароля, а не главное окно: мало узлов, нет панели инструментов, вкладок и поля ID.
    private static func looksLikePasswordDialog(_ node: AXNode, _ texts: ProviderTexts) -> Bool {
        var count = 0
        var main = false
        AXTree.visit(node) { n, _ in
            count += 1
            if count > passwordScopeNodes || ["AXToolbar", "AXTabGroup"].contains(n.role ?? "")
                || (!texts.connectFieldTexts.isEmpty && (AXTree.isTextInput(n) || n.role == "AXStaticText")
                    && ProviderTexts.named(n, texts.connectFieldTexts)) {
                main = true
                return false
            }
            return true
        }
        return !main
    }

    private struct ConnectForm {
        let field: AXNode
        let button: AXNode?
    }

    /// Поле ID на главном экране: по своей подписи или подсказке, иначе ближайшее к надписи над ним.
    private func connectForm(in windows: [AXNode], _ texts: ProviderTexts) -> ConnectForm? {
        guard !texts.connectFieldTexts.isEmpty else { return nil }
        for window in windows {
            var field = AXTree.first(in: window) { AXTree.isTextInput($0) && ProviderTexts.named($0, texts.connectFieldTexts) }
            if field == nil, let caption = AXTree.first(in: window, where: {
                $0.role == "AXStaticText" && ProviderTexts.named($0, texts.connectFieldTexts)
            }) {
                field = AXTree.nearest(to: caption, in: window, where: AXTree.isTextInput)
            }
            guard let field else { continue }
            // Только в ближайших контейнерах поля: «Connect» плитки другого компьютера не наш.
            let button = AXTree.nearest(to: field, in: window, levels: 2) {
                $0.role == "AXButton" && ProviderTexts.named($0, texts.connectButtonTitles)
            }
            return ConnectForm(field: field, button: button)
        }
        return nil
    }

    /// ID — не секрет: набрать в поле (веб-поля надёжнее берут нажатия), не вышло — `AXValue`; затем «Connect».
    private func fill(_ form: ConnectForm, id: String, pid: Int32, _ provider: RemoteProvider) async -> Bool {
        let bundleID = provider.program.bundleID
        guard form.field.processID == pid, isGenuine(pid, provider.program) else { return false }
        let expected: Set<Int> = [id.unicodeScalars.count, id.utf16.count]
        launcher.activate(process: pid)
        var entered = false
        if await waitFrontmost(pid) {
            _ = form.field.clearValue()
            _ = form.field.focus()
            if isFocused(form.field, pid) {
                entered = typeText(id, into: form.field, pid, bundleID) && matches(form.field.valueLength, expected, unknownIs: true)
            }
        }
        if !entered {
            _ = form.field.clearValue()
            entered = form.field.setText(id) && matches(form.field.valueLength, expected, unknownIs: true)
        }
        guard entered else { return false }
        if let button = form.button, button.press() { return true }
        // Кнопки рядом нет — Return в поле ID (только когда поле в фокусе у программы впереди).
        guard isFront(pid, bundleID) else { return false }
        _ = form.field.focus()
        guard isFocused(form.field, pid) else { return false }
        keyboard.pressReturn(to: pid)
        return true
    }

    /// Посимвольно, пока поле в фокусе у нужного процесса.
    private func typeText(_ text: String, into field: AXNode, _ pid: Int32, _ bundleID: String) -> Bool {
        for scalar in text.unicodeScalars {
            guard isFocused(field, pid), launcher.bundleID(ofProcess: pid) == bundleID else { return false }
            let units = Array(String(scalar).utf16)
            units.withUnsafeBufferPointer { keyboard.type($0, to: pid) }
        }
        return true
    }

    /// Ввод: только в процесс нужной программы, когда она впереди. nil — введено.
    private func enter(_ secret: SecretBuffer, into target: Target, _ request: ConnectRequest,
                       _ provider: RemoteProvider) async -> ConnectionFailure? {
        let bundleID = provider.program.bundleID
        guard target.field.processID == target.pid else { return .focusLost }
        guard isGenuine(target.pid, provider.program) else { return .untrustedProgram }
        launcher.activate(process: target.pid)
        guard await waitFrontmost(target.pid) else { return .focusLost }

        if request.autologin, provider.supportsAutologin {
            tickAutologin(in: Self.passwordScope(target, provider.texts), provider.texts)
        }

        let expected = Self.lengths(of: secret)
        guard isFront(target.pid, bundleID) else { return .focusLost }
        if target.field.setSecretValue(secret), matches(target.field.valueLength, expected, unknownIs: true) {
            return isFront(target.pid, bundleID) ? nil : clear(target, .focusLost)
        }

        // AX не взял значение — посимвольно, только пока поле в фокусе у нужного процесса.
        _ = target.field.clearValue()
        _ = target.field.focus()
        guard isFocused(target) else {
            return isFront(target.pid, bundleID) ? .fieldNotFound(structure: AXTree.structure(of: target.window)) : .focusLost
        }
        guard typeSecret(secret, into: target, bundleID) else { return clear(target, .focusLost) }
        guard matches(target.field.valueLength, expected, unknownIs: true) else {
            return clear(target, .fieldNotFound(structure: AXTree.structure(of: target.window)))
        }
        return isFront(target.pid, bundleID) ? nil : clear(target, .focusLost)
    }

    private func clear(_ target: Target, _ failure: ConnectionFailure) -> ConnectionFailure {
        _ = target.field.clearValue()
        return failure
    }

    private func waitFrontmost(_ pid: Int32) async -> Bool {
        let start = clock.milliseconds
        while launcher.frontmostProcess != pid {
            guard clock.milliseconds - start < timing.activation else { return false }
            do { try await clock.sleep(milliseconds: 50) } catch { return false }
        }
        return true
    }

    private func isFront(_ pid: Int32, _ bundleID: String) -> Bool {
        guard let front = launcher.frontmostProcess else { return false }
        return front == pid && launcher.bundleID(ofProcess: front) == bundleID
    }

    private func isFocused(_ target: Target) -> Bool { isFocused(target.field, target.pid) }

    private func isFocused(_ field: AXNode, _ pid: Int32) -> Bool {
        launcher.frontmostProcess == pid && ax.focusedElement(ofProcess: pid).map { $0.isSame(as: field) } == true
    }

    /// Галочка «входить автоматически»: по надписи, иначе единственная галочка окна пароля (`passwordScope`).
    private func tickAutologin(in scope: AXNode, _ texts: ProviderTexts) {
        let boxes = AXTree.all(in: scope) { $0.role == "AXCheckBox" }
        let box = boxes.first { $0.label.map { texts.autologinTitles.contains(ProviderTexts.key($0)) } == true }
            ?? (boxes.count == 1 ? boxes[0] : nil)
        if let box, box.isChecked == false { _ = box.press() }
    }

    /// Посимвольно из буфера, без `String`. Перед каждым символом — фокус в поле нужного процесса.
    private func typeSecret(_ secret: SecretBuffer, into target: Target, _ bundleID: String) -> Bool {
        secret.withBytes { raw in
            var iterator = raw.makeIterator()
            var decoder = UTF8()
            return withUnsafeTemporaryAllocation(of: UInt16.self, capacity: 2) { units in
                units.initialize(repeating: 0)
                defer { units.initialize(repeating: 0) }
                while true {
                    switch decoder.decode(&iterator) {
                    case .scalarValue(let scalar):
                        guard isFocused(target), launcher.bundleID(ofProcess: target.pid) == bundleID else { return false }
                        var n = 0
                        UTF16.encode(scalar) { units[n] = $0; n += 1 }
                        keyboard.type(UnsafeBufferPointer(rebasing: units[0..<n]), to: target.pid)
                        units.initialize(repeating: 0)
                    case .emptyInput:
                        return true
                    case .error:
                        return false
                    }
                }
            }
        }
    }

    /// Длина секрета в символах Unicode и в единицах UTF-16: поле может считать и так, и так.
    static func lengths(of secret: SecretBuffer) -> Set<Int> {
        secret.withBytes { raw in
            var iterator = raw.makeIterator()
            var decoder = UTF8()
            var scalars = 0, utf16 = 0
            while case .scalarValue(let s) = decoder.decode(&iterator) {
                scalars += 1
                utf16 += UTF16.width(s)
            }
            return [scalars, utf16]
        }
    }

    private func matches(_ length: Int?, _ expected: Set<Int>, unknownIs: Bool) -> Bool {
        guard let length else { return unknownIs }
        return expected.contains(length)
    }

    /// Отмена, закрытие, отказ — такие кнопки не нажимаются никогда, даже если они «по умолчанию».
    static let cancelTitles: Set<String> = Set(["Cancel", "Отмена", "Скасувати", "Abbrechen", "Annuler", "Cancelar", "Annulla",   // l10n: data — названия кнопок чужих окон на их языках
                                                "Close", "Закрыть", "Закрити", "Deny", "Отклонить", "Відхилити", "Abort",   // l10n: data — названия кнопок чужих окон на их языках
                                                "Прервать", "Перервати", "Disconnect", "Отключить"].map(ProviderTexts.key))   // l10n: data — названия кнопок чужих окон на их языках

    private enum Submit { case pressed, notFront, onlyCancel }

    /// «ОК»: кнопка по умолчанию (если это не отмена), кнопка с надписью подтверждения, иначе Return в процесс
    /// программы — но не тогда, когда по умолчанию стоит отмена: Return нажал бы её. Кнопки — только окна пароля
    /// (`passwordScope`): «Connect» главного окна AnyDesk не наш.
    private func submit(_ target: Target, _ texts: ProviderTexts, _ bundleID: String) -> Submit {
        let isCancel: (AXNode) -> Bool = { ProviderTexts.named($0, Self.cancelTitles) }
        let scope = Self.passwordScope(target, texts)
        let defaultButton = target.window.defaultButton.flatMap { AXTree.path(to: $0, in: scope) != nil ? $0 : nil }
        if let button = defaultButton, !isCancel(button), button.press() { return .pressed }
        if let ok = AXTree.nearest(to: target.field, in: scope, where: { node in
            node.role == "AXButton" && !isCancel(node) && ProviderTexts.named(node, texts.confirmTitles)
        }), ok.press() { return .pressed }
        if let button = defaultButton, isCancel(button) { return .onlyCancel }
        guard isFront(target.pid, bundleID) else { return .notFront }
        keyboard.pressReturn(to: target.pid)
        return .pressed
    }

    // MARK: - Ответ программы

    /// После «ОК»: подключено — только при признаке сеанса (надпись «Waiting for image» или спокойное окно этого
    /// подключения 5 с). Отказ в пароле — неверный пароль; иной «сеанс закрыт» — свой исход; ничего — «не подтверждён».
    private func confirm(_ target: Target, _ provider: RemoteProvider, _ record: ConnectionRecord, known: [AXNode],
                         before: [AXNode], _ leftovers: Leftovers) async -> ConnectionOutcome {
        switch submit(target, provider.texts, provider.program.bundleID) {
        case .pressed: break
        case .notFront:
            _ = target.field.clearValue()
            return .failed(.focusLost)
        case .onlyCancel:
            // Кнопки подтверждения не нашлось — пароль не отправляем, пусть пользователь нажмёт сам.
            _ = target.field.clearValue()
            return .failed(.fieldNotFound(structure: AXTree.structure(of: target.window)))
        }
        let texts = provider.texts
        let start = clock.milliseconds
        var deadline = start + timing.confirm
        var calmSince: Int?
        var promptSince: Int?
        var watch = SessionWatch(target.tracked)
        watch.track(target.window)
        while clock.milliseconds < min(deadline, start + timing.limit) {
            do { try await clock.sleep(milliseconds: timing.poll) } catch { return .submitted }
            let now = clock.milliseconds
            let windows = ax.windows(ofProcess: target.pid)
            let fresh = leftovers.drop(from: windows, texts)
            if fresh.contains(where: texts.isRejection) { return .failed(.wrongPassword) }
            if fresh.contains(where: { texts.shows(texts.sessionTexts, in: $0) != nil }) { return .connected }
            if fresh.contains(where: { texts.shows(texts.closedTexts, in: $0) != nil }) { return .sessionClosed }
            // После пароля бывает «Terminal Session» или ожидание той стороны — это ещё не подключено; ждём дольше.
            var busy = false
            var blocked = false
            var prompted = false
            for window in windows {
                if let marker = texts.shows(texts.promptTexts, in: window) {
                    _ = continuePrompt(marker, in: window, texts, &watch, now: now)
                    busy = true
                    prompted = true
                } else if texts.shows(texts.progressTexts, in: window) != nil {
                    busy = true
                } else if !before.contains(where: { $0.isSame(as: window) }) {
                    if Self.isDialog(window), !window.isSame(as: target.window) { blocked = true }
                    if Self.title(of: window, matches: record) { watch.track(window, titled: true) }
                }
            }
            if prompted {
                let since = promptSince ?? now
                promptSince = since
                if now - since >= timing.promptTimeout { return .sessionNotChosen }
            } else {
                promptSince = nil
            }
            if busy { deadline = max(deadline, now + timing.confirm) }
            let fields = windows.flatMap { AXTree.all(in: $0, where: AXTree.isSecureField) }
            if fields.contains(where: { $0.isSame(as: target.field) }) {
                calmSince = nil
                // Программа очистила поле — пароль не подошёл.
                if !busy, target.field.valueLength == 0 { return .failed(.wrongPassword) }
                continue
            }
            if fields.contains(where: { f in !known.contains { $0.isSame(as: f) } }) {
                // Окно пароля появилось снова.
                return .failed(.wrongPassword)
            }
            // Окно пароля-диалог (TeamViewer, отдельное окно AnyDesk) — не сеанс; окно сеанса, в котором был диалог пароля, — да.
            let calm = !busy && !blocked && fresh.contains { w in
                watch.isTracked(w) && !(w.isSame(as: target.window) && Self.isDialog(w))
            }
            if calm {
                let since = calmSince ?? now
                calmSince = since
                if now - since >= timing.sessionSettle { return .connected }
                deadline = max(deadline, since + timing.sessionSettle + timing.poll)
            } else {
                calmSince = nil
            }
        }
        return .submitted
    }
}
