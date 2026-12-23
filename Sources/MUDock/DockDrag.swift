import AppKit
import MUCore
import MUDesign
import SwiftUI

/// Куда попадёт значок, если отпустить его сейчас.
package enum DockDropTarget: Equatable, Sendable {
    /// Место среди закреплённых.
    case pin(Int)
    /// Убрать из Dock.
    case remove
    /// Вернуться на место.
    case none
}

/// Перестановка значков мышью (A4). Незакреплённые открытые программы между собой не переставляются.
package enum DockDrag {
    /// С какого сдвига это перетаскивание, а не клик.
    package static let threshold: CGFloat = 5

    /// Место считается по исходному составу, а не по раздвинутому: значки под курсором не дрожат.
    package static func target(_ item: DockItem, at cursor: CGPoint, iconSize: CGFloat, state: DockPanelState, panel: CGRect) -> DockDropTarget {
        // Finder всегда первый; без идентификатора закреплять нечего.
        guard item.bundleID != nil, item.bundleID != DockSettings.finder else { return .none }
        let away = max(panel.minX - cursor.x, cursor.x - panel.maxX, panel.minY - cursor.y, cursor.y - panel.maxY)
        if away > iconSize { return item.isPinned ? .remove : .none }
        let pins = state.items.filter(\.isPinned)
        guard !item.isPinned || !pins.isEmpty else { return .none }
        let first = DockMetrics.iconCenter(0, iconSize: iconSize, state: state, panel: panel)
        let next = DockMetrics.iconCenter(1, iconSize: iconSize, state: state, panel: panel)
        // Сбоку панель идёт сверху вниз.
        let vertical = state.placement.isVertical
        let step = vertical ? first.y - next.y : next.x - first.x
        let offset = (vertical ? first.y - cursor.y : cursor.x - first.x) + step / 2
        let lowest = pins.first?.bundleID == DockSettings.finder ? 1 : 0
        if item.isPinned { return .pin(min(max(Int((offset / step).rounded(.down)), lowest), pins.count - 1)) }
        guard offset < CGFloat(pins.count) * step else { return .none }
        return .pin(min(max(Int((offset / step).rounded()), lowest), pins.count))
    }

    /// Порядок значков, пока тянут.
    package static func preview(_ items: [DockItem], id: String?, target: DockDropTarget) -> [DockItem] {
        guard case .pin(let index) = target, let from = items.firstIndex(where: { $0.id == id }) else { return items }
        var items = items
        let item = items.remove(at: from)
        items.insert(item, at: min(index, items.count))
        return items
    }

    /// Новые настройки после отпускания. Закрепляем и открепляем там, где тянули: на этом мониторе, а закреплённую в Space —
    /// в этом Space. Порядок один на все мониторы.
    package static func apply(_ target: DockDropTarget, _ item: DockItem, items: [DockItem], place: DockPlace, to settings: DockSettings) -> DockSettings {
        guard let id = item.bundleID else { return settings }
        var settings = settings
        switch target {
        case .remove: settings.unpin(id, scope(item), at: place)
        case .pin(let index) where index >= 0:
            let others = items.filter { $0.isPinned && $0.id != item.id }.compactMap(\.bundleID)
            // Второй экземпляр закреплённой программы: закрепление уже есть, другие мониторы не трогаем.
            if !item.isPinned, settings.pinInfo(id, at: place) == nil { settings.pin(id, place.display == nil ? .everywhere : .display, at: place) }
            settings.movePin(id, after: index > 0 && index <= others.count ? others[index - 1] : nil,
                             before: index < others.count ? others[index] : nil, at: place)
        case .none, .pin: break
        }
        return settings
    }

    /// Откуда уберёт значок перетаскивание прочь.
    package static func scope(_ item: DockItem) -> DockPinScope { item.pin?.scope == .space ? .space : .display }
}

/// Что тянут по панели: раздвигает значки без перестройки состава.
@MainActor
package final class DockDragModel: ObservableObject {
    @Published package private(set) var id: String?
    @Published package private(set) var target = DockDropTarget.none
    package init() {}
    package func set(_ id: String?, _ target: DockDropTarget) {
        if id != self.id { self.id = id }
        if target != self.target { self.target = target }
    }
}

/// Значок под курсором, пока его тянут.
@MainActor
final class DockGhost {
    private let float = DockFloat()
    private var image: NSImage?
    var veil: DockVeil { get { float.veil } set { float.veil = newValue } }
    var windowNumber: Int { float.windowNumber }
    var alpha: CGFloat { float.alpha }

    func show(_ image: NSImage, size: CGFloat, center: CGPoint) {
        if image !== self.image {
            self.image = image
            let view = NSImageView(image: image)
            view.imageScaling = .scaleProportionallyUpOrDown
            float.panel.contentView = view
        }
        float.show(CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size))
    }

    func hide() {
        image = nil
        float.panel.orderOut(nil)
    }
}
