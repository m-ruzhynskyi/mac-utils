import AppKit
import SwiftUI

extension View {
    /// Вид на экране: он в окне, окно показано и не закрыто другими окнами целиком. `changed` зовётся только при смене
    /// (true — показан, false — скрыт), поэтому пары «показан/скрыт» всегда сходятся и модели могут считать зрителей.
    /// В отличие от onAppear/onDisappear ловит и закрытие окна (окно настроек не освобождается при закрытии, и
    /// onDisappear не приходит), сворачивание, закрытие поповера и окно, целиком закрытое другим.
    package func onScreen(_ changed: @escaping @MainActor (Bool) -> Void) -> some View {
        background(OnScreenProbe(changed: changed))
    }

    /// Окно этого вида перестало быть активным: щёлкнули в другое окно или программу. Само окно при этом может остаться на виду,
    /// поэтому `onScreen` такого не ловит.
    package func onWindowResignKey(_ action: @escaping @MainActor () -> Void) -> some View {
        background(ResignKeyProbe(action: action))
    }
}

private struct OnScreenProbe: NSViewRepresentable {
    package let changed: @MainActor (Bool) -> Void

    package func makeNSView(context: Context) -> OnScreenView {
        let view = OnScreenView()
        view.changed = changed
        return view
    }

    package func updateNSView(_ view: OnScreenView, context: Context) {
        view.changed = changed
    }

    package static func dismantleNSView(_ view: OnScreenView, coordinator: ()) {
        view.detach()
    }
}

private struct ResignKeyProbe: NSViewRepresentable {
    let action: @MainActor () -> Void

    func makeNSView(context: Context) -> ResignKeyView {
        let view = ResignKeyView()
        view.action = action
        return view
    }

    func updateNSView(_ view: ResignKeyView, context: Context) {
        view.action = action
    }
}

private final class ResignKeyView: NSView {
    var action: (@MainActor () -> Void)?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let center = NotificationCenter.default
        if let window { center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window) }
        if let newWindow {
            center.addObserver(self, selector: #selector(resigned), name: NSWindow.didResignKeyNotification, object: newWindow)
        }
    }

    @objc private func resigned() { action?() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

package final class OnScreenView: NSView {
    package var changed: (@MainActor (Bool) -> Void)?
    private var shown = false
    private var observers: [NSObjectProtocol] = []

    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        if let window {
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
                         NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    MainActor.assumeIsolated { self?.report(closing: note.name == NSWindow.willCloseNotification) }
                })
            }
        }
        report()
    }

    /// Вид убран из окна насовсем: сообщаем «скрыт», если ещё не сообщили.
    package func detach() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        set(false)
    }

    private func report(closing: Bool = false) {
        guard let window, !closing else { return set(false) }
        set(window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible))
    }

    private func set(_ now: Bool) {
        guard now != shown else { return }
        shown = now
        changed?(now)
    }

    package override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
