import AppKit
import MUCore

/// Кто получает мышь с панелей декораций (контроллер). Точки — глобальные (`NSEvent.mouseLocation`, y вверх).
@MainActor
package protocol WinterHitDelegate: AnyObject {
    func hitBegan(panel: WinterHitPanel, at point: NSPoint, clickCount: Int)
    func hitDragged(panel: WinterHitPanel, to point: NSPoint)
    func hitEnded(panel: WinterHitPanel)
}

/// Маленькая панель ровно под декорацией (или полоса над сугробом, пока зажат ⌥): ловит мышь только там.
/// Остальной экран остаётся прозрачным для кликов — сбой не оставит экран «непрокликиваемым» (ТЗ 4.1).
package final class WinterHitPanel: NSPanel {
    /// Номер декорации; `altStripID` — полоса ⌥-клика.
    package static let altStripID = -1
    package let decorID: Int
    package weak var hitDelegate: WinterHitDelegate?

    package init(decorID: Int, frame: NSRect, showInCapture: Bool) {
        self.decorID = decorID
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        // Почти прозрачный фон: у полностью прозрачных пикселей macOS отдаёт клик окну под ними.
        backgroundColor = NSColor(white: 0, alpha: 0.004)
        hasShadow = false
        ignoresMouseEvents = false
        level = WinterOverlayPanel.level
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        isMovable = false
        isExcludedFromWindowsMenu = true
        becomesKeyOnlyIfNeeded = true
        setCapture(visible: showInCapture)
        contentView = HitView(frame: NSRect(origin: .zero, size: frame.size))
    }

    package func setCapture(visible: Bool) {
        sharingType = visible ? .readOnly : .none
        title = visible ? RecordingWindow.title : "Mac Utils Winter"
    }

    package var isCaptureVisible: Bool { sharingType != .none }

    override package var canBecomeKey: Bool { false }
    override package var canBecomeMain: Bool { false }

    /// Вид панели: берёт первый клик, не активируя приложение; курсор — «рука».
    private final class HitView: NSView {
        private var panel: WinterHitPanel? { window as? WinterHitPanel }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) {
            guard let p = panel else { return }
            p.hitDelegate?.hitBegan(panel: p, at: NSEvent.mouseLocation, clickCount: event.clickCount)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let p = panel else { return }
            p.hitDelegate?.hitDragged(panel: p, to: NSEvent.mouseLocation)
        }
        override func mouseUp(with event: NSEvent) {
            guard let p = panel else { return }
            p.hitDelegate?.hitEnded(panel: p)
        }
    }
}
