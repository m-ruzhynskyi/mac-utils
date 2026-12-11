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

/// Windows App впереди: кэш по `didActivateApplicationNotification`; запущен ли — по запуску и выходу программ.
@MainActor
package final class WindowsAppFront {
    package static let shared = WindowsAppFront()
    package var onRunningChanged: ((Bool) -> Void)?
    private var front: NSRunningApplication?
    package private(set) var isRunning = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        front = NSWorkspace.shared.frontmostApplication
        isRunning = Self.running()
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.front = app }
        })
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let id = app?.bundleIdentifier, WindowsAppKeys.bundleIDs.contains(id) else { return }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let now = Self.running()
                    guard now != self.isRunning else { return }
                    self.isRunning = now
                    self.onRunningChanged?(now)
                }
            })
        }
    }

    /// pid Windows App, если он впереди и впереди его окно сеанса (не Connection Center и не настройки).
    package var pid: pid_t? {
        guard let front, !front.isTerminated, let id = front.bundleIdentifier, WindowsAppKeys.bundleIDs.contains(id) else { return nil }
        let pid = front.processIdentifier
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = windowCache, cached.pid == pid, now - cached.at < Self.windowCacheTime { return cached.session ? pid : nil }
        let session = WindowsAppKeys.isSessionWindow(title: Self.focusedWindowTitle(pid), appName: front.localizedName)
        windowCache = (pid, now, session)
        return session ? pid : nil
    }

    /// Окно перечитывается не чаще раза в полсекунды (не спрашивать Windows App на каждое нажатие).
    private static let windowCacheTime: TimeInterval = 0.5
    private var windowCache: (pid: pid_t, at: TimeInterval, session: Bool)?

    /// Заголовок окна в фокусе (Accessibility; доступ у перехвата и так есть). nil — не прочитать: замен нет.
    private static func focusedWindowTitle(_ pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success, let window,
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else { return nil }
        return title as? String
    }

    private static func running() -> Bool {
        WindowsAppKeys.bundleIDs.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).filter { !$0.isTerminated }.isEmpty }
    }
}

/// Перехват для Windows App: ставится, только пока Windows App запущен и режим включён (и есть «Универсальный доступ»).
/// Уровень сеанса, события — в очередь процесса Windows App (`.pid`): мимо системы, как у Moonlight.
@MainActor
package final class WindowsAppKeysService: ObservableObject {
    package static let shared = WindowsAppKeysService()

    /// Включено и есть «Универсальный доступ» — для строки состояния.
    @Published package private(set) var isRunning = false
    package private(set) var isTapActive = false
    /// Открыт переключатель программ Mac или оверлей снимка — клавиши им как есть; даёт приложение.
    package var bypass: () -> Bool = { false }
    @Published package private(set) var loopTripped = false
    private var tap: MoonlightKeysTap?

    private init() {
        WindowsAppFront.shared.onRunningChanged = { [weak self] running in
            Log.moonlight.notice("клавиши Windows App: Windows App \(running ? "запущен — перехват ставлю" : "вышел — перехват снимаю", privacy: .public)")
            self?.sync()
        }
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
            isTapActive = false
            return
        }
        if tap == nil {
            let tap = MoonlightKeysTap(level: .session, route: .pid, machine: WindowsAppKeys.machine())
            tap.frontPID = { WindowsAppFront.shared.pid }
            tap.bypass = { [weak self] in self?.bypass() ?? false }
            tap.onLoop = { [weak self] in
                self?.loopTripped = true
                self?.sync()
            }
            self.tap = tap
        }
        let was = isTapActive
        isTapActive = tap?.start() ?? false
        if was != isTapActive {
            Log.moonlight.notice("клавиши Windows App: перехват \(self.isTapActive ? "стоит" : "не встал", privacy: .public)")
        }
    }
}
