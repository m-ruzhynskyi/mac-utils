import CoreGraphics
import Foundation
import MUDock

/// Что где стоит в полосе виджетов. Без системы: проверяется тестами.
package struct WidgetLayout: Equatable {
    package enum Element: Hashable { case tile(UUID), monitor }
    package struct Place: Equatable { package let element: Element; package let start: CGFloat; package let length: CGFloat }

    /// Черта между программами, виджетами и корзиной.
    package static let divider: CGFloat = 1
    package static let spacing = DockMetrics.spacing
    package static let monitorPadding: CGFloat = 8
    package static let monitorSpacing: CGFloat = 8

    package let places: [Place]
    package let length: CGFloat

    package init(tiles: [MiniWindowConfig], readings: [MonitorReading], iconSize: CGFloat, isVertical: Bool, hasTrash: Bool) {
        var lengths = tiles.map { (Element.tile($0.id), MiniWindowMetrics.length($0.size, iconSize: iconSize, isVertical: isVertical)) }
        if !readings.isEmpty { lengths.append((.monitor, Self.monitor(readings, isVertical: isVertical))) }
        guard !lengths.isEmpty else { (places, length) = ([], 0); return }
        var at = Self.divider + Self.spacing, places: [Place] = []
        for (element, length) in lengths {
            places.append(Place(element: element, start: at, length: length))
            at += length + Self.spacing
        }
        self.places = places
        length = at - Self.spacing + (hasTrash ? Self.spacing + Self.divider : 0)
    }

    package static func cell(_ reading: MonitorReading, isVertical: Bool) -> CGFloat {
        if isVertical { return 30 }
        switch reading {
        case .top: return 84
        case .download, .upload, .disk, .compressed, .uptime, .pcPower, .thermal: return 66
        default: return 46
        }
    }

    package static func monitor(_ readings: [MonitorReading], isVertical: Bool) -> CGFloat {
        readings.map { cell($0, isVertical: isVertical) }.reduce(0, +) + CGFloat(readings.count - 1) * (isVertical ? 4 : monitorSpacing) + 2 * monitorPadding
    }

    /// Виджет под точкой экрана; сверху вниз на боковой панели.
    package func place(at point: CGPoint, in strip: DockWidgetStrip) -> Place? {
        guard strip.frame.contains(point) else { return nil }
        let offset = strip.placement.isVertical ? strip.frame.maxY - point.y : point.x - strip.frame.minX
        return places.first { offset >= $0.start && offset <= $0.start + $0.length }
    }

    /// Точка на краю панели против середины виджета: у неё встаёт карточка.
    package static func anchor(_ place: Place, in strip: DockWidgetStrip) -> CGPoint {
        let middle = place.start + place.length / 2
        switch strip.placement {
        case .left: return CGPoint(x: strip.panel.maxX, y: strip.frame.maxY - middle)
        case .right: return CGPoint(x: strip.panel.minX, y: strip.frame.maxY - middle)
        case .bottom, .none: return CGPoint(x: strip.frame.minX + middle, y: strip.panel.maxY)
        }
    }
}
