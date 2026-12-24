import AppKit
import MUCore

/// Рамка поверх окна: человек обводит мышью то, за чем следить. Esc, клик мимо или другая программа — отмена.
@MainActor
final class WatchAreaPicker {
    private var panel: Panel?
    private var done: (@MainActor (CGRect?) -> Void)?

    var windowNumber: Int { panel?.windowNumber ?? 0 }
    var isOpen: Bool { panel != nil }

    /// `frame` — рамка окна (координаты Cocoa). Ответ — доли окна, начало вверху слева; nil — отменили.
    func open(over frame: CGRect, veil: DockVeil, noteWindows: @MainActor () -> Void, done: @escaping @MainActor (CGRect?) -> Void) {
        finish(nil)
        let panel = Panel(frame), view = WatchAreaView(frame: CGRect(origin: .zero, size: frame.size))
        view.onPick = { [weak self] in self?.finish($0) }
        panel.onCancel = { [weak self] in self?.finish(nil) }
        panel.contentView = view
        (self.panel, self.done) = (panel, done)
        // Сначала номер окна — трансляции, потом показ: зрители рамку не видят.
        noteWindows()
        veil.reveal(panel, isNew: true) { [weak panel, weak view] in
            guard let panel, ScreenOutput.mayShow("Dock: выбор области") else { return }
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
        }
    }

    func finish(_ area: CGRect?) {
        guard let done else { return }
        self.done = nil
        panel?.onCancel = {}
        panel?.close()
        panel = nil
        done(area)
    }

    private final class Panel: NSPanel {
        var onCancel: @MainActor () -> Void = {}

        init(_ frame: CGRect) {
            super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            isReleasedWhenClosed = false
            hidesOnDeactivate = false
            animationBehavior = .none
            level = .popUpMenu
            collectionBehavior = [.moveToActiveSpace, .ignoresCycle, .fullScreenAuxiliary]
        }

        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel() }
        override func resignKey() { super.resignKey(); onCancel() }
    }
}

final class WatchAreaView: NSView {
    var onPick: @MainActor (CGRect) -> Void = { _ in }
    private var start: CGPoint?
    private var end = CGPoint.zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    // Прочие клавиши — без звука.
    override func doCommand(by selector: Selector) { if selector == #selector(cancelOperation(_:)) { window?.cancelOperation(nil) } }
    override func insertText(_ insertString: Any) {}

    override func mouseDown(with event: NSEvent) { press(convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) { drag(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) { release(convert(event.locationInWindow, from: nil)) }

    func press(_ point: CGPoint) { (start, end) = (point, point); needsDisplay = true }
    func drag(_ point: CGPoint) { end = point; needsDisplay = true }
    /// Просто клик — рамки ещё нет: ждём дальше.
    func release(_ point: CGPoint) {
        guard let from = start else { return }
        start = nil
        needsDisplay = true
        if let area = MiniWindowCrop.area(from: from, to: point, in: bounds.size) { onPick(area) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.4).setFill()
        bounds.fill()
        NSColor.controlAccentColor.setStroke()
        if let start {
            let area = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y)).intersection(bounds)
            guard !area.isNull else { return }
            // Почти прозрачно: сквозь совсем пустое место мышь попала бы в окно под нами.
            NSColor.black.withAlphaComponent(0.01).setFill()
            area.fill(using: .copy)
            let line = NSBezierPath(rect: area.insetBy(dx: 1, dy: 1))
            line.lineWidth = 2
            line.stroke()
        } else {
            let line = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
            line.lineWidth = 3
            line.stroke()
            hint()
        }
    }

    private func hint() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let text = NSAttributedString(string: L("Обведите мышью, за чем следить. Esc — отмена"),
                                      attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white, .paragraphStyle: style])
        let most = CGSize(width: max(60, bounds.width - 64), height: bounds.height)
        let size = text.boundingRect(with: most, options: .usesLineFragmentOrigin).integral.size
        let box = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box.insetBy(dx: -14, dy: -9), xRadius: 10, yRadius: 10).fill()
        text.draw(with: box, options: .usesLineFragmentOrigin)
    }
}
