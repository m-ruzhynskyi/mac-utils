import AppKit
import MUStreamCore
import MUStreamEngine

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private let arguments: [String]
    private var controlled: Bool { arguments.contains("--control") }
    /// Тести підставляють свій сеанс.
    var session: StreamSession?
    private lazy var connectWindow = makeConnectWindow()
    private(set) lazy var streamWindow = makeStreamWindow()
    private var statusItem: NSStatusItem?
    private var activity: (any NSObjectProtocol)?
    private var lines = LineBuffer()
    private let output = ControlOutput(.standardOutput)
    private var lastHost = "", lastSettings = StreamSettings()
    /// Збережені ПК окремої MU Stream; під керуванням Mac Utils не показується й не змінюється.
    private var book: HostBook?
    /// Іде «Завершити сеанс на ПК»: закрите вікно ще не кінець, Mac Utils не має завершувати MU Stream.
    private var quittingOnPC = false
    private var signalSources: [any DispatchSourceSignal] = []
    /// Останні адреса й параметри прототипу.
    private let defaults = UserDefaults.standard

    init(arguments: [String]) { self.arguments = arguments }

    func applicationDidFinishLaunching(_: Notification) {
        StreamLog.shared.start()
        // Попередній запуск міг упасти, поки сполучення мови були в нас: повернути macOS ті, що ввімкнені в налаштуваннях.
        SystemHotKeys.marker = SystemHotKeys.markerURL(controlled: controlled)
        SystemHotKeys.restoreAfterExit()
        // SIGTERM (Mac Utils завершує процес, що не вийшов сам) і SIGINT оминають `applicationShouldTerminate`:
        // сполучення мови й ⌥⌘D та режим екрана повертаємо тут, потім вихід.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    StreamLog.shared.write("сигнал \(number): повертаю сполучення й режим екрана, виходжу")
                    self?.streamWindow.restoreSessionHolds()
                    exit(0)
                }
            }
            source.resume()
            signalSources.append(source)
        }
        NSApp.mainMenu = Self.menu()
        lastHost = defaults.string(forKey: "host") ?? ""
        // Остання вибрана роздільність; уперше — рідна роздільність панелі.
        lastSettings = defaults.data(forKey: "settings").flatMap { try? JSONDecoder().decode(StreamSettings.self, from: $0) } ?? Self.firstSettings()
        do {
            let store = try HostStore()
            let session = StreamSession(store: store)
            if !controlled {
                book = HostBook(store: store, saved: defaults.data(forKey: "hosts"), lastHost: lastHost, lastSettings: lastSettings) { [defaults] in
                    defaults.set($0, forKey: "hosts")
                }
            }
            session.onState = { [weak self] in self?.changed($0) }
            session.onStats = { [weak self] in
                self?.streamWindow.show($0)
                self?.report(.stats($0))
            }
            streamWindow.releaseInputBeforeStop(of: session)
            session.onAskRestart = { [weak self, weak session] app in
                self?.streamWindow.askRestart(app: app) { session?.answerRestart($0) }
            }
            self.session = session
        } catch {
            StreamLog.shared.write("файл зв’язування не прочитано: \(error)")
            connectWindow.title = "MU Stream: файл зв’язування пошкоджено"
        }
        // Mac засинає — з’єднання все одно обірветься. Закриваємо чисто й чекаємо: Mac не засне, доки цей блок не завершиться.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.session?.stopBeforeSleep() }
        }
        // Вікно за цих подій лишається ключовим, тож захоплений курсор повертаємо самі.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification] {
            workspace.addObserver(self, selector: #selector(systemNeedsCursor), name: name, object: nil)
        }
        workspace.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        for name in ["com.apple.screenIsLocked", "com.apple.screensaver.didstart"] {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(systemNeedsCursor), name: Notification.Name(name), object: nil,
                                                                suspensionBehavior: .deliverImmediately)
        }
        // Екран блокування й інший користувач: сполучення мови й режим екрана — знову macOS (пароль набирають її мовою).
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(systemAway), name: Notification.Name("com.apple.screenIsLocked"), object: nil,
                                                            suspensionBehavior: .deliverImmediately)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(systemBack), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil,
                                                            suspensionBehavior: .deliverImmediately)
        workspace.addObserver(self, selector: #selector(systemAway), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(systemBack), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        // Невдале повернення режиму екрана (екран зник) — ще раз, коли екрани повернуться.
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            workspace.addObserver(self, selector: #selector(retryDisplayMode), name: name, object: nil)
        }
        // Екрани сплять: вікно «не видно», але режим не чіпаємо — інакше на пробудженні екран перемкнувся б ще раз.
        workspace.addObserver(self, selector: #selector(screensSlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        // Інша програма стала активною (і не з нас: з іншого монітора) — чи не закрила вона картинку.
        workspace.addObserver(self, selector: #selector(otherAppActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screensWoke), name: NSWorkspace.screensDidWakeNotification, object: nil)
        if controlled {
            report(.hello)
            readCommands()
        } else if let i = arguments.firstIndex(of: "--connect"), arguments.indices.contains(i + 1) {
            connect(arguments[i + 1], book?.list.host(arguments[i + 1])?.settings ?? lastSettings)
        } else {
            showConnect()
        }
    }

    @objc private func systemNeedsCursor() { streamWindow.systemNeedsCursor() }
    @objc private func systemAway() { streamWindow.setSystemAway(true) }
    @objc private func systemBack() { streamWindow.setSystemAway(false) }
    @objc private func retryDisplayMode() { streamWindow.retryDisplayMode() }
    @objc private func screensSlept() { streamWindow.setScreensAsleep(true) }
    @objc private func otherAppActivated() { if streamWindow.isOpen { streamWindow.otherAppActivated() } }
    @objc private func screensWoke() { streamWindow.setScreensAsleep(false) }
    @objc private func spaceChanged() { streamWindow.spaceChanged() }

    // MARK: Вікна

    private func makeConnectWindow() -> ConnectWindow {
        let window = ConnectWindow()
        window.center()
        window.onConnect = { [weak self] host, settings in self?.connect(host, settings) }
        window.onAdd = { [weak self] address, name in
            guard let self else { return }
            book?.add(address, name: name, fallback: lastSettings)
        }
        window.onRename = { [weak self] in self?.book?.rename($0, to: $1) }
        window.onDelete = { [weak self] address in
            guard let self else { return }
            do { try book?.remove(address) } catch { StreamLog.shared.write("ключ зв’язування не видалено: \(error)") }
            // Старі ключі (для попередніх збірок) — на той ПК, що тепер останній.
            if SavedHosts.same(lastHost, address) {
                lastHost = book?.list.last?.address ?? ""
                defaults.set(lastHost, forKey: "host")
            }
        }
        return window
    }

    private func makeStreamWindow() -> StreamWindow {
        let window = newStreamWindow()
        window.onDisconnect = { [weak self] in self?.disconnectPressed() }
        // Файли з Finder — лише під керуванням Mac Utils: передає вона.
        window.acceptsFiles = controlled
        window.onFiles = { [weak self] in self?.report($0) }
        window.onRetry = { [weak self] in
            guard let self else { return }
            session?.start(host: lastHost, settings: lastSettings)
        }
        window.onClose = { [weak self] in
            guard let self else { return }
            session?.stop()
            if !controlled { showConnect() } else if !quittingOnPC { report(.closed) }
        }
        return window
    }

    // Тести підміняють, щоб нічого не показувати.
    func newStreamWindow() -> StreamWindow { StreamWindow() }
    func unhideApp() { NSApp.unhide(nil) }
    func activateApp() { NSApp.activate() }

    func showConnect() {
        if let book {
            book.refresh(settings: lastSettings)
            connectWindow.show(book.list) { [book] address in
                let host = book.pairing(address)
                return ConnectWindow.Pairing(paired: host != nil, date: host?.paired, name: host?.name ?? "")
            }
        } else {
            // Файл зв’язування пошкоджено (причина — у заголовку): лише остання адреса, нічого не записуємо.
            connectWindow.show(SavedHosts.migrate(lastHost: lastHost, lastSettings: lastSettings, paired: [], now: Date())) { _ in
                ConnectWindow.Pairing(paired: false, date: nil, name: "")
            }
        }
        connectWindow.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func connect(_ host: String, _ settings: StreamSettings, id: Int? = nil) {
        session?.stop()  // команда `connect` під час сеансу: спершу завершити його (його `ended` — ще зі старим номером)
        sessionID = id
        guard let session else {
            // Під керуванням вікна з помилкою не видно: сказати Mac Utils, чому сеансу не буде, і що вікна немає —
            // тоді Mac Utils завершить процес, а не лишить значок у Dock без вікна.
            let failure = StreamFailure.pairingStore(HostStore.defaultFilePath)
            report(.notice(failure.message))
            report(.state(.ended(.failed(failure))))
            report(.closed)
            return
        }
        (lastHost, lastSettings) = (host, settings)
        if !controlled {
            book?.used(host, settings: settings)
            defaults.set(host, forKey: "host")
            defaults.set(try? JSONEncoder().encode(settings), forKey: "settings")
        }
        connectWindow.orderOut(nil)
        session.onFrame = streamWindow.frameSink
        streamWindow.begin(name: host, settings: settings)
        activateApp()
        session.start(host: host, settings: settings)
        // Відкладений запуск (попереднє з’єднання ще зупиняється, іде «Завершити сеанс на ПК») мовчить, доки не почнеться.
        // Mac Utils чекає першої події нового сеансу — підтвердити, що `connect` прийнято.
        if session.isStartPending { report(.state(.checking)) }
    }

    private func disconnect() {
        session?.stop()
        streamWindow.close()
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showCurrent()
        return true
    }

    /// Прийшли через ⌘Tab або Dock: вікно, сховане ⌘H, саме не повернеться.
    func applicationDidBecomeActive(_: Notification) { if streamWindow.isOpen { streamWindow.appBecameActive() } }

    func applicationDidResignActive(_: Notification) { if streamWindow.isOpen { streamWindow.appResignedActive() } }

    /// Сховала система («Сховати» з Dock, ⌘⌥H з іншої програми) чи показала: режим екрана — за видимістю картинки.
    func applicationDidHide(_: Notification) { streamWindow.appHiddenChanged() }
    func applicationDidUnhide(_: Notification) { streamWindow.appHiddenChanged() }

    @objc func showCurrent() {
        unhideApp()
        // Вікно завершеного сеансу («Сеанс перервано») теж лишається поточним, поки його не закрили, навіть сховане.
        if streamWindow.isOpen { streamWindow.makeKeyAndOrderFront(nil); activateApp() } else if !controlled { showConnect() }
    }

    // MARK: Стан

    private func changed(_ state: SessionState) {
        let name = session.map { $0.hostName.isEmpty ? lastHost : $0.hostName } ?? lastHost
        streamWindow.show(state, name: name)
        showStatusItem(state.isActive)
        keepAwake(state == .streaming)
        report(.state(state))
    }

    /// Поки триває сеанс, екран не гасне, а macOS не сповільнює програму.
    private func keepAwake(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled], reason: "Сеанс з ПК")
        } else if !on, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }

    /// Те саме, що значок у Dock, але під рукою: показати вікно й відключитися.
    private func showStatusItem(_ on: Bool) {
        if on, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "display", accessibilityDescription: "MU Stream")
            let menu = NSMenu()
            menu.addItem(withTitle: "Показати вікно", action: #selector(showCurrent), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Відключитися", action: #selector(disconnectPressed), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Завершити сеанс на ПК", action: #selector(quitOnPC(_:)), keyEquivalent: "").target = self
            item.menu = menu
            statusItem = item
        } else if !on, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    /// Під керуванням Mac Utils «Відключитися» робить вона: спершу блокує Windows. Не відповіла за 5 с — відключаємося самі.
    @objc func disconnectPressed() {
        guard controlled else { return disconnect() }
        report(.disconnectRequested)
        disconnectAsks += 1
        let (ask, mine) = (disconnectAsks, sessionID)
        DispatchQueue.main.asyncAfter(deadline: .now() + disconnectFallback) { [weak self] in
            // Вікно ще відкрите, нового підключення не було — Mac Utils не відповіла.
            guard let self, ask == self.disconnectAsks, mine == self.sessionID, self.streamWindow.isOpen else { return }
            StreamLog.shared.write("Mac Utils не відключила за \(Int(self.disconnectFallback)) с — відключаюся сама")
            self.disconnect()
        }
    }

    /// Скільки чекати, поки Mac Utils відключить після `disconnect-requested`. Тести вкорочують.
    var disconnectFallback: Double = 5
    private var disconnectAsks = 0
    /// Номер сеансу від Mac Utils (`connect.id`): з ним ідуть події, щоб запізнілі події попереднього сеансу не плутались.
    private var sessionID: Int?

    private static func firstSettings() -> StreamSettings {
        var s = StreamSettings()
        if let (width, height) = ConnectWindow.nativePixels() { (s.width, s.height) = (width, height) }
        return s
    }

    /// Відключитися й закрити програму на ПК: наступне підключення запустить її з новим режимом дисплея.
    @objc func quitOnPC(_: Any?) {
        guard let session, !lastHost.isEmpty else { return }
        let open = streamWindow.isOpen
        quittingOnPC = true
        session.quitOnHost(lastHost) { [weak self] problem in
            guard let self else { return }
            quittingOnPC = false
            if controlled {
                if let problem { report(.notice(problem)) }
                if !streamWindow.isOpen { report(.closed) }
                return
            }
            guard let problem else { return }
            showConnect()
            connectWindow.title = "MU Stream: \(problem)"
        }
        if open { streamWindow.close() }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action != #selector(quitOnPC(_:)) || (!lastHost.isEmpty && session != nil) }

    // MARK: Керування від Mac Utils

    private func report(_ event: ControlEvent) {
        guard controlled else { return }
        deliver(event, session: sessionID)
    }

    /// Тести підміняють, щоб бачити події.
    func deliver(_ event: ControlEvent, session: Int?) { output.send(event, session: session) }

    private func readCommands() {
        FileHandle.standardInput.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { self?.received(data) }
        }
    }

    private func received(_ data: Data) {
        // Канал закрито: Mac Utils завершилася — сеанс без керування не лишаємо.
        guard !data.isEmpty else { return NSApp.terminate(nil) }
        lines.append(data).compactMap(ControlCommand.init(line:)).forEach(run)
    }

    func run(_ command: ControlCommand) {
        switch command {
        case let .connect(host, settings, id): connect(host, settings, id: id)
        case .lock:
            let sent = streamWindow.sendWinL()
            StreamLog.shared.write(sent ? "Win+L надіслано" : "Win+L не надіслано: сеансу немає")
        case .disconnect: disconnect()
        case .show: showCurrent()
        case .quit: NSApp.terminate(nil)
        case let .filesTarget(on, text, session):
            guard session == nil || session == sessionID else { return }
            streamWindow.filesTarget(on: on, text: text)
        case let .filesProgress(text, fraction, cancel, session):
            guard session == nil || session == sessionID else { return }
            streamWindow.filesProgress(text: text, fraction: fraction, cancel: cancel)
        }
    }

    // MARK: Вихід

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard let session else { return .terminateNow }
        session.stop()
        // Не раніше, ніж повернемо .terminateLater; бібліотека чекає на мережу, довше 5 с не тримаємо.
        session.whenStopped { [weak self] in DispatchQueue.main.async { self?.finishTermination() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.finishTermination() }
        return .terminateLater
    }

    private var terminated = false
    private func finishTermination() {
        guard !terminated else { return }
        terminated = true
        streamWindow.restoreSessionHolds()
        StreamLog.shared.flush()
        if controlled { output.flush(seconds: 0.5) }
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { !controlled && session?.state.isActive != true && !connectWindow.isVisible }

    /// Поки йде сеанс, клавіші забирає вікно раніше за меню (StreamApplication.swift).
    static func menu() -> NSMenu {
        let bar = NSMenu()
        let app = NSMenu(), edit = NSMenu(title: "Правка"), window = NSMenu(title: "Вікно")
        app.addItem(withTitle: "Сховати MU Stream", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "Сховати інші", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Показати всі", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Завершити сеанс на ПК", action: #selector(quitOnPC(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Завершити MU Stream", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for (title, action, key) in [("Вирізати", #selector(NSText.cut(_:)), "x"), ("Копіювати", #selector(NSText.copy(_:)), "c"),
                                     ("Вставити", #selector(NSText.paste(_:)), "v"), ("Вибрати все", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        window.addItem(withTitle: "Згорнути", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Закрити", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Повний екран", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "")
        // Без клавіші: під час сеансу клавіші йдуть на ПК.
        window.addItem(withTitle: "Реальний розмір (1:1)", action: #selector(StreamWindow.actualSize(_:)), keyEquivalent: "")
        window.addItem(withTitle: "Перемикати роздільність екрана Mac", action: #selector(StreamWindow.toggleDisplaySwitching(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Показати лише область…", action: #selector(StreamWindow.showAreaPrompt(_:)), keyEquivalent: "")
        window.addItem(withTitle: "Весь стіл", action: #selector(StreamWindow.showWholeDesk(_:)), keyEquivalent: "")
        for menu in [app, edit, window] {
            let item = NSMenuItem()
            item.submenu = menu
            bar.addItem(item)
        }
        return bar
    }
}
