import AppKit
import ApplicationServices
import MUCore

/// «Подключаться без окна Windows App» (этап winapp-hidden-1212, вариант B): `.rdp` открывается в фоне и скрытым,
/// Connection Center закрывается до показа, на экране — только окно сеанса; после сеанса Windows App выходит сам, если
/// его запустили мы. Решения — `WindowsAppQuietMachine`, здесь только Accessibility и NSWorkspace.
///
/// Безопасный путь при любой неясности — как без настройки: листы и диалоги не закрываются, через `revealTimeout`
/// Windows App показывается целиком. Значок Windows App в Dock на время сеанса остаётся: его включает сам Windows App.
@MainActor
package final class WindowsAppQuiet {
    package static let shared = WindowsAppQuiet()

    /// Заголовки окон самого Windows App — даёт приложение.
    package var classifier = WindowsAppWindowClassifier(ownTitles: [])
    private var machine: WindowsAppQuietMachine?
    private var app: NSRunningApplication?
    private var timer: Timer?
    private var launch: Task<Void, Never>?

    private init() {}

    /// Открыть `.rdp` в Windows App без его окна. `bundleIDs` — чтобы найти уже запущенный Windows App.
    package func open(_ file: URL, appURL: URL, bundleIDs: [String]) {
        let running = Self.runningApp(bundleIDs)
        let keeps = running.map { Self.connectionCenterVisible(in: $0, classifier: classifier) } ?? false
        let now = ProcessInfo.processInfo.systemUptime
        if let current = machine, let app, !app.isTerminated, running?.processIdentifier == app.processIdentifier {
            machine = current.next(keepsConnectionCenter: keeps, now: now)
        } else {
            machine = WindowsAppQuietMachine(launchedByUs: running == nil, keepsConnectionCenter: keeps, now: now)
        }
        app = running
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        // Запускаем сами — скрытым: окна не появляются на экране, пока не закроем Connection Center. Уже работающий
        // Windows App не прячем: там могут быть другие сеансы.
        configuration.hides = running == nil
        Log.window.notice("RDP без окна Windows App: открываю \(running == nil ? "с запуском" : "в запущенном", privacy: .public)")
        launch?.cancel()
        launch = Task { [weak self] in
            let launched = try? await NSWorkspace.shared.open([file], withApplicationAt: appURL, configuration: configuration)
            guard let self, !Task.isCancelled else { return }
            if self.app == nil { self.app = launched ?? Self.runningApp(bundleIDs) }
            guard self.app != nil else {
                Log.window.error("RDP без окна Windows App: Windows App не запустился")
                self.stop()
                return
            }
            self.tick()
        }
    }

    private func schedule() {
        timer?.invalidate()
        let interval: TimeInterval
        switch machine?.phase {
        case .waiting?: interval = 0.25
        case .ending?: interval = 0.5
        case .session?: interval = 1.5
        case .done?, nil: return
        }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard var machine, let app else { return }
        let windows = app.isTerminated ? [] : Self.windows(of: app, classifier: classifier)
        let actions = machine.step(windows.map(\.info), running: !app.isTerminated, now: ProcessInfo.processInfo.systemUptime)
        self.machine = machine
        for action in actions { perform(action, app: app, windows: windows) }
        if machine.isDone { stop() } else { schedule() }
    }

    private func perform(_ action: WindowsAppQuietAction, app: NSRunningApplication, windows: [Snapshot]) {
        switch action {
        case .close(let index):
            guard let window = windows.first(where: { $0.info.index == index }) else { return }
            var button: CFTypeRef?
            if AXUIElementCopyAttributeValue(window.element, kAXCloseButtonAttribute as CFString, &button) == .success, let button,
               CFGetTypeID(button) == AXUIElementGetTypeID() {
                let result = AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
                Log.window.info("RDP без окна Windows App: Connection Center закрыт (\(result == .success ? "ок" : "ошибка AX", privacy: .public))")
            }
        case .reveal(let session):
            app.unhide()
            if let session, let window = windows.first(where: { $0.info.index == session }) {
                AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
            }
            app.activate()
            Log.window.info("RDP без окна Windows App: показан (\(session == nil ? "без окна сеанса" : "окно сеанса", privacy: .public))")
        case .quit:
            Log.window.notice("RDP без окна Windows App: сеанс закрыт — выхожу из Windows App")
            app.terminate()
        case .finish:
            break
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        machine = nil
        app = nil
    }

    // MARK: - Accessibility

    private struct Snapshot {
        let element: AXUIElement
        let info: WindowsAppWindow
    }

    private static func runningApp(_ bundleIDs: [String]) -> NSRunningApplication? {
        bundleIDs.lazy.compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first { !$0.isTerminated } }.first
    }

    private static func connectionCenterVisible(in app: NSRunningApplication, classifier: WindowsAppWindowClassifier) -> Bool {
        !app.isHidden && windows(of: app, classifier: classifier).contains { $0.info.kind == .connectionCenter && !$0.info.isMinimized }
    }

    /// Окна Windows App в фокусе Accessibility (тайм-аут 0,1 с: Windows App не должен задерживать Mac Utils).
    private static func windows(of app: NSRunningApplication, classifier: WindowsAppWindowClassifier) -> [Snapshot] {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return [] }
        return list.enumerated().map { index, window in
            let title = string(window, kAXTitleAttribute)
            let subrole = string(window, kAXSubroleAttribute)
            let info = WindowsAppWindow(index: index, kind: classifier.kind(title: title, appName: app.localizedName),
                                        isStandard: subrole == (kAXStandardWindowSubrole as String),
                                        hasSheet: hasSheet(window), isMinimized: bool(window, kAXMinimizedAttribute))
            return Snapshot(element: window, info: info)
        }
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func bool(_ element: AXUIElement, _ attribute: String) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return false }
        return (value as? Bool) ?? false
    }

    private static func hasSheet(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement] else { return false }
        return children.contains { string($0, kAXRoleAttribute) == (kAXSheetRole as String) }
    }
}
