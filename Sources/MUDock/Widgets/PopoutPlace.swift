import CoreGraphics

/// Где стоит вытащенное мини-окно и каких оно размеров (координаты Cocoa). Без системы: проверяется тестами.
package enum PopoutPlace {
    /// Экран: ключ для настроек и видимая часть.
    package struct Area: Equatable, Sendable {
        package let key: String
        package let frame: CGRect
        package init(key: String, frame: CGRect) { self.key = key; self.frame = frame }
    }

    /// За что взялись: -1 — левый или нижний край, 1 — правый или верхний, оба нуля — тянут само окно.
    package struct Grip: Equatable, Sendable {
        package let x: CGFloat, y: CGFloat
        package var isMove: Bool { x == 0 && y == 0 }
        package init(x: CGFloat, y: CGFloat) { self.x = x; self.y = y }
    }

    package static let corner: CGFloat = 16
    package static let edge: CGFloat = 5
    package static let minWidth: CGFloat = 200
    /// Доля экрана, которую большая картинка занимает сначала: маленькую область растягиваем до неё.
    package static let start: CGFloat = 0.5
    package static let minPicture: CGFloat = 80
    /// Узкую полосу меньше делать можно: по высоте она и так мала.
    package static let stripWidth: CGFloat = 320

    package static func grip(at point: CGPoint, in frame: CGRect) -> Grip {
        func side(_ reach: CGFloat, _ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { high - value <= reach ? 1 : value - low <= reach ? -1 : 0 }
        let x = side(corner, point.x, frame.minX, frame.maxX), y = side(corner, point.y, frame.minY, frame.maxY)
        if x != 0, y != 0 { return Grip(x: x, y: y) }
        return Grip(x: side(edge, point.x, frame.minX, frame.maxX), y: side(edge, point.y, frame.minY, frame.maxY))
    }

    /// Экран под точкой, а если её нет ни на одном — ближайший.
    package static func area(at point: CGPoint, in areas: [Area]) -> Area? {
        func distance(_ frame: CGRect) -> CGFloat {
            hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
        }
        return areas.min { distance($0.frame) < distance($1.frame) }
    }

    /// Целиком внутри экрана; больше экрана — уменьшаем.
    package static func inside(_ frame: CGRect, _ area: CGRect) -> CGRect {
        let size = CGSize(width: min(frame.width, area.width), height: min(frame.height, area.height))
        return CGRect(x: min(max(frame.minX, area.minX), area.maxX - size.width), y: min(max(frame.minY, area.minY), area.maxY - size.height),
                      width: size.width, height: size.height)
    }

    /// Размер большой картинки сначала: маленькая область — во весь `start` экрана, крупная — один к одному, но не больше 80 %.
    package static func picture(_ part: CGSize, in area: CGSize, bar: CGFloat) -> CGSize {
        let part = CGSize(width: max(1, part.width), height: max(1, part.height))
        let most = min(area.width * 0.8 / part.width, max(1, area.height * 0.8 - bar) / part.height)
        let ratio = min(max(1, min(area.width * start / part.width, area.height * start / part.height)), most)
        return CGSize(width: max(minWidth, (part.width * ratio).rounded()), height: (part.height * ratio).rounded())
    }

    /// Та же ширина и верхний край, высота — по пропорциям картинки: область сменили или окно растянули.
    package static func fitted(_ frame: CGRect, aspect: CGFloat, in area: CGRect, bar: CGFloat) -> CGRect {
        let width = min(frame.width, max(minWidth, (area.height - bar) * aspect)).rounded(.down), height = (width / aspect).rounded() + bar
        guard abs(height - frame.height) > 2 || width < frame.width else { return frame }
        return inside(CGRect(x: frame.minX, y: frame.maxY - height, width: width, height: height), area)
    }

    /// Новый размер: противоположный край стоит, пропорции картинки прежние, за экран не выходит. `bar` — полоса с названием.
    package static func resized(_ start: CGRect, _ grip: Grip, by move: CGSize, in area: CGRect, bar: CGFloat) -> CGRect {
        let ratio = start.width / max(1, start.height - bar)
        let byX = grip.x * move.width, byY = grip.y * move.height * ratio
        let wide = grip.x < 0 ? start.maxX - area.minX : area.maxX - start.minX
        let high = grip.y > 0 ? area.maxY - start.minY : start.maxY - area.minY
        let most = min(wide, (high - bar) * ratio), least = min(start.width, most, max(minWidth, min(minPicture * ratio, stripWidth)))
        let width = min(max(start.width + (abs(byX) >= abs(byY) ? byX : byY), least), most).rounded(.down)
        let height = (width / ratio).rounded(.down) + bar
        return CGRect(x: grip.x < 0 ? start.maxX - width : start.minX, y: grip.y > 0 ? start.minY : start.maxY - height, width: width, height: height)
    }
}
