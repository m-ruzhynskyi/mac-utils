import AppKit
import MUCore

/// Программы, которые показывают рабочий стол ПК. MU Stream — отдельная программа со своей лицензией: здесь только её
/// bundle id, клавиши Mac → ПК она переводит сама.
package enum StreamApps {
    package static let muStream = "com.mruzhynskyi.mustream"
    package static let all: Set<String> = [MoonlightKeys.bundleID, muStream]

    /// Чей стрим прятать или показывать по ⌃⌥⌘W: тот, что впереди, иначе — спрятанный раньше.
    package static func target(front: String?, moonlightFront: Bool, hidden: String?) -> String? {
        if moonlightFront { return MoonlightKeys.bundleID }
        return front == muStream ? muStream : hidden
    }
}

/// Выход из стрима на Mac (тест 321925a): прошлая программа Mac для ⌘Tab (если переключатель Mac Utils выключен) и
/// «запасной выход» ⌃⌥⌘W — спрятать стрим и вернуть прошлую программу, повторно — снова стрим.
package enum MoonlightEscape {
    package enum Step: Equatable, Sendable {
        /// Moonlight впереди — спрятать его, впереди прошлая программа Mac.
        case hideStream
        /// Стрим спрятали этим же сочетанием — показать снова.
        case showStream
        /// Как обычно: открыть «Рабочий стол ПК».
        case open
    }

    package static func step(moonlightFront: Bool, moonlightRunning: Bool, hiddenByEscape: Bool) -> Step {
        if moonlightFront { return .hideStream }
        if moonlightRunning, hiddenByEscape { return .showStream }
        return .open
    }

    /// Программа впереди до стрима: последняя из `recent` (новые в начале), не стрим, не Mac Utils и живая.
    package static func previous<App>(in recent: [App], bundle: (App) -> String?, pid: (App) -> pid_t, alive: (App) -> Bool,
                                      streams: Set<String>, ownPID: pid_t) -> App? {
        recent.first { !streams.contains(bundle($0) ?? "") && pid($0) != ownPID && alive($0) }
    }
}

/// Системная часть выхода: история передних программ (по `didActivateApplicationNotification`) и действия.
@MainActor
package final class MoonlightReturn {
    package static let shared = MoonlightReturn()
    private var recent: [NSRunningApplication] = []
    /// Стрим спрятан сочетанием ⌃⌥⌘W (повторное нажатие — показать снова).
    package var hiddenByEscape: Bool { hiddenStream != nil }
    /// Какой стрим спрятан (bundle id).
    private var hiddenStream: String?
    private var observers: [NSObjectProtocol] = []

    private init() {
        if let front = NSWorkspace.shared.frontmostApplication { recent = [front] }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let app else { return }
                let me = MoonlightReturn.shared
                me.recent.removeAll { $0.processIdentifier == app.processIdentifier || $0.isTerminated }
                me.recent.insert(app, at: 0)
                if me.recent.count > 12 { me.recent.removeLast(me.recent.count - 12) }
                // Стрим снова впереди (⌘Tab, Dock, ⌃⌥⌘W) — «спрятан» больше не верно.
                if app.bundleIdentifier == me.hiddenStream { me.hiddenStream = nil }
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            let bundle = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                if bundle == MoonlightReturn.shared.hiddenStream { MoonlightReturn.shared.hiddenStream = nil }
            }
        })
    }

    /// Начать следить (при запуске приложения — чтобы история была до первого ⌘Tab).
    package func start() {}

    private func running(_ bundle: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first { !$0.isTerminated }
    }

    /// Прошлая программа Mac впереди; её нет — Finder. false — некого показать.
    @discardableResult
    package func activatePrevious() -> Bool {
        let target = MoonlightEscape.previous(in: recent, bundle: \.bundleIdentifier, pid: \.processIdentifier, alive: { !$0.isTerminated },
                                              streams: StreamApps.all, ownPID: getpid())
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        guard let target else { return false }
        Log.moonlight.info("клавиши Moonlight: впереди прошлая программа Mac")
        return target.activate(options: [])
    }

    /// ⌃⌥⌘W: что сделать сейчас. true — сделано здесь (спрятать или показать стрим), false — открыть «Рабочий стол ПК».
    package func escape() -> Bool {
        let front = MoonlightFrontDetector.shared.front.bundle, moonlightFront = MoonlightSystem.frontPID != nil
        let stream = StreamApps.target(front: front, moonlightFront: moonlightFront, hidden: hiddenStream)
        let app = stream.flatMap(running)
        let step = MoonlightEscape.step(moonlightFront: moonlightFront || front == StreamApps.muStream, moonlightRunning: app != nil,
                                        hiddenByEscape: hiddenByEscape)
        switch step {
        case .hideStream:
            Log.moonlight.info("клавиши Moonlight: запасной выход — стрим спрятан, впереди Mac")
            app?.hide()
            activatePrevious()
            hiddenStream = stream
            return true
        case .showStream:
            Log.moonlight.info("клавиши Moonlight: запасной выход — снова стрим")
            app?.unhide()
            app?.activate(options: [])
            return true
        case .open:
            return false
        }
    }
}
