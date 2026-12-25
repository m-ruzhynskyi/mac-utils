import AppKit
import MUCore

/// Как часто перечитывать окна: часто, пока человек работает или что-то меняется, редко в покое. Без системы: проверяется
/// тестами.
package struct DockPace: Equatable {
    package static let fast: TimeInterval = 0.25
    package static let slow: TimeInterval = 1
    /// Сколько после последнего события опрашиваем часто.
    package static let calm: TimeInterval = 3
    private var last: TimeInterval

    package init(now: TimeInterval = 0) { last = now }

    package mutating func wake(_ now: TimeInterval) { last = max(last, now) }

    /// `input` — сколько секунд назад трогали мышь или клавиатуру, `isBusy` — открыт выбор окна, тянут значок, окно уходит.
    package func interval(now: TimeInterval, input: TimeInterval, isBusy: Bool) -> TimeInterval {
        isBusy || input < Self.calm || now - last < Self.calm ? Self.fast : Self.slow
    }

    /// Пора ли читать окна. Таймер идёт с шагом `fast`, но в покое только спрашивает, не тронули ли мышь или клавиши: ⌘W
    /// после паузы виден сразу. `read` — когда читали в прошлый раз.
    package func isDue(now: TimeInterval, read: TimeInterval, input: TimeInterval, isBusy: Bool) -> Bool {
        now - read >= interval(now: now, input: input, isBusy: isBusy) - Self.fast / 2
    }
}

/// Почему опрос стоит. Причин бывает две сразу: экран погас заблокированным и включился всё ещё заблокированным.
package struct DockPause: OptionSet, Sendable {
    package let rawValue: Int
    package init(rawValue: Int) { self.rawValue = rawValue }
    package static let asleep = DockPause(rawValue: 1)
    package static let locked = DockPause(rawValue: 2)
}

/// Запущенные программы в памяти. Каждое чтение свойства `NSRunningApplication` — запрос к системе, поэтому перечитываем
/// после события, а не при каждом опросе; раз в `keep` — на случай, если о смене никто не сообщил (программа стала фоновой).
@MainActor
package final class DockAppList {
    package struct Entry: Equatable {
        package let app: DockApp
        package let policy: NSApplication.ActivationPolicy
        package let isHidden: Bool
        package init(app: DockApp, policy: NSApplication.ActivationPolicy, isHidden: Bool) { self.app = app; self.policy = policy; self.isHidden = isHidden }
    }

    package static let keep: TimeInterval = 5
    private let read: @MainActor () -> [Entry]
    private var entries: [Entry]?
    private var readAt: TimeInterval = 0

    package init(read: @escaping @MainActor () -> [Entry] = DockAppList.system) { self.read = read }

    package func list(now: TimeInterval) -> [Entry] {
        if let entries, now - readAt < Self.keep { return entries }
        let fresh = read()
        entries = fresh
        readAt = now
        return fresh
    }

    package func invalidate() { entries = nil }

    package static func system() -> [Entry] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            // Большинство процессов — фоновые службы без окон: остальное о них не спрашиваем.
            let policy = app.activationPolicy
            guard policy != .prohibited, !app.isTerminated else { return nil }
            return Entry(app: DockApp(pid: app.processIdentifier, name: app.localizedName ?? app.bundleIdentifier ?? "?", bundleID: app.bundleIdentifier,
                                      launched: app.launchDate), policy: policy, isHidden: app.isHidden)
        }
    }
}
