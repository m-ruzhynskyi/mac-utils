import AppKit
import MUCore

/// Обращения к настройкам системного Dock. Подменяются в тестах: настоящие настройки Mac тесты не читают и не меняют.
@MainActor
package struct SystemDockAccess {
    /// Включено ли автоскрытие сейчас.
    package var autohide: @MainActor () -> Bool
    /// Край экрана, у которого стоит системный Dock.
    package var edge: @MainActor () -> DockPlacement
    /// Можно ли управлять System Events. `ask` — macOS вправе показать запрос.
    package var permission: @MainActor (_ ask: Bool) async -> Bool
    /// Записать автоскрытие; false — не вышло.
    package var setAutohide: @MainActor (Bool) -> Bool

    package init(autohide: @escaping @MainActor () -> Bool, edge: @escaping @MainActor () -> DockPlacement = { .bottom },
                 permission: @escaping @MainActor (Bool) async -> Bool, setAutohide: @escaping @MainActor (Bool) -> Bool) {
        self.autohide = autohide; self.edge = edge; self.permission = permission; self.setAutohide = setAutohide
    }

    private nonisolated static let events = "com.apple.systemevents"

    /// Чтение — из `com.apple.dock`, запись — через System Events: она действует сразу, Dock не перезапускается.
    package static let system = SystemDockAccess(
        autohide: {
            guard !AppEnvironment.isRunningTests else { return false }
            CFPreferencesAppSynchronize("com.apple.dock" as CFString)
            return CFPreferencesCopyAppValue("autohide" as CFString, "com.apple.dock" as CFString) as? Bool ?? false
        },
        edge: {
            guard !AppEnvironment.isRunningTests else { return .bottom }
            let edge = CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String
            return edge.flatMap(DockPlacement.init(rawValue:)) ?? .bottom
        },
        permission: { ask in
            guard !AppEnvironment.isRunningTests else { return false }
            // О незапущенной программе macOS ответит «нет такого процесса»; окон у System Events нет.
            if NSRunningApplication.runningApplications(withBundleIdentifier: events).isEmpty,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: events) {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                configuration.addsToRecentItems = false
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            }
            // Запрос ждёт ответа человека — не на главном потоке.
            return await Task.detached {
                let target = NSAppleEventDescriptor(bundleIdentifier: events)
                guard let address = target.aeDesc else { return false }
                return AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, ask) == noErr
            }.value
        },
        setAutohide: { value in
            guard !AppEnvironment.isRunningTests else { return false }
            let source = """
                with timeout of 3 seconds
                    tell application id "\(events)"
                        set autohide of dock preferences to \(value)
                        return autohide of dock preferences
                    end tell
                end timeout
                """
            var error: NSDictionary?
            let answer = NSAppleScript(source: source)?.executeAndReturnError(&error)
            if let error { Log.window.info("Dock: автоскрытие не записано, код \(error[NSAppleScript.errorNumber] as? Int ?? 0)") }
            return error == nil && answer?.booleanValue == value
        })
}

/// Прячет системный Dock его же автоскрытием и возвращает прежнее значение (K1–K5, K8).
/// Прежнее значение записывается до изменения: упадём — следующий запуск продолжит или вернёт по записи.
@MainActor
package final class SystemDock {
    package enum Problem: Equatable, Sendable {
        /// Нет разрешения управлять System Events (K8).
        case denied
        case failed
    }

    package enum Outcome: Equatable, Sendable {
        case hidden, problem
        /// Автоскрытие выключил сам человек: прятать больше не надо (K5).
        case declined
        /// Пока ждали ответа, прятать передумали.
        case superseded
    }

    package static let key = "dockSystemAutohideBefore"

    private let access: SystemDockAccess
    private let defaults: UserDefaults
    /// Автоскрытие видели включённым: теперь «выключено» — это решение человека, а не запоздавшая запись.
    private var seenHidden = false
    private var attempt = 0
    /// Когда мы сами выключили автоскрытие: ещё пару секунд macOS может отдавать старое «включено».
    private var restoredAt: TimeInterval?
    package static let settling: TimeInterval = 2
    package private(set) var problem: Problem?
    package private(set) var isActive = false

    package init(access: SystemDockAccess? = nil, defaults: UserDefaults = .standard) {
        self.access = access ?? .system
        self.defaults = defaults
    }

    /// Каким автоскрытие было до нас; nil — мы его не трогали.
    package var before: Bool? { defaults.object(forKey: Self.key) as? Bool }
    /// Есть что возвращать: автоскрытие включили мы.
    package var needsRestore: Bool { before == false }
    package var edge: DockPlacement { access.edge() }
    package var isAutohideOn: Bool { access.autohide() }
    private var isHiddenAlready: Bool {
        if let restoredAt, ProcessInfo.processInfo.systemUptime - restoredAt < Self.settling { return false }
        return access.autohide()
    }

    /// Спрятать. `ask` — человек только что согласился, запрос macOS уместен; при запуске — нет.
    package func hide(ask: Bool) async -> Outcome {
        attempt += 1
        let mine = attempt
        problem = nil
        if isHiddenAlready {
            // Уже прячется сам: менять нечего, разрешение не нужно. Запись после падения не затираем.
            if before == nil { defaults.set(true, forKey: Self.key) }
            seenHidden = true
            isActive = true
            return .hidden
        }
        // Запись осталась после падения, а автоскрытие выключено: это сделал человек (K5).
        if needsRestore, !ask { forget(); return .declined }
        let allowed = await access.permission(ask)
        guard mine == attempt else { return .superseded }
        guard allowed else { problem = .denied; return .problem }
        // Пока ждали ответа, человек мог включить автоскрытие сам.
        let already = isHiddenAlready
        defaults.set(already, forKey: Self.key)
        seenHidden = already
        guard already || access.setAutohide(true) else {
            // Могло записаться, но не подтвердиться: возвращаем, как было.
            if access.autohide(), !access.setAutohide(false) { problem = .failed; return .problem }
            forget()
            problem = .failed
            return .problem
        }
        isActive = true
        return .hidden
    }

    /// Вернуть, как было. Не вышло — запись остаётся, попробуем при следующем запуске или по кнопке.
    package func restore() {
        attempt += 1
        let isOurs = isActive
        isActive = false
        problem = nil
        guard needsRestore else { return forget() }
        // Человек уже выключил автоскрытие сам — его значение не трогаем (K5). Сразу после своей записи «выключено» — ещё
        // не решение человека: записываем прежнее значение явно.
        if !access.autohide(), seenHidden || !isOurs { return forget() }
        guard access.setAutohide(false) else { problem = .failed; return }
        restoredAt = ProcessInfo.processInfo.systemUptime
        forget()
    }

    /// Не поменял ли автоскрытие человек. false — выключил: прятать больше не надо (K5).
    package func check() -> Bool {
        guard isActive else { return true }
        if access.autohide() { seenHidden = true; return true }
        guard seenHidden else { return true }
        forget()
        return false
    }

    private func forget() {
        defaults.removeObject(forKey: Self.key)
        isActive = false
        seenHidden = false
    }
}

/// Повторы, когда спрятать системный Dock при запуске не вышло: не больше трёх, раз в 10 с. Без системы: проверяется тестами.
package struct DockSystemRetry: Equatable {
    package static let limit = 3
    package static let pause: TimeInterval = 10
    private var left = limit
    private var last: TimeInterval

    package init(since: TimeInterval = 0) { last = since }

    package mutating func isDue(_ now: TimeInterval) -> Bool {
        guard left > 0, now - last >= Self.pause else { return false }
        left -= 1
        last = now
        return true
    }
}

/// Сторож края (K6, K7): системный Dock с автоскрытием выезжает, когда курсор упирается в край, — курсор до края не доходит.
/// Слушает движения мыши, только пока есть экраны, где это нужно.
@MainActor
final class DockEdgeKeeper {
    typealias Clamp = @MainActor (_ point: CGPoint, _ edge: DockPlacement, _ displays: [CGRect], _ neighbours: [CGRect]) -> CGPoint?

    private let clamp: () -> Clamp
    private var monitors: [Any] = []
    private var edge = DockPlacement.bottom
    private var displays: [CGRect] = []
    private var neighbours: [CGRect] = []

    init(clamp: @escaping () -> Clamp) { self.clamp = clamp }

    var isOn: Bool { !monitors.isEmpty }

    func update(edge: DockPlacement, displays: [CGRect], neighbours: [CGRect]) {
        (self.edge, self.displays, self.neighbours) = (edge, displays, neighbours)
        guard displays.isEmpty != monitors.isEmpty else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        guard !displays.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        let handler: (NSEvent) -> Void = { [weak self] event in
            let point = event.cgEvent?.location
            MainActor.assumeIsolated { if let self, let point, let target = self.target(point) { Self.move(to: target) } }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { handler($0); return $0 }) { monitors.append(local) }
    }

    func target(_ point: CGPoint) -> CGPoint? { clamp()(point, edge, displays, neighbours) }

    private static func move(to point: CGPoint) {
        guard !AppEnvironment.isRunningTests else { return }
        CGWarpMouseCursorPosition(point)
        // Иначе после переноса курсор на миг перестаёт слушаться мыши.
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// Где держать курсор: на каждом экране с нашей панелью, у какого бы края она ни стояла, — край берём у системного Dock.
    /// Экран занят окном целиком или без панели («нет») — свободен. Стрим впереди — нигде.
    nonisolated static func guarded(_ states: [DockPanelState], isStreamFront: Bool) -> Set<CGDirectDisplayID> {
        isStreamFront ? [] : Set(states.filter { !$0.isCovered }.map(\.displayID))
    }
}
