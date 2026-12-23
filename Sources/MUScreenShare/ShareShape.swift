import CoreGraphics

/// Стрелка и рамка зрителя уходят обычной линией (`stroke`): протокол не меняется, их видят и старые версии. Точки — доли
/// кадра; `size` — размер кадра, иначе на широком экране наконечник был бы сплюснут. Та же геометрия — в `shapePoints` страницы.
package enum ShareShape {
    package static func arrow(from a: CGPoint, to b: CGPoint, size: CGSize) -> [CGPoint] {
        let w = max(size.width, 1), h = max(size.height, 1)
        let dx = (b.x - a.x) * w, dy = (b.y - a.y) * h
        let length = (dx * dx + dy * dy).squareRoot()
        guard length > 0 else { return [] }
        let head = min(length * 0.4, max(w, h) * 0.025)
        let angle = atan2(dy, dx)
        func wing(_ turn: CGFloat) -> CGPoint {
            clamp(CGPoint(x: b.x - head * cos(angle + turn) / w, y: b.y - head * sin(angle + turn) / h))
        }
        return [a, b, wing(0.5), b, wing(-0.5)]
    }

    package static func rectangle(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        guard a != b else { return [] }
        return [a, CGPoint(x: b.x, y: a.y), b, CGPoint(x: a.x, y: b.y), a]
    }

    private static func clamp(_ p: CGPoint) -> CGPoint { CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1)) }
}
