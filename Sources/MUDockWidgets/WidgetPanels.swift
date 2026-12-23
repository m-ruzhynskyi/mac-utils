import AppKit
import MUCore
import MUDesign
import MUDock
import SwiftUI

/// Карточка у панели: крупная картинка или список тяжёлых программ. Фокус не берёт. Одно окно на всё время: его номер
/// не меняется, и из трансляции его убирают один раз.
@MainActor
final class WidgetCard {
    struct Target: Equatable {
        let display: CGDirectDisplayID
        let element: WidgetLayout.Element
        /// Открыта кликом: не уходит за курсором, закрывает клик мимо.
        let isSticky: Bool
        /// Размер картинки, в точках.
        let picture: CGSize
    }

    private(set) var target: Target?
    private let panel = DockPickerPanel()
    private var wasOrdered = false
    private var monitor: Any?

    var windowNumber: Int { panel.windowNumber }
    var frame: CGRect { target == nil ? .zero : panel.frame }

    static func picture(aspect: CGFloat, most: CGSize) -> CGSize {
        let width = min(most.width, most.height * aspect)
        return CGSize(width: max(1, width.rounded()), height: max(1, (width / aspect).rounded()))
    }

    func open(_ target: Target, content: AnyView, anchor: CGPoint, strip: DockWidgetStrip, veil: DockVeil, dismiss: @escaping @MainActor () -> Void) {
        close()
        self.target = target
        let host = FirstMouseHostingView(rootView: content)
        panel.contentView = host
        let size = host.fittingSize
        panel.setFrame(CGRect(origin: DockPickerLayout.origin(size: size, anchor: anchor, placement: strip.placement, visible: strip.visible), size: size), display: true)
        panel.invalidateShadow()
        let isNew = !wasOrdered
        wasOrdered = true
        veil.reveal(panel, isNew: isNew) { panel.orderFrontRegardlessOnScreen("Dock: карточка виджета") }
        guard target.isSticky, !AppEnvironment.isRunningTests else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { _ in
            MainActor.assumeIsolated { dismiss() }
        }
    }

    /// Курсор над карточкой или на пути к ней от панели.
    func holds(_ cursor: CGPoint, panel dock: CGRect) -> Bool {
        let slack = DockPickerLayout.gap
        guard !panel.frame.insetBy(dx: -slack, dy: -slack).contains(cursor) else { return true }
        // По панели — только напротив карточки: над программами она не нужна.
        let around = panel.frame.insetBy(dx: -slack, dy: -slack)
        return dock.insetBy(dx: -slack, dy: -slack).contains(cursor) && (around.minX...around.maxX ~= cursor.x || around.minY...around.maxY ~= cursor.y)
    }

    func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        target = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }
}

/// Вытащенная плитка (W8): маленькое окно поверх всех, двигается за любое место, размер — за край.
@MainActor
final class MiniWindowPopout {
    static let bar: CGFloat = 40
    private let panel: NSPanel

    init(tile: MiniWindowTile, aspect: CGFloat, center: CGPoint, open: @escaping () -> Void, back: @escaping () -> Void) {
        let picture = WidgetCard.picture(aspect: aspect, most: CGSize(width: 360, height: 260))
        let size = CGSize(width: max(picture.width, 240), height: picture.height + Self.bar)
        panel = PopoutPanel(contentRect: CGRect(x: center.x - size.width / 2, y: center.y, width: size.width, height: size.height),
                            styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.minSize = CGSize(width: 200, height: 120)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = FirstMouseHostingView(rootView: MiniWindowPopoutView(tile: tile, open: open, back: back))
        if let area = (NSScreen.screens.first { $0.frame.contains(center) } ?? .main)?.visibleFrame {
            panel.setFrameOrigin(CGPoint(x: min(max(panel.frame.minX, area.minX), area.maxX - size.width), y: min(max(panel.frame.minY, area.minY), area.maxY - size.height)))
        }
    }

    var windowNumber: Int { panel.windowNumber }
    var pictureSize: CGSize { CGSize(width: panel.frame.width, height: max(1, panel.frame.height - Self.bar)) }
    func show(_ veil: DockVeil) { veil.reveal(panel, isNew: true) { panel.orderFrontRegardlessOnScreen("Dock: вытащенное мини-окно") } }
    func close() { panel.orderOut(nil); panel.contentView = nil }

    private final class PopoutPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}

struct MiniWindowPopoutView: View {
    @ObservedObject var tile: MiniWindowTile
    let open: () -> Void
    let back: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous)
        VStack(spacing: 0) {
            ZStack {
                Color.dsBg
                MiniWindowPictureView(picture: tile.picture)
                if let status = MiniWindowText.status(tile.status) {
                    Text(status).font(DS.Font.rowSub).foregroundStyle(.dsText).multilineTextAlignment(.center)
                        .padding(.horizontal, DS.Space.s).padding(.vertical, DS.Space.xs).background(Color.dsPanel, in: Capsule()).padding(DS.Space.s)
                }
            }
            HStack(spacing: DS.Space.s) {
                Button(action: open) {
                    HStack(spacing: DS.Space.xs) {
                        if tile.hasDot { Circle().fill(Color.dsRec).frame(width: 8, height: 8) }
                        Text(tile.config.name).font(DS.Font.rowSub).foregroundStyle(.dsText).lineLimit(1).truncationMode(.middle)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Перейти к окну: %@", tile.config.name))
                Spacer(minLength: 0)
                Button(L("Вернуть в Dock"), action: back).buttonStyle(.graphite(.secondary, size: .compact)).fixedSize()
            }
            .padding(.horizontal, DS.Space.s)
            .frame(height: MiniWindowPopout.bar)
        }
        .background(Color.dsPanel)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.dsLine, lineWidth: 1))
    }
}
