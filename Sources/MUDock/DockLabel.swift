import AppKit
import MUCore
import MUDesign
import SwiftUI

/// Какое место панели под курсором: подсвечивается без перестройки всей панели.
@MainActor
package final class DockPointed: ObservableObject {
    @Published package private(set) var slot: DockSlot?
    package init() {}
    package func set(_ slot: DockSlot?) { if slot != self.slot { self.slot = slot } }
}

/// Отклик значка под курсором: подложка и небольшое увеличение; с «Уменьшить движение» — только подложка.
struct DockPointedStyle: ViewModifier {
    @ObservedObject var pointed: DockPointed
    let slot: DockSlot
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let scale: CGFloat = 1.12

    func body(content: Content) -> some View {
        let isOn = pointed.slot == slot
        content
            .scaleEffect(isOn && !reduceMotion ? Self.scale : 1, anchor: .center)
            .background(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).fill(Color.dsText.opacity(isOn ? 0.14 : 0)).padding(-4))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isOn)
    }
}

/// Движения мыши над панелью: окно фокуса не берёт, поэтому область слежения — «всегда».
final class DockPointerView: NSView {
    var changed: () -> Void = {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { changed() }
    override func mouseMoved(with event: NSEvent) { changed() }
    override func mouseExited(with event: NSEvent) { changed() }
}

/// Окошко без мыши рядом с панелью. Первый показ во время трансляции — прозрачным, пока его не уберут из картинки.
@MainActor
final class DockFloat {
    let panel = DockPickerPanel()
    private var wasOrdered = false
    var veil = DockVeil()
    var windowNumber: Int { panel.windowNumber }
    var alpha: CGFloat { panel.alphaValue }

    init() { panel.ignoresMouseEvents = true }

    func show(_ frame: CGRect) {
        let isResized = frame.size != panel.frame.size
        panel.setFrame(frame, display: true)
        if isResized || !panel.isVisible { panel.invalidateShadow() }
        let isNew = !wasOrdered
        wasOrdered = true
        if isNew, veil.isLive() { panel.alphaValue = 0 }
        panel.orderFrontRegardlessOnScreen("Dock: подпись или значок под курсором")
        if isNew, panel.alphaValue == 0 { veil.hideFromViewers { [weak panel] in panel?.alphaValue = 1 } }
    }
}

/// Название программы над значком. Своё окно, а не подсказка системы: появляется сразу, и из трансляции его можно убрать.
@MainActor
final class DockLabel {
    private let float = DockFloat()
    private(set) var text: String?
    private var anchor: CGPoint?
    var veil: DockVeil { get { float.veil } set { float.veil = newValue } }
    var windowNumber: Int { float.windowNumber }
    var alpha: CGFloat { float.alpha }

    func show(_ text: String, anchor: CGPoint, placement: DockPlacement, visible: CGRect) {
        guard text != self.text || anchor != self.anchor else { return }
        if text != self.text { float.panel.contentView = NSHostingView(rootView: DockLabelView(text: text)) }
        self.text = text
        self.anchor = anchor
        let size = float.panel.contentView?.fittingSize ?? .zero
        float.show(CGRect(origin: DockPickerLayout.origin(size: size, anchor: anchor, placement: placement, visible: visible), size: size))
    }

    func hide() {
        guard text != nil else { return }
        text = nil
        anchor = nil
        float.panel.orderOut(nil)
    }
}

struct DockLabelView: View {
    let text: String

    var body: some View {
        Text(text).font(DS.Font.rowSub).foregroundStyle(.dsText).lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: 320).fixedSize()
            .padding(.horizontal, DS.Space.s).padding(.vertical, DS.Space.xs)
            .background(Color.dsPanel, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.dsLine, lineWidth: 1))
            // Название читает сам значок.
            .accessibilityHidden(true)
    }
}
