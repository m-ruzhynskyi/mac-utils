import AppKit
import MUCore

/// Клавиатура Mac в Windows App (этап ④, «Решение владельца»): родные настройки Windows App плюс небольшой режим
/// Mac Utils для сочетаний, которых Windows App не переводит. Движок — тот же, что у Moonlight (`MoonlightKeysMachine`,
/// `MoonlightKeysTap`), таблица — урезанная. По умолчанию выключено. «Клавиши Windows» Windows App и так не трогают
/// (он в исключениях `AppExclusions`), поэтому двойной замены нет.
package enum WindowsAppKeys {
    /// Windows App (бывший Microsoft Remote Desktop) для macOS.
    package static let bundleIDs: Set<String> = ["com.microsoft.rdc.macos"]

    /// Что Windows App делает сам или что должно остаться поведением Mac — не трогаем:
    /// - ⌘C ⌘V ⌘X ⌘Z ⌘A ⌘F — Windows App переводит в Ctrl сам (режим клавиатуры Mac), буфер обмена — его;
    /// - ⌘W, ⌘Q — окна и выход самого Windows App, как в любой программе Mac;
    /// - ⌃⌘Q — блокировка Mac (система забирает раньше); ⌥Tab — Windows App и так шлёт Alt+Tab;
    /// - ⇧⌘4 — снимок экрана Mac.
    package static let untouched: Set<String> = ["copy", "paste", "cut", "undo", "selectAll", "find", "close", "quit", "lock", "altTab", "snip"]

    /// Таблица замен для Windows App: ⌘S/⌘N/⌘T/⌘P → Ctrl, ⇧⌘Z → Ctrl+Y, ⌘←/→/↑/↓ → Home/End, ⌥←/→ → Ctrl+←/→,
    /// ⌥⌫ и ⌘⌫, ⌥⌘R → Win+R, ⌥⌘D → Win+D, ⌘Tab — программы Mac.
    package static let table: [MoonlightShortcut] = MoonlightShortcut.all.filter { !untouched.contains($0.id) }

    package static var enabled: Set<String> { Set(table.filter(\.enabledByDefault).map(\.id)) }

    /// Машина для перехвата Windows App: ⌘ придерживается, как у Moonlight (⌘ отдельно — Win на ПК; сочетание вне
    /// таблицы — ⌘ и клавиша как есть, Windows App решит сам). Горячие клавиши Mac Utils не ловим: Windows App системные
    /// сочетания не выключает — они срабатывают сами.
    package static func machine() -> MoonlightKeysMachine {
        var machine = MoonlightKeysMachine(enabled: enabled, commandMode: .hide)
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

    /// pid Windows App, если он впереди.
    package var pid: pid_t? {
        guard let front, !front.isTerminated, let id = front.bundleIdentifier, WindowsAppKeys.bundleIDs.contains(id) else { return nil }
        return front.processIdentifier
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
    /// ⌘Tab при Windows App впереди — переключатель программ Mac; даёт приложение (как у Moonlight).
    package var runMac: (MoonlightMacAction) -> Void = { _ in }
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
            tap.onMac = { [weak self] action in self?.runMac(action) }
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
