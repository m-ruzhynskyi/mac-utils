import AppKit
import MUCore
import MUDesign
import MUScreenShare
import SwiftUI

/// Подсказка у окна сеанса (макет `.audit/dock-1222/mockup/admin-offer.html`).
struct AdminOfferCard: View {
    let phase: AdminOffer.Phase
    var onType: () -> Void = {}
    var onClose: () -> Void = {}
    var onUnfold: () -> Void = {}

    var body: some View {
        switch phase {
        case .hidden: EmptyView()
        case .pill:
            Button(action: onUnfold) {
                Image(systemName: "key.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.dsAccText)
                    .frame(width: 40, height: 40)
                    .background(Color.dsPanel, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).strokeBorder(Color.dsLine, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Ввести пароль админа"))
            .padding(4)
        case .offer(let content), .result(let content): card(content)
        }
    }

    private func card(_ c: AdminOfferContent) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.floating, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: c.warning ? DS.Tone.warning.symbol : "key.fill").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(c.warning ? DS.Tone.warning.line : Color.dsAccText)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).font(DS.Font.manrope(14, .bold, relativeTo: .body)).foregroundStyle(.dsText)
                    Text(c.detail).font(DS.Font.rowSub).foregroundStyle(.dsMute)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.dsMute)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Закрыть"))
            }
            if c.canType {
                HStack(spacing: DS.Space.s) {
                    Button(c.button ?? L("Ввести пароль"), action: onType).buttonStyle(.graphite(.primary, size: .compact))
                    if let hint = c.hint {
                        Text(hint).font(DS.Font.rowSub).foregroundStyle(.dsMute).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 348, alignment: .leading)
        .background(Color.dsPanel, in: shape)
        .overlay(shape.strokeBorder(c.warning ? DS.Tone.warning.line : Color.dsAccLine, lineWidth: 1.5))
        .padding(4)
    }
}

/// Окно подсказки: не забирает фокус (пароль должен уйти в сеанс) и не попадает к зрителям — `sharingType = .none`,
/// а из своей трансляции исключено по номеру (`ScreenShare.hiddenWindowNumbers`).
@MainActor
final class AdminOfferPanel {
    static let shared = AdminOfferPanel()

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private var panel: Panel?
    /// Трансляция уже знает, что это окно зрителям не показывают.
    private var isHiddenFromViewers = false
    private var shown: (phase: AdminOffer.Phase, frame: CGRect?) = (.hidden, nil)
    private var drawn: AdminOffer.Phase = .hidden

    var windowNumbers: Set<Int> { Set([panel?.windowNumber].compactMap { $0 }.filter { $0 > 0 }) }
    var sharingType: NSWindow.SharingType? { panel?.sharingType }

    func prepare() {
        guard panel == nil else { return }
        let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 356, height: 100), styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        panel.sharingType = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.panel = panel
        guard ScreenShare.shared.isLive else { return isHiddenFromViewers = true }
        ScreenShare.shared.hideFromViewers { [weak self] _ in
            self?.isHiddenFromViewers = true
            self?.update()
        }
    }

    /// `frame` — окно сеанса в координатах Accessibility.
    func show(_ phase: AdminOffer.Phase, near frame: CGRect?) {
        shown = (phase, frame ?? shown.frame)
        update()
    }

    private func update() {
        guard let panel else { return }
        guard shown.phase != .hidden, isHiddenFromViewers else {
            drawn = .hidden
            return panel.orderOut(nil)
        }
        let isNew = drawn != shown.phase
        if isNew {
            drawn = shown.phase
            panel.contentView = FirstMouseHostingView(rootView: AdminOfferCard(
                phase: shown.phase, onType: { AdminOffer.shared.accept() }, onClose: { AdminOffer.shared.dismiss() },
                onUnfold: { AdminOffer.shared.unfold() }))
        }
        guard let size = panel.contentView?.fittingSize else { return }
        let window = shown.frame.map(Self.cocoa)
        let screen = window.flatMap { w in NSScreen.screens.max { Self.area($0.frame, w) < Self.area($1.frame, w) } } ?? NSScreen.main
        guard let screen else { return }
        let rect = NSRect(origin: Self.origin(window: window ?? screen.visibleFrame, size: size, visible: screen.visibleFrame), size: size)
        if panel.frame != rect { panel.setFrame(rect, display: true) }
        guard isNew else { return }
        panel.orderFrontRegardlessOnScreen()
        if case .offer(let c) = shown.phase {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: "\(c.title). \(c.detail)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    /// Под правым нижним углом окна; не помещается — внутри него, в том же углу. Всегда целиком на экране.
    static func origin(window: NSRect, size: NSSize, visible: NSRect) -> NSPoint {
        let below = window.minY - size.height - 8
        let y = below >= visible.minY ? below : window.minY + 16
        let x = window.maxX - size.width - (below >= visible.minY ? 0 : 16)
        return NSPoint(x: min(max(x, visible.minX), visible.maxX - size.width), y: min(max(y, visible.minY), visible.maxY - size.height))
    }

    private static func area(_ a: NSRect, _ b: NSRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }

    private static func cocoa(_ rect: CGRect) -> NSRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }
}
