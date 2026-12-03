import CoreGraphics
import Foundation

/// Рисует сугроб (как `drawDrift` в макете): объёмная шапка с градиентом, светлые полосы у верха, кромка-блик,
/// мягкая тень на окно, свисающий край, сосульки у Дока. Координаты — локальные экрана, y вниз.
package enum DriftPainter {
    /// Прямоугольник, в который помещается сугроб со свесом, тенью и сосульками.
    package static func bounds(of d: Drift, screenHeight: Double) -> CGRect {
        let over = d.overhang + 2
        let top = d.edgeY - d.maxHeight * 1.35 - 2
        let bottom: Double
        switch d.kind {
        case .window: bottom = d.edgeY + 16
        case .dock: bottom = d.edgeY + 14
        case .ground: bottom = screenHeight + 2
        }
        return CGRect(x: d.left - over, y: top, width: d.width + 2 * over, height: bottom - top)
    }

    /// Куски по x, где сугроб виден: у настоящего края окна — со свесом, у края заслоняющего окна — ровный срез.
    package static func clipSpans(of d: Drift) -> [Span] {
        if d.kind == .ground { return [Span(d.left, d.right)] }
        let over = d.overhang + 2
        return d.visible.map { s in
            Span(abs(s.a - d.left) < 0.5 ? s.a - over : s.a, abs(s.b - d.right) < 0.5 ? s.b + over : s.b)
        }
    }

    package static func draw(_ d: Drift, in c: CGContext, palette pal: WinterPalette, screenHeight H: Double, glow: Double = 0.8) {
        let spans = clipSpans(of: d)
        guard !spans.isEmpty, d.fill > 0.001 else { return }
        c.saveGState()
        let b = bounds(of: d, screenHeight: H)
        c.clip(to: spans.map { CGRect(x: $0.a, y: b.minY, width: $0.width, height: b.height) })

        // Точки верха через 4 pt.
        var P: [CGPoint] = []
        var x = d.left
        while x < d.right { P.append(CGPoint(x: x, y: d.top(atX: x))); x += d.step * 2 }
        P.append(CGPoint(x: d.right, y: d.top(atX: d.right)))
        let hm = d.peak
        let ground = d.kind == .ground

        if d.kind == .window {
            // Мягкая тень шапки на окно.
            let g = CGGradient(colorsSpace: nil, colors: [pal.shadow(0.26), pal.shadow(0)] as CFArray, locations: [0, 1])!
            c.saveGState()
            c.clip(to: CGRect(x: d.left - 3, y: d.edgeY, width: d.width + 6, height: 13))
            c.drawLinearGradient(g, start: CGPoint(x: 0, y: d.edgeY), end: CGPoint(x: 0, y: d.edgeY + 13), options: [])
            c.restoreGState()
        }

        let shape = outline(d, P, H: H)
        c.saveGState()
        c.addPath(shape)
        c.clip()
        let fill = CGGradient(colorsSpace: nil, colors: [pal.mid, pal.shade, pal.deep] as CFArray, locations: [0, ground ? 0.5 : 0.6, 1])!
        c.drawLinearGradient(fill, start: CGPoint(x: 0, y: d.edgeY - hm), end: CGPoint(x: 0, y: ground ? H : d.edgeY + 6),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        // Светлые слои у верха: снег светлее к поверхности.
        let om = ground ? 24.0 : 8.0, nb = ground ? 12 : 7
        for j in 0..<nb {
            c.addPath(band(P, offset: om * (1 - Double(j) / Double(nb)) + 0.6))
            c.setFillColor(pal.topA(ground ? 0.11 : 0.16))
            c.fillPath()
        }
        if pal.dark {
            if d.kind == .window {
                // Тёплый отсвет гирлянды на шапках окон у верха экрана.
                let a = 0.26 * exp(-(d.edgeY - 30) / 90) * glow
                if a > 0.01 {
                    c.addPath(band(P, offset: 7))
                    c.setFillColor(CGColor(srgbRed: 1, green: 190 / 255, blue: 100 / 255, alpha: a))
                    c.fillPath()
                }
            }
            let cool = CGGradient(colorsSpace: nil, colors: [CGColor(srgbRed: 150 / 255, green: 190 / 255, blue: 1, alpha: d.kind == .window ? 0.22 : 0.34),
                                                              CGColor(srgbRed: 150 / 255, green: 190 / 255, blue: 1, alpha: 0)] as CFArray, locations: [0, 1])!
            c.drawLinearGradient(cool, start: CGPoint(x: 0, y: d.edgeY + 6), end: CGPoint(x: 0, y: d.edgeY - (d.kind == .window ? 5 : 12)), options: [])
        }
        c.restoreGState()

        // Кромка-блик по верху.
        c.addPath(topPath(P))
        c.setStrokeColor(pal.rim)
        c.setLineWidth(0.9)
        c.strokePath()

        // Сосульки.
        for (rx, len, w) in d.icicles {
            let sx = d.left + rx
            let y = d.bottom(atX: sx) - 1.2, l = len * (0.7 + 0.3 * d.fill)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: sx - w, y: y))
            p.addQuadCurve(to: CGPoint(x: sx + 0.2, y: y + l), control: CGPoint(x: sx - w * 0.3, y: y + l * 0.6))
            p.addQuadCurve(to: CGPoint(x: sx + w, y: y), control: CGPoint(x: sx + w * 0.4, y: y + l * 0.5))
            p.closeSubpath()
            c.saveGState()
            c.addPath(p)
            c.clip()
            let ig = CGGradient(colorsSpace: nil, colors: [pal.topA(0.95), CGColor(srgbRed: 185 / 255, green: 215 / 255, blue: 1, alpha: 0.25)] as CFArray, locations: [0, 1])!
            c.drawLinearGradient(ig, start: CGPoint(x: 0, y: y), end: CGPoint(x: 0, y: y + l), options: [])
            c.restoreGState()
            c.setStrokeColor(CGColor(gray: 1, alpha: 0.85))
            c.setLineWidth(0.45)
            c.move(to: CGPoint(x: sx - w * 0.35, y: y + 0.6))
            c.addLine(to: CGPoint(x: sx - w * 0.05, y: y + l * 0.7))
            c.strokePath()
        }
        c.restoreGState()
    }

    /// Сглаженная линия через точки (середины отрезков — опорные, сами точки — контрольные), как `smooth()` в макете.
    static func addSmooth(_ p: CGMutablePath, _ P: [CGPoint]) {
        guard P.count > 1 else { return }
        for i in 1..<(P.count - 1) {
            let a = P[i], b = P[i + 1]
            p.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
        }
        p.addLine(to: P[P.count - 1])
    }

    static func topPath(_ P: [CGPoint]) -> CGPath {
        let p = CGMutablePath()
        p.move(to: P[0])
        addSmooth(p, P)
        return p
    }

    static func outline(_ d: Drift, _ P: [CGPoint], H: Double) -> CGPath {
        let p = CGMutablePath()
        if d.kind == .ground {
            p.move(to: CGPoint(x: d.left, y: H + 2))
            p.addLine(to: P[0])
            addSmooth(p, P)
            p.addLine(to: CGPoint(x: d.right, y: H + 2))
        } else {
            let ax = d.left - d.overhang, bx = d.right + d.overhang
            let first = P[0], last = P[P.count - 1]
            p.move(to: CGPoint(x: ax, y: d.bottom(atX: ax)))
            p.addQuadCurve(to: first, control: CGPoint(x: ax - 1, y: first.y + 1))
            addSmooth(p, P)
            p.addQuadCurve(to: CGPoint(x: bx, y: d.bottom(atX: bx)), control: CGPoint(x: bx + 1, y: last.y + 1))
            var x = bx
            while x >= ax { p.addLine(to: CGPoint(x: x, y: d.bottom(atX: x))); x -= 2.5 }
        }
        p.closeSubpath()
        return p
    }

    static func band(_ P: [CGPoint], offset o: Double) -> CGPath {
        let p = CGMutablePath()
        p.move(to: P[0])
        addSmooth(p, P)
        for pt in P.reversed() { p.addLine(to: CGPoint(x: pt.x, y: pt.y + o)) }
        p.closeSubpath()
        return p
    }
}
