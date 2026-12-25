import AppKit
import MUCore

/// Клик по значку убирает окно без анимации macOS.
package enum DockPutAway {
    /// Спрятать программу целиком (как ⌘H: мгновенно и надёжно — прячет и помнит сама macOS), если её другие окна не на
    /// других экранах: там они исчезли бы вместе с этим. Иначе окно сворачивается обычным путём, с анимацией.
    /// Закрытых функций для чужого окна не берём: после сбоя Mac Utils оно могло бы остаться невидимым.
    package static func hidesApp(_ id: CGWindowID, pid: pid_t, windows: [DockWindow], displays: [DockDisplay]) -> Bool {
        guard let target = windows.first(where: { $0.id == id }), let home = DockComposer.display(of: target.frame, in: displays) else { return false }
        return windows.allSatisfy { $0.pid != pid || $0.id == id || $0.isAway || DockComposer.display(of: $0.frame, in: displays) == home }
    }
}

/// Пока окно уходит или возвращается, список macOS врёт: окно пропадает из него раньше, чем Accessibility назовёт его
/// свёрнутым, а в анимации бывает и на чужом экране. На это время панель верит нам — значок стоит на месте.
package struct DockHold: Equatable {
    package enum Kind: Equatable, Sendable { case hiding, minimizing, returning }
    package let kind: Kind
    package let windows: [DockWindow]
    package let since: TimeInterval
    package static let limit: TimeInterval = 3

    package init(_ kind: Kind, windows: [DockWindow], since: TimeInterval) {
        self.kind = kind
        self.windows = windows.map { DockWindow(id: $0.id, pid: $0.pid, frame: $0.frame, isAway: true) }
        self.since = since
    }

    /// Состав с поправкой; nil — поправка больше не нужна, список снова верный.
    package func apply(to list: [DockWindow], now: TimeInterval) -> [DockWindow]? {
        guard now - since < Self.limit else { return nil }
        let real = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let isSettled = windows.allSatisfy { held in
            guard let window = real[held.id] else { return false }
            return kind == .returning ? !window.isAway && Self.same(window.frame, held.frame) : window.isAway
        }
        if isSettled { return nil }
        let ids = Set(windows.map(\.id))
        // Вернувшиеся на место показываем настоящими, остальные — как были.
        let back = kind == .returning ? list.filter { window in windows.contains { $0.id == window.id && !window.isAway && Self.same($0.frame, window.frame) } } : []
        let backIDs = Set(back.map(\.id))
        return back + list.filter { !ids.contains($0.id) } + windows.filter { !backIDs.contains($0.id) }
    }

    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }
}

/// Своё окно сворачиваем прозрачным: анимация macOS идёт, но её не видно. Прозрачность возвращается по окончании, а не
/// пришло уведомление — по времени.
@MainActor
package enum DockOwnMinimizer {
    package static let fallback: TimeInterval = 1.5
    private static var clear: [ObjectIdentifier: (alpha: CGFloat, token: NSObjectProtocol)] = [:]

    package static func canMinimize(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.miniaturizable) && !window.styleMask.contains(.fullScreen) && window.attachedSheet == nil
    }

    package static func minimize(_ window: NSWindow) {
        guard canMinimize(window), !window.isMiniaturized else { return }
        run(window, until: NSWindow.didMiniaturizeNotification) { window.miniaturize(nil) }
    }

    package static func restore(_ window: NSWindow) {
        run(window, until: NSWindow.didDeminiaturizeNotification) { window.deminiaturize(nil) }
    }

    package static func run(_ window: NSWindow, until name: Notification.Name, _ action: () -> Void) {
        let key = ObjectIdentifier(window)
        // Ещё не закончили прошлый раз: прозрачность — та, что была до него.
        let alpha = clear[key]?.alpha ?? window.alphaValue
        if let old = clear[key] { NotificationCenter.default.removeObserver(old.token) }
        let token = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { if let window { finish(window) } }
        }
        clear[key] = (alpha, token)
        window.alphaValue = 0
        action()
        let marker = ObjectIdentifier(token)
        // Окно держим до конца: ключ — его адрес.
        DispatchQueue.main.asyncAfter(deadline: .now() + fallback) {
            if let now = clear[key], ObjectIdentifier(now.token) == marker { finish(window) }
        }
    }

    private static func finish(_ window: NSWindow) {
        guard let saved = clear.removeValue(forKey: ObjectIdentifier(window)) else { return }
        NotificationCenter.default.removeObserver(saved.token)
        window.alphaValue = saved.alpha
    }
}
