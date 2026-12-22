import AppKit
import Combine
import Foundation

/// Встроенный «Рабочий стол ПК»: MU Stream — отдельная программа под GPL-3.0 внутри Mac Utils.app
/// (`Contents/Helpers/MU Stream.app`). Mac Utils только запускает её процесс с `--control` и говорит строками JSON
/// (`StreamWire`); ни кода, ни памяти, ни кадров общих нет.
///
/// Значок MU Stream в Dock и ⌘Tab есть, пока идёт сеанс: процесс запускается вместе с подключением и завершается
/// командой `quit`, когда окно сеанса закрыто (`closed`). Канал оборвался (Mac Utils завершилась) — MU Stream выходит сама.
///
/// Порядок событий. Каждый `connect` несёт номер сеанса; события MU Stream приходят с номером своего сеанса.
/// Запоздавшие события прежнего сеанса (`ended` при переподключении, `closed` закрытого окна) отбрасываются.
/// После `quit` процесс ещё до 8 с закрывает сеанс; новый `connect` в это время ждёт выхода и запускает новый процесс.
@MainActor
package final class StreamComponent: ObservableObject {
    /// Путь внутри Mac Utils.app.
    package static let helperPath = "Contents/Helpers/MU Stream.app"
    package static let executableName = "MUStream"
    package static let bundleID = "com.mruzhynskyi.mustream"

    /// Состояние текущего сеанса (последнего `connect`).
    @Published package private(set) var state = StreamWire.State.idle
    @Published package private(set) var stats: StreamWire.Stats?
    /// Процесс запущен (значок в Dock есть).
    @Published package private(set) var isRunning = false

    /// События текущего сеанса для приложения: тосты (`notice`), «Отключиться» (`disconnectRequested`), конец (`closed`).
    package var onEvent: ((StreamWire.Event) -> Void)?

    /// Файлы в окне сеанса (pc-files §6): `files-drag`, `files-dropped`, `files-cancel` текущего сеанса с его номером.
    /// Только они; остальные события — в `onEvent`.
    package var onFiles: ((StreamWire.Event, Int) -> Void)?

    /// Сколько ждать выхода после `quit`, потом — завершить процесс. Тесты укорачивают.
    package var quitTimeout: TimeInterval = 8
    /// Сколько ждать после SIGTERM, потом — SIGKILL. Тесты укорачивают.
    package var killTimeout: TimeInterval = 2.5
    /// Сколько ждать первого события нового сеанса. MU Stream отвечает `checking` сразу; молчит — сеанса не будет
    /// (зависла или не может начать): тогда конец с причиной `noAnswer`, процесс завершается.
    package var firstEventTimeout: TimeInterval = 15
    /// Причина конца, когда MU Stream не ответила на `connect`.
    package static let noAnswer = "no-answer"

    /// Позначка MU Stream «сполучення мови й ⌥⌘D вимкнені». Вимкнення живе у WindowServer, а не в процесі:
    /// лишилася після виходу (збій, примусове завершення) — запускаем `--restore-keys`, и MU Stream возвращает их без окон.
    package var heldKeysMarker = StreamComponent.defaultHeldKeysMarker
    /// Тесты ставят свою папку: настоящая позначка есть, пока у человека идёт сеанс MU Stream под Mac Utils.
    package static var defaultHeldKeysMarker = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/MU Stream/held-keys-mac-utils.json")
    /// Идёт `--restore-keys`: новый процесс — после него.
    private var restoringKeys = false

    private let executable: URL?
    private let log: (String) -> Void
    private var process: Process?
    private var input: FileHandle?
    private var lines = StreamWire.Lines()
    /// Номер последнего `connect`.
    private var sessionID = 0
    /// `quit` отправлен, процесс выходит: команды ему уже не идут.
    private var quitting = false { didSet { if quitting != oldValue { sessionMoved.send() } } }
    /// `connect`, пришедший во время выхода: уйдёт новому процессу.
    private var pending: (host: String, settings: StreamWire.Settings)? {
        didSet { if (pending == nil) != (oldValue == nil) { sessionMoved.send() } }
    }
    /// `quitting` и `pending` — не `@Published`, а от них зависит `isSessionActive`: перемены — сюда (после записи).
    private let sessionMoved = PassthroughSubject<Void, Never>()
    /// `closed` текущего сеанса уже передан приложению.
    private var closedSent = false
    /// От текущего сеанса пришло хоть одно событие.
    private var heard = false

    /// `executable` nil — компонента нет (сборка без MU Stream): встроенный вариант недоступен.
    package init(executable: URL? = StreamComponent.bundled(), log: @escaping (String) -> Void = { _ in }) {
        self.executable = executable
        self.log = log
    }

    /// Исполняемый файл MU Stream в этой Mac Utils.app; nil — его нет.
    package nonisolated static func bundled(in bundle: URL = Bundle.main.bundleURL) -> URL? {
        let url = bundle.appending(path: helperPath).appending(path: "Contents/MacOS").appending(path: executableName)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    package var isAvailable: Bool { executable != nil }

    /// Номер процесса MU Stream (тесты: «упала»).
    package var processIDForTests: Int32? { process?.processIdentifier }

    /// Идёт сеанс: процесс жив, не выходит (или новый `connect` ждёт его выхода), а сеанс не закончился.
    package var isSessionActive: Bool { pending != nil || (isRunning && !quitting && state.isActive) }

    /// Всё, от чего зависит `isSessionActive`: `state`, `isRunning`, `quitting`, `pending`. `@Published` шлёт до записи —
    /// значение читать после доставки (`receive(on:)`). При подписке — сразу текущее.
    package var sessionChanges: AnyPublisher<Void, Never> {
        Publishers.Merge3($state.map { _ in () }, $isRunning.map { _ in () }, sessionMoved).eraseToAnyPublisher()
    }

    /// Подключение ждёт, пока MU Stream закроет прежний сеанс и выйдет (до `quitTimeout`).
    package var isQueued: Bool { pending != nil }

    /// Открытый репозиторий исходного кода MU Stream.
    package static let repository = URL(string: "https://github.com/m-ruzhynskyi/mu-stream")!

    /// Исходный код именно этой MU Stream (GPL-3.0): тег `v<версия>` её Info.plist; версии нет — весь репозиторий.
    package var sourceURL: URL {
        Self.sourceURL(app: executable.map { $0.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() })
    }

    package nonisolated static func sourceURL(app: URL?) -> URL {
        guard let app, let version = Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String,
              version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil, version != "0.0.0"
        else { return repository }
        return repository.appending(path: "tree").appending(path: "v" + version)
    }

    /// Папка лицензий MU Stream и её составных частей (GPL-3.0 требует показать их).
    package var licensesFolder: URL? {
        executable.map { $0.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Licenses") }
    }

    /// Подключиться (идёт сеанс — MU Stream сама закроет его и подключится заново в том же окне).
    /// false — компонента нет или процесс не запустился.
    @discardableResult
    package func connect(host: String, settings: StreamWire.Settings) -> Bool {
        guard isAvailable else { return false }
        if quitting || restoringKeys {
            // Процесс ещё закрывает прежний сеанс (или возвращаем сочетания за упавшим): команда потерялась бы
            // или новый сеанс забрал бы сочетания раньше, чем их вернули. Запустим новый, когда закончится.
            pending = (host, settings)
            log("MU Stream ещё выходит — подключение после выхода")
            return true
        }
        guard ensureRunning() else { return false }
        return start(host: host, settings: settings)
    }

    /// Вывести окно сеанса вперёд.
    package func show() {
        guard isRunning, !quitting else { return }
        bringToFront()
        send(.show)
    }

    package func disconnect() {
        pending = nil
        guard isRunning, !quitting else { return }
        send(.disconnect)
    }

    /// Win+L в сеанс (запасная блокировка Windows). false — сеанса нет.
    package func lock() -> Bool {
        guard isRunning, !quitting, state.isActive else { return false }
        return send(.lock)
    }

    /// Завершить процесс: значок пропадает из Dock. Сама MU Stream перед выходом закрывает сеанс.
    package func quit() {
        pending = nil
        guard isRunning, !quitting else { return }
        quitting = true
        send(.quit)
        // Не вышла вовремя (MU Stream ждёт сеть до 5 с) — завершить.
        let mine = process
        DispatchQueue.main.asyncAfter(deadline: .now() + quitTimeout) { [weak self] in
            guard let self, let mine, mine === self.process, mine.isRunning else { return }
            self.log("MU Stream не вышла за \(Int(self.quitTimeout)) с — завершаю")
            mine.terminate()
            // SIGTERM MU Stream обрабатывает на главной очереди: если та зависла, он не дойдёт. Тогда — SIGKILL,
            // а сочетания вернёт `--restore-keys` (режим экрана macOS возвращает сама).
            DispatchQueue.main.asyncAfter(deadline: .now() + self.killTimeout) { [weak self] in
                guard let self, mine === self.process, mine.isRunning else { return }
                self.log("MU Stream не завершилась и по SIGTERM — SIGKILL")
                kill(mine.processIdentifier, SIGKILL)
            }
        }
    }

    // MARK: Процесс

    private func start(host: String, settings: StreamWire.Settings) -> Bool {
        sessionID += 1
        closedSent = false
        heard = false
        // Сразу «идёт»: до первого события нового сеанса нельзя считать его закрытым (иначе «Отключиться» пойдёт мимо).
        state = .checking
        stats = nil
        bringToFront()
        guard send(.connect(host: host, settings: settings, id: sessionID)) else { return false }
        let mine = sessionID
        DispatchQueue.main.asyncAfter(deadline: .now() + firstEventTimeout) { [weak self] in
            guard let self, mine == self.sessionID, !self.heard, self.isRunning, !self.quitting else { return }
            self.log("MU Stream не ответила на подключение за \(Int(self.firstEventTimeout)) с — завершаю")
            let ended = StreamWire.State.ended(reason: Self.noAnswer, message: nil)
            self.state = ended
            self.onEvent?(.state(ended))
            self.quit()
        }
        return true
    }

    /// Окно MU Stream вперёд. Одного `NSApp.activate()` внутри фоновой MU Stream система может не послушать.
    /// Mac Utils впереди (кнопка во вкладке «ПК») — кооперативно уступает активацию; Mac Utils сзади (⌃⌥⌘W, ⌥Tab из
    /// Safari) — уступать нечего, поэтому ещё и обычная активация процесса, как у Moonlight и переключателя ⌥Tab.
    private func bringToFront() {
        guard let process, let app = NSRunningApplication(processIdentifier: process.processIdentifier) else {
            NSApp?.yieldActivation(toApplicationWithBundleIdentifier: Self.bundleID)
            return
        }
        NSApp?.yieldActivation(to: app)
        app.activate(from: .current, options: [.activateAllWindows])
        app.activate(options: [])
    }

    private func ensureRunning() -> Bool {
        if isRunning { return true }
        guard let executable else { return false }
        let process = Process(), toChild = Pipe(), fromChild = Pipe()
        process.executableURL = executable
        process.arguments = ["--control"]
        process.standardInput = toChild
        process.standardOutput = fromChild
        process.standardError = FileHandle.nullDevice
        // Запись в закрытый канал (MU Stream упала) не должна посылать Mac Utils SIGPIPE.
        _ = fcntl(toChild.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.terminationHandler = { [weak self] ended in
            let status = ended.terminationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.exited(ended, status: status) } }
        }
        fromChild.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(data, from: process) } }
        }
        do {
            try process.run()
        } catch {
            log("MU Stream не запустилась: \(error.localizedDescription)")
            fromChild.fileHandleForReading.readabilityHandler = nil
            return false
        }
        self.process = process
        input = toChild.fileHandleForWriting
        lines = StreamWire.Lines()
        isRunning = true
        quitting = false
        state = .idle
        stats = nil
        log("MU Stream запущена")
        return true
    }

    /// Ответ на `files-drag` текущему сеансу (pc-files §6.2). false — некому (процесса нет или выходит).
    @discardableResult
    package func sendFilesTarget(on: Bool, text: String) -> Bool {
        guard isRunning, !quitting, sessionID > 0 else { return false }
        return send(.filesTarget(session: sessionID, on: on, text: text))
    }

    /// Строка передачи на панели сеанса (pc-files §6.4); `text` nil — спрятать.
    @discardableResult
    package func sendFilesProgress(_ text: String?, fraction: Double?, cancel: Bool) -> Bool {
        guard isRunning, !quitting, sessionID > 0 else { return false }
        return send(.filesProgress(session: sessionID, text: text, fraction: fraction, cancel: cancel))
    }

    /// Номер текущего сеанса (последнего `connect`).
    package var currentSession: Int { sessionID }

    @discardableResult
    private func send(_ command: StreamWire.Command) -> Bool {
        guard let input else { return false }
        do {
            try input.write(contentsOf: command.line + Data([0x0A]))
            return true
        } catch {
            log("MU Stream не принимает команды: \(error.localizedDescription)")
            return false
        }
    }

    private func received(_ data: Data, from sender: Process?) {
        // Хвост вывода прежнего процесса не трогает текущее состояние.
        guard isRunning, sender === process else { return }
        for line in lines.append(data) {
            guard let (event, session) = StreamWire.Event.parse(line) else { continue }
            if case .hello = event {
                // Процесс зарегистрировался в системе — теперь его можно вывести вперёд.
                if sessionID > 0 { bringToFront() }
                onEvent?(event)
                continue
            }
            // Событие прежнего сеанса (его `ended` при переподключении, `closed` закрытого окна) — уже не наше.
            if let session, session != sessionID {
                log("событие прежнего сеанса \(session) пропущено")
                continue
            }
            heard = true
            // Файлы (pc-files §6) — отдельно и только с номером сеанса: без него непонятно, к какому окну бросок.
            switch event {
            case .filesDrag, .filesDropped, .filesCancel:
                if let session { onFiles?(event, session) }
                continue
            default: break
            }
            switch event {
            case let .state(new):
                state = new
                if !new.isActive { stats = nil }
            case let .stats(new): stats = new
            case .closed:
                // Окно сеанса закрыто — значок больше не нужен. Уже выходит — не трогать подключение в очереди.
                closedSent = true
                if !quitting { quit() }
            case .hello, .notice, .disconnectRequested, .filesDrag, .filesDropped, .filesCancel, .keepScale: break
            }
            onEvent?(event)
        }
    }

    /// Позначка осталась — `--restore-keys --control` (позначка копии под Mac Utils); когда он закончил (не дольше 3 с) —
    /// `afterExit`. false — возвращать нечего.
    private func restoreHeldKeys() -> Bool {
        guard let executable, FileManager.default.fileExists(atPath: heldKeysMarker.path) else { return false }
        log("MU Stream оставила сочетания macOS выключенными — возвращаю")
        let restore = Process()
        restore.executableURL = executable
        restore.arguments = ["--restore-keys", "--control"]
        (restore.standardInput, restore.standardOutput, restore.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
        restoringKeys = true
        restoreToken += 1
        let token = restoreToken
        restore.terminationHandler = { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.restored(token) } }
        }
        do { try restore.run() } catch {
            log("сочетания не возвращены: \(error.localizedDescription)")
            restored(token)
            return true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.restored(token) }
        return true
    }

    private var restoreToken = 0

    private func restored(_ token: Int) {
        guard restoringKeys, token == restoreToken else { return }
        restoringKeys = false
        afterExit()
    }

    private func exited(_ ended: Process, status: Int32) {
        guard ended === process else { return }
        process = nil
        try? input?.close()
        input = nil
        isRunning = false
        quitting = false
        stats = nil
        log("MU Stream завершилась (код \(status))")
        // Новый сеанс — лишь после того, как сочетания вернули: иначе он забрал бы их, а `--restore-keys` отдал бы обратно.
        if restoreHeldKeys() { return }
        afterExit()
    }

    private func afterExit() {
        guard !isRunning else { return }  // пока возвращали сочетания, уже запустили новый
        if let next = pending {
            // Подключение, пришедшее во время выхода, — новому процессу.
            pending = nil
            guard ensureRunning(), start(host: next.host, settings: next.settings) else {
                state = .ended(reason: "exited", message: nil)
                onEvent?(.closed)
                return
            }
            return
        }
        if case .ended = state {} else { state = .ended(reason: "exited", message: nil) }
        if !closedSent {
            closedSent = true
            onEvent?(.closed)
        }
    }
}
