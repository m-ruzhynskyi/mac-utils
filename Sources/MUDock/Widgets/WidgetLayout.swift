import CoreGraphics
import Foundation

/// Что где стоит в полосе виджетов. Без системы: проверяется тестами.
package struct WidgetLayout: Equatable {
    package enum Element: Hashable { case tile(UUID), monitor, music }
    package struct Place: Equatable { package let element: Element; package let start: CGFloat; package let length: CGFloat }

    /// Черта между программами, виджетами и корзиной.
    package static let divider: CGFloat = 1
    package static let spacing = DockMetrics.spacing
    package static let monitorSpacing: CGFloat = 6

    package let places: [Place]
    package let length: CGFloat

    package init(tiles: [MiniWindowConfig], readings: [MonitorReading], hasMusic: Bool = false, iconSize: CGFloat, isVertical: Bool, hasTrash: Bool, limit: CGFloat = .infinity) {
        var lengths = tiles.map { (Element.tile($0.id), MiniWindowMetrics.length($0.size, iconSize: iconSize, isVertical: isVertical)) }
        if !readings.isEmpty { lengths.append((.monitor, Self.monitor(readings, iconSize: iconSize, isVertical: isVertical))) }
        if hasMusic { lengths.append((.music, iconSize)) }
        let tail = hasTrash ? Self.spacing + Self.divider : 0
        func total() -> CGFloat { Self.divider + lengths.map { $0.1 + Self.spacing }.reduce(0, +) + tail }
        while !lengths.isEmpty, total() > limit { lengths.removeLast() }
        guard !lengths.isEmpty else { (places, length) = ([], 0); return }
        var at = Self.divider + Self.spacing, places: [Place] = []
        for (element, length) in lengths {
            places.append(Place(element: element, start: at, length: length))
            at += length + Self.spacing
        }
        self.places = places
        length = at - Self.spacing + tail
    }

    /// Место в ряду монитора.
    package enum Cell: Hashable { case ring(MonitorReading), net([MonitorReading]), text(MonitorReading) }

    /// Приём и отдача — двумя строками в одном месте, там, где стоит первая из них.
    package static func cells(_ readings: [MonitorReading]) -> [Cell] {
        let net = [MonitorReading.download, .upload].filter(readings.contains)
        return readings.compactMap { reading in
            switch reading {
            case .download, .upload: return reading == readings.first(where: net.contains) ? .net(net) : nil
            case .cpu, .memory, .gpu, .battery, .temperature, .internetPing, .pcPing: return .ring(reading)
            case .compressed, .top, .thermal, .disk, .uptime, .pcPower: return .text(reading)
            }
        }
    }

    package static func length(_ cell: Cell, iconSize: CGFloat, isVertical: Bool) -> CGFloat {
        switch cell {
        case .ring: return iconSize
        // Ширина постоянная: от скорости панель не прыгает.
        case .net: return isVertical ? 30 : 74
        case .text(let reading): return isVertical ? 30 : reading == .top ? 84 : 66
        }
    }

    package static func monitor(_ readings: [MonitorReading], iconSize: CGFloat, isVertical: Bool) -> CGFloat {
        let cells = cells(readings)
        return cells.map { length($0, iconSize: iconSize, isVertical: isVertical) }.reduce(0, +) + CGFloat(cells.count - 1) * monitorSpacing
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
