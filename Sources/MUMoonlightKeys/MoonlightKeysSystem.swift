import AppKit
import MUCore

/// Окно Moonlight: оконный режим или на весь экран (полноэкранный или без рамки — по рамке их не различить).
package enum MoonlightWindowMode: Equatable, Sendable {
    case none
    case windowed
    case fullScreen

    package var title: String {
        switch self {
        case .none: return "окна нет"
        case .windowed: return "в окне"
        case .fullScreen: return "на весь экран"
        }
    }

    /// `window` — рамка самого большого обычного окна Moonlight, `screens` — рамки дисплеев (одна система координат).
    package static func of(window: CGRect?, screens: [CGRect]) -> MoonlightWindowMode {
        guard let window, window.width > 0 else { return .none }
        let full = screens.contains { screen in
            abs(screen.minX - window.minX) <= 2 && abs(screen.minY - window.minY) <= 2
                && abs(screen.width - window.width) <= 2 && abs(screen.height - window.height) <= 2
        }
        return full ? .fullScreen : .windowed
    }
}

/// Куда отправлять свои события (замены с придержанной ⌘ и «Win+L в стрим»).
package enum MoonlightPostRoute: String, Sendable, CaseIterable {
    /// В очередь процесса Moonlight (`postToPid`), мимо tap.
    case pid
    /// Как с клавиатуры, на уровне HID: проходит все tap, в том числе Moonlight.
    case hid
    /// На уровне сеанса.
    case session

    package var title: String {
        switch self {
        case .pid: return "в процесс Moonlight"
        case .hid: return "как с клавиатуры (HID)"
        case .session: return "на уровне сеанса"
        }
    }
}

/// Системная часть: Moonlight впереди, его окно, отправка событий. Только чтение, кроме отправки своих событий.
@MainActor
package enum MoonlightSystem {
    package static var front: NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == MoonlightKeys.bundleID else { return nil }
        return app
    }

    package static var running: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: MoonlightKeys.bundleID).first
    }

    /// Рамка самого большого обычного окна Moonlight (Quartz).
    package static func windowFrame(pid: pid_t) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        return list.compactMap { info -> CGRect? in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid, (info[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }.max { $0.width * $0.height < $1.width * $1.height }
    }

    package static func windowMode(pid: pid_t) -> MoonlightWindowMode {
        let primary = NSScreen.screens.first?.frame.height ?? 0
        let screens = NSScreen.screens.map { CGRect(x: $0.frame.minX, y: primary - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
        return MoonlightWindowMode.of(window: windowFrame(pid: pid), screens: screens)
    }

    /// «Захват системных сочетаний» в настройках Moonlight (`capturesyskeys`, только этот ключ). nil — не задан.
    package static func capturesSystemKeys() -> Bool? {
        (CFPreferencesCopyAppValue("capturesyskeys" as CFString, MoonlightKeys.bundleID as CFString) as? NSNumber)?.boolValue
    }

    /// Событие клавиатуры с пометкой Mac Utils (свой tap его пропускает).
    package static func event(_ stroke: KeyStroke, source: CGEventSource?) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(truncatingIfNeeded: stroke.keyCode),
                                  keyDown: stroke.kind != .up) else { return nil }
        if stroke.kind == .flags { event.type = .flagsChanged }
        event.flags = CGEventFlags(rawValue: stroke.flags)
        event.setIntegerValueField(.eventSourceUserData, value: MoonlightKeys.marker)
        return event
    }

    package static func post(_ strokes: [KeyStroke], route: MoonlightPostRoute, pid: pid_t?) {
        let source = CGEventSource(stateID: .privateState)
        for stroke in strokes {
            guard let event = event(stroke, source: source) else { continue }
            switch route {
            case .pid:
                if let pid { event.postToPid(pid) }
            case .hid:
                event.post(tap: .cghidEventTap)
            case .session:
                event.post(tap: .cgSessionEventTap)
            }
        }
    }
}

/// Перехват клавиш на выбранном уровне: решение — `MoonlightKeysMachine`, здесь только применение.
@MainActor
package final class MoonlightKeysTap {
    package enum Level: String, Sendable, CaseIterable { case session, hid }

    package let level: Level
    package var route: MoonlightPostRoute
    package var machine: MoonlightKeysMachine
    /// Каждое событие при Moonlight впереди: что пришло и что сделали (для прототипа).
    package var onEvent: ((KeyStroke, MoonlightKeyAction) -> Void)?
    /// Текущие горячие клавиши Mac Utils (из настроек приложения) — читаются при каждом нажатии с Moonlight впереди.
    package var reservedKeys: () -> [MoonlightReservedKey] = { [] }
    /// Своя горячая клавиша поймана tap (`ReservedHandling.capture`) — выполнить действие.
    package var onHotKey: ((UInt32) -> Void)?
    private var tap: EventTap?

    package init(level: Level, route: MoonlightPostRoute = .pid, machine: MoonlightKeysMachine = MoonlightKeysMachine()) {
        self.level = level
        self.route = route
        self.machine = machine
    }

    @discardableResult
    package func start() -> Bool {
        let tap = tap ?? EventTap(types: [.keyDown, .keyUp, .flagsChanged], location: level == .hid ? .cghidEventTap : .cgSessionEventTap) {
            [weak self] type, event in self?.handle(type: type, event: event) ?? true
        }
        tap.onDisabled = { [weak self] in self?.machine.reset() }
        self.tap = tap
        return tap.start()
    }

    package func stop() {
        tap?.stop()
        tap = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        let kind: KeyStroke.Kind
        switch type {
        case .keyDown: kind = .down
        case .keyUp: kind = .up
        case .flagsChanged: kind = .flags
        default: return true
        }
        let stroke = KeyStroke(kind, event.getIntegerValueField(.keyboardEventKeycode), event.flags.rawValue)
        let synthetic = event.getIntegerValueField(.eventSourceUserData) == MoonlightKeys.marker
        let front = MoonlightSystem.front
        if front != nil, kind == .down { machine.reserved = reservedKeys() }
        let action = machine.process(stroke, front: front != nil, synthetic: synthetic)
        if front != nil, !synthetic { onEvent?(stroke, action) }
        switch action {
        case .pass:
            return true
        case let .modify(out):
            if out.keyCode != stroke.keyCode { event.setIntegerValueField(.keyboardEventKeycode, value: out.keyCode) }
            event.flags = CGEventFlags(rawValue: out.flags)
            return true
        case let .replace(strokes):
            MoonlightSystem.post(strokes, route: route, pid: front?.processIdentifier)
            return false
        case let .hotKey(id):
            onHotKey?(id)
            return false
        }
    }
}
