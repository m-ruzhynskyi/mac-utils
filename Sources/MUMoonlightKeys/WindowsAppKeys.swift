import AppKit
import MUCore

/// Клавиатура Mac в Windows App (этап ④, «Решение владельца»): родные настройки Windows App плюс небольшой режим
/// Mac Utils для сочетаний, которых Windows App не переводит. Движок — тот же, что у Moonlight (`MoonlightKeysMachine`,
/// `MoonlightKeysTap`), таблица — урезанная, ⌘ не придерживается. Только в окне сеанса, не в Connection Center.
/// По умолчанию выключено. «Клавиши Windows» Windows App и так не трогают (он в исключениях `AppExclusions`), поэтому
/// двойной замены нет.
package enum WindowsAppKeys {
    /// Windows App (бывший Microsoft Remote Desktop) для macOS — те же, что `RDPLauncher.bundleIDs` (модули не зависят
    /// друг от друга).
    package static let bundleIDs: Set<String> = ["com.microsoft.rdc.macos", "com.microsoft.rdc.mac"]

    /// Что Windows App делает сам или что должно остаться поведением Mac — не трогаем:
    /// - ⌘C ⌘V ⌘X ⌘Z ⌘A ⌘F — Windows App переводит в Ctrl сам (режим клавиатуры Mac), буфер обмена — его;
    /// - ⌃⌘Q — блокировка Mac (система забирает раньше); ⌥Tab — Windows App и так шлёт Alt+Tab;
    /// - ⌘Tab — системный переключатель программ Mac: Windows App системные сочетания не выключает (ревью этапа ④);
    /// - ⇧⌘4 — снимок экрана Mac;
    /// - строка ⌘Q из таблицы Moonlight (`.block`, Alt+F4 своими нажатиями ⌥) — у Windows App своя, `quitToPC`.
    package static let untouched: Set<String> = ["copy", "paste", "cut", "undo", "selectAll", "find", "quit", "lock", "altTab", "appSwitch",
                                                 "snip"]

    /// Таблица замен для Windows App: ⌘S/N/T/W/P/R/L/B/I/U/K/D/O, ⌘/ и ⌘+/−/0 → Ctrl, ⇧⌘Z → Ctrl+Y, ⇧⌘T,
    /// ⌘←/→/↑/↓ → Home/End, ⌥←/→ → Ctrl+←/→, ⌥⌫ и ⌘⌫, ⌥⌘R → Win+R, ⌥⌘D → Win+D, ⌘Q → Alt+F4.
    ///
    /// ⌘W и ⌘Q (жалоба владельца 11.12): в окне сеанса закрывают вкладку и программу на ПК, а не сам Windows App с
    /// сеансом. ⌘W — Ctrl+W, как ⌘S → Ctrl+S; ⇧⌘W и ⌥⌘W не трогаются (модификаторы совпадают точно). Вне окна сеанса
    /// (Connection Center, настройки) замен нет — ⌘W и ⌘Q закрывают окно и выходят из Windows App, как в любой программе.
    package static let table: [MoonlightShortcut] = MoonlightShortcut.all.filter { !untouched.contains($0.id) } + [quitToPC]

    /// ⌘Q → Alt+F4 на ПК. Не `.block` с нажатием ⌥ своими событиями (как у Moonlight): ⌘ уже ушла в Windows App
    /// (`commandMode = .pass`), и свой `flagsChanged` без ⌘ сбил бы его учёт модификаторов — Win на ПК мог бы
    /// отпуститься (меню «Пуск») или залипнуть. Здесь только нажатие и отпускание F4 с ⌥ во флагах, без `flagsChanged`;
    /// настоящие нажатие и отпускание ⌘ уходят в Windows App как есть. События F4 — новые, от кода клавиши (как у
    /// настоящей F4: символ F4 и fn), а не переделанное событие Q: в нём осталась бы строка «q», и Windows App, если
    /// берёт символы, отправил бы Alt+Q (ревью #300, п. 2). Один раз на нажатие (`.strokes`): удержанный ⌘Q не
    /// закрывает программы Windows одну за другой; отпускание Q поглощается.
    package static let quitToPC = MoonlightShortcut("quit", "⌘Q → Alt+F4", .system, key: KeyCode.q, mods: .command,
                                                    output: .strokes(altF4KeyOnly))

    /// F4 с ⌥ (и fn) в событиях клавиши, без своих нажатий модификаторов.
    package static let altF4KeyOnly: [KeyStroke] = [KeyStroke(.down, KeyCode.f4, KeyFlags.option | KeyFlags.secondaryFn),
                                                    KeyStroke(.up, KeyCode.f4, KeyFlags.option | KeyFlags.secondaryFn)]

    package static var enabled: Set<String> { Set(table.filter(\.enabledByDefault).map(\.id)) }

    /// Окна самого Windows App (не сеанса) — `WindowsAppWindowTitles.own`. Там ⌘N/⌘O/⌘R — команды Windows App,
    /// не Ctrl на ПК (ревью этапа ④). Окно сеанса называется именем ПК или подключения.
    package static var ownWindowTitles: Set<String> { WindowsAppWindowTitles.own }

    package static func isSessionWindow(title: String?, appName: String?) -> Bool {
        guard let title = title?.trimmingCharacters(in: .whitespaces), !title.isEmpty else { return false }
        return title != appName && !ownWindowTitles.contains(title)
    }

    /// Машина для перехвата Windows App: ⌘ не придерживается (`pass`) — нажатие ⌘ и всё вне таблицы идёт как есть,
    /// и Windows App решает сам по своим настройкам; ⌘Tab, ⌘Space и горячие клавиши Mac Utils работают как в любой
    /// программе Mac. Меняется только событие клавиши из таблицы (⌘S → Ctrl+S, ⌘← → Home).
    package static func machine() -> MoonlightKeysMachine {
        var machine = MoonlightKeysMachine(enabled: enabled, commandMode: .pass)
        machine.table = table
        machine.reservedHandling = .pass
        machine.quitSendsAltF4 = false
        return machine
    }
}

/// Windows App впереди и запущен ли он — по уведомлениям NSWorkspace.
@MainActor
package final class WindowsAppFront {
    package static let shared = WindowsAppFront()
    package var onRunningChanged: ((Bool) -> Void)?
    /// Сменилась передняя программа: pid Windows App, если впереди он.
    package var onFrontChanged: ((pid_t?) -> Void)?
    package private(set) var isRunning = false
    private var front: NSRunningApplication?
    private var observers: [NSObjectProtocol] = []

    private init() {
        front = NSWorkspace.shared.frontmostApplication
        isRunning = Self.running()
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self else { return }
                self.front = app
                self.onFrontChanged?(self.frontPID)
            }
        })
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let id = app?.bundleIdentifier, WindowsAppKeys.bundleIDs.contains(id) else { return }
                MainActor.assumeIsolated {
                    self?.refreshRunning()
                    // В момент didTerminate система может ещё отдавать уходящий процесс (20.12: Windows App вышел, а
                    // перехват считал его запущенным) — перечитать через 0,5 с, как у Moonlight.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        MainActor.assumeIsolated { self?.refreshRunning() }
                    }
                }
            })
        }
    }

    private func refreshRunning() {
        let now = Self.running()
        guard now != isRunning else { return }
        isRunning = now
        onRunningChanged?(now)
    }

    /// pid Windows App, если он впереди (окно сеанса или нет — решает `WindowsAppSession`).
    package var frontPID: pid_t? {
        guard let front, !front.isTerminated, let id = front.bundleIdentifier, WindowsAppKeys.bundleIDs.contains(id) else { return nil }
        return front.processIdentifier
    }

    private static func running() -> Bool {
        WindowsAppKeys.bundleIDs.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).filter { !$0.isTerminated }.isEmpty }
    }
}

/// Впереди ли окно сеанса Windows App. Заголовок окна читается через Accessibility в фоне: в обработчике перехвата ждать
/// Windows App нельзя (занят — не отвечает, а он же в это время ждёт клавишу). Обработчик берёт последний ответ и просит
/// обновить его, если он старше `cacheTime`: нажатие ⌘ или ⌥ приходит раньше самой клавиши, к ней ответ уже свежий.
/// Нажатие из таблицы замен (⌘Q) решается по ответу, прочитанному заново: по старому ⌘Q вышел бы из самого Windows App.
/// Ждём его не дольше `waitLimit`.
package final class WindowsAppSession: @unchecked Sendable {
    package enum Reading: Equatable, Sendable {
        case title(String?)
        /// Windows App не ответил вовремя — верим прошлому ответу.
        case noAnswer
    }

    package static let cacheTime: TimeInterval = 0.5
    package static let waitLimit: TimeInterval = 0.15
    private let lock = NSCondition()
    private var frontPID: pid_t?
    private var isSession = false
    private var readAt = -TimeInterval.infinity
    private var reading = false
    private let read: @Sendable (pid_t) -> Reading
    private let schedule: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let now: @Sendable () -> TimeInterval
    /// Окно сеанса появилось впереди или ушло. Зовётся вне замка.
    private let onChange: @Sendable () -> Void

    private static let queue = DispatchQueue(label: "macutils.windowsapp.title", qos: .userInteractive)

    package init(read: @escaping @Sendable (pid_t) -> Reading = { WindowsAppSession.focusedWindowTitle($0) },
                 schedule: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { work in WindowsAppSession.queue.async(execute: work) },
                 now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                 onChange: @escaping @Sendable () -> Void = {}) {
        self.read = read
        self.schedule = schedule
        self.now = now
        self.onChange = onChange
    }

    /// Сменилась передняя программа: pid Windows App или nil.
    package func setFront(_ pid: pid_t?) {
        lock.lock()
        let was = isSession
        if pid != frontPID {
            frontPID = pid
            isSession = false
        }
        readAt = -.infinity
        let changed = was != isSession
        lock.unlock()
        if changed { onChange() }
        _ = self.pid
    }

    /// pid Windows App, если впереди его окно сеанса. Не ждёт ничего.
    package var pid: pid_t? { current(maxAge: Self.cacheTime) }

    private func current(maxAge: TimeInterval) -> pid_t? {
        lock.lock()
        let result = isSession ? frontPID : nil
        let target = frontPID
        let wanted = target != nil && !reading && now() - readAt >= maxAge
        if wanted { reading = true }
        lock.unlock()
        if wanted, let target { schedule { [weak self] in self?.refresh(target) } }
        return result
    }

    /// То же, но прочитать заново: ждёт его не дольше `waitLimit`, потом — последний известный. Только на потоке перехвата.
    package var freshPID: pid_t? {
        _ = current(maxAge: 0)
        let deadline = Date(timeIntervalSinceNow: Self.waitLimit)
        lock.lock()
        defer { lock.unlock() }
        while reading, frontPID != nil, lock.wait(until: deadline) {}
        return isSession ? frontPID : nil
    }

    private func refresh(_ pid: pid_t) {
        let answer = read(pid), appName = NSRunningApplication(processIdentifier: pid)?.localizedName
        lock.lock()
        reading = false
        let was = isSession
        if pid == frontPID {
            readAt = now()
            if case let .title(title) = answer { isSession = WindowsAppKeys.isSessionWindow(title: title, appName: appName) }
        }
        let changed = was != isSession, stale = pid != frontPID
        lock.broadcast()
        lock.unlock()
        if changed { onChange() }
        // Пока читали, впереди оказалось другое окно Windows App (перезапуск) — прочитать его.
        if stale { _ = self.pid }
    }

    /// Заголовок окна в фокусе (Accessibility; доступ у перехвата и так есть).
    package static func focusedWindowTitle(_ pid: pid_t) -> Reading {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        // Впереди ли он — тоже у него самого: уведомление о смене программы приходит на главный поток, а тот может быть
        // занят, и сочетание для другой программы Mac ушло бы на ПК.
        var frontmost: CFTypeRef?
        switch AXUIElementCopyAttributeValue(app, kAXFrontmostAttribute as CFString, &frontmost) {
        case .success where (frontmost as? Bool) == false: return .title(nil)
        case .cannotComplete: return .noAnswer
        default: break
        }
        var window: CFTypeRef?
        switch AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) {
        case .success: break
        case .cannotComplete: return .noAnswer
        default: return .title(nil)
        }
        guard let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return .title(nil) }
        let element = window as! AXUIElement
        // Тайм-аут программы на её окна не распространяется: без своего — системный, около 6 с.
        AXUIElementSetMessagingTimeout(element, 0.25)
        var title: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &title) {
        case .success: return .title(title as? String)
        case .cannotComplete: return .noAnswer
        default: return .title(nil)
        }
    }
}

/// Перехват клавиш Windows App на своём потоке: решение — `MoonlightKeysMachine`, главный поток Mac Utils не участвует.
/// Что нажато заменой на ПК, то всегда отпускается: окно сеанса потеряло фокус, перехват отключили или снимают —
/// отпускания уходят прямо в процесс Windows App, даже если он уже не впереди.
package final class WindowsAppKeysTap: @unchecked Sendable {
    private let lock = NSLock()
    private var machine: MoonlightKeysMachine
    /// Куда ушли нажатые заменой клавиши.
    private var sessionPID: pid_t?
    private var fuse = LoopFuse()
    private var lag = MoonlightKeysLag()
    /// Снят или сработал предохранитель: обработчик, который ещё выполняется, ничего не шлёт.
    private var stopped = false
    private var tap: BackgroundEventTap?

    private let front: @Sendable () -> pid_t?
    private let freshFront: @Sendable () -> pid_t?
    private let post: @Sendable ([KeyStroke], pid_t) -> Void
    /// nil — главный поток не ответил вовремя.
    private let bypass: @Sendable () -> Bool?
    private let onLoop: @Sendable () -> Void

    package init(machine: MoonlightKeysMachine = WindowsAppKeys.machine(), front: @escaping @Sendable () -> pid_t?,
                 freshFront: (@Sendable () -> pid_t?)? = nil,
                 bypass: @escaping @Sendable () -> Bool? = { false }, onLoop: @escaping @Sendable () -> Void = {},
                 post: @escaping @Sendable ([KeyStroke], pid_t) -> Void = { WindowsAppKeysTap.send($0, to: $1) }) {
        self.machine = machine
        self.front = front
        self.freshFront = freshFront ?? front
        self.bypass = bypass
        self.onLoop = onLoop
        self.post = post
    }

    package func start() -> Bool {
        if tap == nil {
            lock.withLock { stopped = false }
            tap = BackgroundEventTap("windows-app", types: [.keyDown, .keyUp, .flagsChanged],
                                     onDisabled: { [weak self] in self?.tapWasDisabled() },
                                     handler: { [weak self] type, event in self?.handle(type: type, event: event) ?? true })
        }
        return tap?.start() ?? false
    }

    package func stop() {
        tap?.stop()
        tap = nil
        lock.withLock { stopped = true }
        releaseAll()
    }

    /// Окно сеанса могло потерять фокус (`WindowsAppSession.onChange`): отпустить на ПК нажатое заменой.
    package func frontChanged() {
        let pid = front()
        lock.lock()
        defer { lock.unlock() }
        leaveSession(now: pid)
    }

    /// macOS отключала перехват: события могли пропасть — отпустить всё и забыть.
    package func tapWasDisabled() {
        let released = releaseAll()
        Log.moonlight.notice("клавиши Windows App: перехват отключали; отпущено замен: \(released, privacy: .public)")
    }

    @discardableResult
    private func releaseAll() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let strokes = machine.releaseAll()
        if let pid = sessionPID, !strokes.isEmpty { post(strokes, pid) }
        sessionPID = nil
        return strokes.count
    }

    /// Под замком: прошлое окно сеанса больше не впереди.
    private func leaveSession(now pid: pid_t?) {
        guard let old = sessionPID, old != pid else { return }
        let strokes = machine.releaseOnFocusLoss()
        if !strokes.isEmpty { post(strokes, old) }
        sessionPID = nil
    }

    /// Решение по одному событию: true — пропустить (возможно, изменённым), false — поглотить.
    package func handle(type: CGEventType, event: CGEvent) -> Bool {
        let kind: KeyStroke.Kind
        switch type {
        case .keyDown: kind = .down
        case .keyUp: kind = .up
        case .flagsChanged: kind = .flags
        default: return true
        }
        guard !MoonlightKeys.isOwn(userData: event.getIntegerValueField(.eventSourceUserData),
                                   sourcePID: event.getIntegerValueField(.eventSourceUnixProcessID)) else { return true }
        let stroke = KeyStroke(kind, event.getIntegerValueField(.keyboardEventKeycode), event.flags.rawValue,
                               isRepeat: kind == .down && event.getIntegerValueField(.keyboardEventAutorepeat) == 1)
        // Только о клавише, которую собираемся заменить (или уже заменили), и не под замком: главный поток в это время
        // может ждать его (`frontChanged`). Нажатие — по свежему ответу об окне.
        let replaced = kind != .flags && replaces(stroke)
        let pid = replaced && kind == .down && !stroke.isRepeat ? freshFront() : front()
        // Открыт переключатель или оверлей снимка — клавиша ему, без замены; нажатое заменой раньше отпускается на ПК.
        // Главный поток не ответил — отпускание шлём на ПК сами: достанься оно оверлею, клавиша на ПК осталась бы нажатой.
        let overlay = replaced && pid != nil && (bypass() ?? (kind == .up))
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return true }
        if overlay {
            leaveSession(now: nil)
            return machine.process(stroke, front: false, synthetic: false) == .pass
        }
        // Автоповтор клавиши, чьё нажатие ушло как есть (окно сеанса ещё не узнали, перехват отключали): заменённый, он
        // нажал бы на ПК другую клавишу, а отпустилась бы только она. Поглотить; отпускание уйдёт как есть.
        if pid != nil, stroke.isRepeat, replaced, !machine.tracks(stroke.keyCode) { return false }
        if pid != nil, machine.repeatChangesReplacement(stroke) { return false }
        if pid != nil, kind != .flags,
           let line = lag.record(MoonlightKeysTap.lag(of: event), at: ProcessInfo.processInfo.systemUptime) {
            Log.moonlight.notice("клавиши Windows App: \(line, privacy: .public)")
        }
        leaveSession(now: pid)
        switch machine.process(stroke, front: pid != nil, synthetic: false) {
        case .pass, .hotKey, .mac:
            return true
        case let .modify(out):
            if out.keyCode != stroke.keyCode { event.setIntegerValueField(.keyboardEventKeycode, value: out.keyCode) }
            event.flags = CGEventFlags(rawValue: out.flags)
            event.setIntegerValueField(.eventSourceUserData, value: MoonlightKeys.marker)
            if let pid { sessionPID = pid }
            return true
        case let .replace(strokes):
            guard !strokes.isEmpty, let pid else { return false }
            if fuse.record(at: ProcessInfo.processInfo.systemUptime, autorepeat: stroke.isRepeat) {
                stopped = true
                let release = machine.releaseAll()
                if !release.isEmpty { post(release, sessionPID ?? pid) }
                Log.moonlight.error("клавиши Windows App: петля, перехват выключен")
                onLoop()
                return true
            }
            sessionPID = pid
            post(strokes, pid)
            return false
        }
    }

    /// Заменит ли машина это событие (проба на копии).
    private func replaces(_ stroke: KeyStroke) -> Bool {
        var probe = lock.withLock { machine }
        return probe.process(stroke, front: true, synthetic: false) != .pass
    }

    /// В очередь процесса Windows App, мимо перехватов.
    package static func send(_ strokes: [KeyStroke], to pid: pid_t) {
        let source = CGEventSource(stateID: .privateState)
        for stroke in strokes { MoonlightSystem.event(stroke, source: source)?.postToPid(pid) }
    }

    /// Спросить главный поток, но не ждать его дольше `limit`: занят — nil.
    package static func askMain(limit: TimeInterval = 0.05, _ question: @escaping @MainActor () -> Bool) -> Bool? {
        final class Answer: @unchecked Sendable { let lock = NSLock(); var value = false }
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            let value = MainActor.assumeIsolated { question() }
            answer.lock.withLock { answer.value = value }
            done.signal()
        }
        guard done.wait(timeout: .now() + limit) == .success else { return nil }
        return answer.lock.withLock { answer.value }
    }
}

/// Перехват для Windows App: ставится, только пока Windows App запущен и режим включён (и есть «Универсальный доступ»).
/// Уровень сеанса, свой поток (`WindowsAppKeysTap`), свои события — в очередь процесса Windows App, мимо перехватов.
@MainActor
package final class WindowsAppKeysService: ObservableObject {
    package static let shared = WindowsAppKeysService()

    /// Включено и есть «Универсальный доступ» — для строки состояния.
    @Published package private(set) var isRunning = false
    package private(set) var isTapActive = false
    /// Открыт переключатель программ Mac или оверлей снимка — клавиши им как есть; даёт приложение.
    package var bypass: () -> Bool = { false }
    @Published package private(set) var loopTripped = false
    private var tap: WindowsAppKeysTap?
    private var session: WindowsAppSession?

    private init() {
        WindowsAppFront.shared.onRunningChanged = { [weak self] running in
            Log.moonlight.notice("клавиши Windows App: Windows App \(running ? "запущен — перехват ставлю" : "вышел — перехват снимаю", privacy: .public)")
            self?.sync()
        }
        WindowsAppFront.shared.onFrontChanged = { [weak self] pid in self?.session?.setFront(pid) }
    }

    /// Нужен ли перехват: включено, есть доступ, не тесты, не сработал предохранитель.
    package nonisolated static func wanted(enabled: Bool, accessibility: Bool, testing: Bool, loopTripped: Bool) -> Bool {
        enabled && accessibility && !testing && !loopTripped
    }

    package func sync() {
        let wanted = Self.wanted(enabled: UserDefaults.standard.bool(forKey: Pref.windowsAppKeys), accessibility: Permissions.accessibility,
                                 testing: AppEnvironment.isRunningTests, loopTripped: loopTripped)
        isRunning = wanted
        guard wanted, WindowsAppFront.shared.isRunning else {
            if tap != nil { Log.moonlight.info("клавиши Windows App: перехват снят") }
            tap?.stop()
            tap = nil
            session = nil
            isTapActive = false
            return
        }
        if tap == nil {
            final class Link: @unchecked Sendable { weak var tap: WindowsAppKeysTap? }
            let link = Link()
            let session = WindowsAppSession(onChange: { link.tap?.frontChanged() })
            let tap = WindowsAppKeysTap(
                front: { session.pid }, freshFront: { session.freshPID },
                bypass: { WindowsAppKeysTap.askMain { WindowsAppKeysService.shared.bypass() } },
                onLoop: {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            WindowsAppKeysService.shared.loopTripped = true
                            WindowsAppKeysService.shared.sync()
                        }
                    }
                })
            link.tap = tap
            session.setFront(WindowsAppFront.shared.frontPID)
            self.session = session
            self.tap = tap
        }
        let was = isTapActive
        isTapActive = tap?.start() ?? false
        if was != isTapActive {
            Log.moonlight.notice("клавиши Windows App: перехват \(self.isTapActive ? "стоит" : "не встал", privacy: .public)")
        }
    }
}
