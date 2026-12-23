import AppKit
import MUCore
import MUDesign
import ScreenCaptureKit
import SwiftUI

/// Карточка выбора — одно окно.
package struct DockCard: Equatable, Identifiable {
    package let id: CGWindowID
    package let title: String
    package let isAway: Bool
    package let isActive: Bool

    package init(id: CGWindowID, title: String, isAway: Bool = false, isActive: Bool = false) {
        self.id = id; self.title = title; self.isAway = isAway; self.isActive = isActive
    }

    /// Пока выбор открыт, карточки не прыгают: прежние стоят на месте, закрытые окна уходят, новые — в конец.
    package static func merge(_ old: [DockCard], _ new: [DockCard]) -> [DockCard] {
        let fresh = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = old.compactMap { fresh[$0.id] }
        return kept + new.filter { card in !kept.contains { $0.id == card.id } }
    }
}

/// Размеры выбора: до пяти крупных карточек в ряд, больше — мельче и рядами, дальше прокрутка.
package struct DockPickerLayout: Equatable {
    package let card: CGSize
    package let columns: Int
    package let rows: Int
    package let visibleRows: Int
    /// Картинка — вся карточка без строки заголовка.
    package static let caption: CGFloat = 28
    package static let spacing: CGFloat = 8
    package static let padding: CGFloat = 10
    package static let maxRows = 3
    /// Просвет между панелью и выбором.
    package static let gap: CGFloat = 8

    /// `isColumn` — панель сбоку: до трёх карточек столбиком.
    package init(count: Int, width: CGFloat, isColumn: Bool = false) {
        let large = CGSize(width: 180, height: 132), small = CGSize(width: 132, height: 104)
        func fits(_ size: CGSize) -> Int { max(1, Int((width - 2 * Self.padding + Self.spacing) / (size.width + Self.spacing))) }
        let count = max(1, count)
        if isColumn, count <= Self.maxRows {
            card = large; columns = 1
        } else if count <= min(5, fits(large)) {
            card = large; columns = count
        } else {
            card = small; columns = min(count, 6, fits(small))
        }
        rows = (count + columns - 1) / columns
        visibleRows = min(rows, Self.maxRows)
    }

    package var gridSize: CGSize {
        CGSize(width: CGFloat(columns) * (card.width + Self.spacing) - Self.spacing,
               height: CGFloat(visibleRows) * (card.height + Self.spacing) - Self.spacing)
    }

    /// У иконки со стороны экрана, но в его пределах. `anchor` — точка на краю панели против середины иконки.
    package static func origin(size: CGSize, anchor: CGPoint, placement: DockPlacement, visible: CGRect) -> CGPoint {
        func inside(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { min(max(value, low + gap), max(low + gap, high - gap)).rounded() }
        let y = inside(anchor.y - size.height / 2, visible.minY, visible.maxY - size.height)
        switch placement {
        case .left: return CGPoint(x: anchor.x + gap, y: y)
        case .right: return CGPoint(x: anchor.x - gap - size.width, y: y)
        case .bottom, .none: return CGPoint(x: inside(anchor.x - size.width / 2, visible.minX, visible.maxX - size.width), y: anchor.y + gap)
        }
    }
}

@MainActor
package final class DockPickerModel: ObservableObject {
    package let appName: String
    package let icon: NSImage
    @Published package var cards: [DockCard]
    @Published package var images: [CGWindowID: NSImage] = [:]
    /// Есть «Запись экрана»: карточки с картинками, иначе список заголовков.
    @Published package var showsImages: Bool

    package init(appName: String, icon: NSImage, cards: [DockCard], showsImages: Bool) {
        self.appName = appName; self.icon = icon; self.cards = cards; self.showsImages = showsImages
    }
}

/// Выбор окна одной программы на одном экране. Фокус не забирает (A6).
@MainActor
final class DockPicker {
    struct Target: Equatable { let display: CGDirectDisplayID; let pid: pid_t }

    private(set) var target: Target?
    /// Открыт наведением: уходит вслед за курсором.
    private(set) var isHover = false
    private var model: DockPickerModel?
    /// Одно окно на всё время: его номер не меняется, и из трансляции его убирают один раз.
    private let panel = DockPickerPanel()
    private var wasOrdered = false
    var veil = DockVeil()
    private var monitors: [Any] = []
    private var capture: Task<Void, Never>?
    private var place: (anchor: CGPoint, placement: DockPlacement, visible: CGRect) = (.zero, .bottom, .zero)
    private var choose: (CGWindowID) -> Void = { _ in }

    func open(_ target: Target, model: DockPickerModel, anchor: CGPoint, placement: DockPlacement, visible: CGRect, isHover: Bool,
              choose: @escaping (CGWindowID) -> Void) {
        close()
        self.target = target
        self.isHover = isHover
        self.model = model
        self.choose = choose
        place = (anchor, placement, visible)
        layout()
        let isNew = !wasOrdered
        wasOrdered = true
        if isNew, veil.isLive() { panel.alphaValue = 0 }
        panel.orderFrontRegardlessOnScreen("Dock: выбор окна")
        if panel.alphaValue == 0, isNew { veil.hideFromViewers { [weak panel] in panel?.alphaValue = 1 } }
        // Клик мимо: в чужом окне и в своём (редактор, настройки). Панель Dock закрывает выбор сама.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors = [NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in MainActor.assumeIsolated { self?.close() } },
                    NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                        nonisolated(unsafe) let window = event.window
                        MainActor.assumeIsolated { if Self.isOutside(window) { self?.close() } }
                        return event
                    }].compactMap { $0 }
        captureImages()
    }

    static func isOutside(_ window: NSWindow?) -> Bool { !(window is DockPickerPanel || window is DockPanel) }

    /// Клик по иконке с уже открытым превью: теперь оно не уходит за курсором.
    func keep() { isHover = false }

    var windowNumber: Int { panel.windowNumber }
    var alpha: CGFloat { panel.alphaValue }

    /// Курсор над превью или на пути к нему от панели `dock`.
    func holds(_ cursor: CGPoint, dock: CGRect) -> Bool {
        guard target != nil else { return false }
        let slack = DockPickerLayout.gap
        return panel.frame.insetBy(dx: -slack, dy: -slack).contains(cursor) || dock.insetBy(dx: -slack, dy: -slack).contains(cursor)
    }

    /// Новый состав окон; ни одного не осталось — выбор закрывается.
    func update(_ cards: [DockCard]) {
        guard let model else { return }
        let merged = DockCard.merge(model.cards, cards)
        guard !merged.isEmpty else { return close() }
        guard merged != model.cards else { return }
        let added = Set(merged.map(\.id)) != Set(model.cards.map(\.id))
        model.cards = merged
        if added {
            layout()
            captureImages()
        }
    }

    func close() {
        capture?.cancel()
        capture = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        panel.orderOut(nil)
        panel.contentView = nil
        // Картинки не переживают выбор (A10).
        model?.images = [:]
        model = nil
        target = nil
        isHover = false
        choose = { _ in }
    }

    private func layout() {
        guard let model else { return }
        let view = DockPickerView(model: model, layout: DockPickerLayout(count: model.cards.count, width: place.visible.width, isColumn: place.placement.isVertical),
                                  hidesTips: veil.isLive(),
                                  choose: { [weak self] in self?.choose($0) },
                                  allowImages: { [weak self] in
                                      self?.close()
                                      Permissions.requestScreenRecording()
                                  })
        let host = FirstMouseHostingView(rootView: view)
        panel.contentView = host
        let size = host.fittingSize
        panel.setFrame(CGRect(origin: DockPickerLayout.origin(size: size, anchor: place.anchor, placement: place.placement, visible: place.visible),
                              size: size), display: true)
        panel.invalidateShadow()
    }

    /// Разовые снимки только показанных окон. Под тестами ничего не снимаем.
    private func captureImages() {
        guard let model, model.showsImages, !AppEnvironment.isRunningTests else { return }
        capture?.cancel()
        capture = Task { [weak model] in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
            for id in model?.cards.map(\.id) ?? [] {
                guard !Task.isCancelled, let model else { return }
                guard model.images[id] == nil, let window = content.windows.first(where: { $0.windowID == id }),
                      let image = await WindowThumbnail.capture(window, maxSide: 200), !Task.isCancelled else { continue }
                model.images[id] = NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
            }
        }
    }
}

@MainActor
package final class DockPickerPanel: NSPanel {
    package init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    }

    package override var canBecomeKey: Bool { false }
    package override var canBecomeMain: Bool { false }
}
