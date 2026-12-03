import CoreGraphics
import Foundation

/// Снеговики и ёлка — перенос `snowBall`/`drawSnowman`/`drawTree` из макета. Рисуется один раз в битмап на форму и тему;
/// в кадре только двигаются слои (огоньки ёлки мерцают отдельными слоями).
package enum DecorPainter {
    // MARK: Общие кусочки

    /// Неровный круг: 26 точек, сглаженных квадратичными кривыми.
    static func blob(_ cx: Double, _ cy: Double, _ r: Double, seed: Int, lump: Double = 1) -> CGPath {
        let n = 26, q = Double(seed) * 1.7
        let pts = (0..<n).map { i -> CGPoint in
            let a = Double(i) / Double(n) * 2 * .pi
            let k = 1 + lump * (0.032 * sin(3 * a + q) + 0.022 * sin(5 * a + q * 2.1) + 0.012 * sin(9 * a + q * 0.7))
            return CGPoint(x: cx + cos(a) * r * k, y: cy + sin(a) * r * k)
        }
        let p = CGMutablePath()
        p.move(to: mid(pts[n - 1], pts[0]))
        for i in 0..<n { p.addQuadCurve(to: mid(pts[i], pts[(i + 1) % n]), control: pts[i]) }
        p.closeSubpath()
        return p
    }

    static func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }

    static func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
    }

    static func fillRadial(_ c: CGContext, _ path: CGPath, from p0: CGPoint, _ r0: Double, to p1: CGPoint, _ r1: Double, _ stops: [(CGFloat, CGColor)]) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        c.drawRadialGradient(gradient(stops), startCenter: p0, startRadius: r0, endCenter: p1, endRadius: r1,
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }

    static func fillLinear(_ c: CGContext, _ path: CGPath, from p0: CGPoint, to p1: CGPoint, _ stops: [(CGFloat, CGColor)]) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        c.drawLinearGradient(gradient(stops), start: p0, end: p1, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }

    static func bounce(_ pal: WinterPalette) -> CGColor {
        pal.dark ? CGColor(srgbRed: 150 / 255, green: 180 / 255, blue: 230 / 255, alpha: 0.28) : CGColor(gray: 1, alpha: 0.6)
    }

    /// Снежный шар: объёмный градиент, отражённый снизу свет и зернистость (поворачивается с комом — `rot`).
    static func snowBall(_ c: CGContext, _ cx: Double, _ cy: Double, _ r: Double, seed: Int, _ pal: WinterPalette, rot: Double = 0, shading: Bool = true, grain: Bool = true) {
        let path = blob(cx, cy, r, seed: seed)
        if shading {
            fillRadial(c, path, from: CGPoint(x: cx - r * 0.38, y: cy - r * 0.45), r * 0.06, to: CGPoint(x: cx, y: cy), r * 1.08,
                       [(0, pal.top), (0.42, pal.mid), (0.8, pal.shade), (1, pal.deep)])
            c.saveGState()
            c.addPath(path); c.clip()
            let b = bounce(pal)
            c.drawRadialGradient(gradient([(0, b), (1, b.copy(alpha: 0)!)]), startCenter: CGPoint(x: cx + r * 0.25, y: cy + r * 1.3), startRadius: 0,
                                 endCenter: CGPoint(x: cx + r * 0.25, y: cy + r * 1.3), endRadius: r * 0.85, options: [])
            c.restoreGState()
        }
        if grain {
            c.saveGState()
            c.addPath(path); c.clip()
            var R = WinterRandom(seed: Double(seed * 13 + 5))
            c.setFillColor(pal.shadow(0.13))
            for _ in 0..<Int((r * 1.3).rounded()) {
                let a = R.next() * 2 * .pi + rot, d = R.next().squareRoot() * r * 0.92, s = 0.35 + R.next() * 0.7
                c.saveGState()
                c.translateBy(x: cx + cos(a) * d, y: cy + sin(a) * d)
                c.rotate(by: a)
                c.fillEllipse(in: CGRect(x: -s * 1.4, y: -s * 0.8, width: s * 2.8, height: s * 1.6))
                c.restoreGState()
            }
            c.restoreGState()
        }
    }

    /// Тень верхнего яруса на нижнем.
    static func occlusion(_ c: CGContext, _ cx: Double, _ cy: Double, _ r: Double, seed: Int, ux: Double, uy: Double, ur: Double, _ pal: WinterPalette) {
        c.saveGState()
        c.addPath(blob(cx, cy, r, seed: seed)); c.clip()
        c.drawRadialGradient(gradient([(0, pal.shadow(0.42)), (1, pal.shadow(0))]), startCenter: CGPoint(x: ux, y: uy), startRadius: ur * 0.15,
                             endCenter: CGPoint(x: ux, y: uy), endRadius: ur * 1.15, options: [])
        c.restoreGState()
    }

    /// Мягкая тень касания с землёй.
    static func contact(_ c: CGContext, _ x: Double, _ y: Double, rx: Double, ry: Double, _ pal: WinterPalette, a: Double = 0.4) {
        c.saveGState()
        c.translateBy(x: x, y: y)
        c.scaleBy(x: 1, y: ry / rx)
        c.drawRadialGradient(gradient([(0, pal.shadow(a)), (0.6, pal.shadow(a * 0.4)), (1, pal.shadow(0))]), startCenter: .zero, startRadius: 0,
                             endCenter: .zero, endRadius: rx, options: [])
        c.restoreGState()
    }

    static func coal(_ c: CGContext, _ x: Double, _ y: Double, _ r: Double, seed: Int) {
        var R = WinterRandom(seed: Double(seed * 31 + 7))
        let p = CGMutablePath()
        for i in 0..<7 {
            let a = Double(i) / 7 * 2 * .pi + R.next() * 0.5, k = r * (0.75 + R.next() * 0.4)
            let pt = CGPoint(x: x + cos(a) * k, y: y + sin(a) * k)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        c.addPath(p); c.setFillColor(rgb(0x1B1F25)); c.fillPath()
        c.setFillColor(CGColor(gray: 1, alpha: 0.5))
        c.fillEllipse(in: CGRect(x: x - r * 0.3 - r * 0.26, y: y - r * 0.35 - r * 0.26, width: r * 0.52, height: r * 0.52))
    }

    static func twig(_ c: CGContext, _ pts: [CGPoint], _ w: Double) {
        c.setLineCap(.round); c.setLineJoin(.round)
        for i in 0..<(pts.count - 1) {
            c.setLineWidth(w * (1 - Double(i) / Double(pts.count) * 0.6))
            c.move(to: pts[i]); c.addLine(to: pts[i + 1]); c.strokePath()
        }
    }

    /// Рука-ветка (в единицах макета).
    static func arm(_ c: CGContext, dir: Double, _ x0: Double, _ y0: Double, up: Double, _ pal: WinterPalette) {
        c.saveGState()
        c.translateBy(x: x0, y: y0); c.scaleBy(x: dir, y: 1)
        c.setStrokeColor(rgb(0x5A3D2A))
        twig(c, [CGPoint(x: 0, y: 0), CGPoint(x: 7, y: -2 - up * 0.35), CGPoint(x: 14, y: -5 - up * 0.8), CGPoint(x: 21, y: -9 - up * 1.3)], 2.5)
        c.setLineWidth(1.1)
        for (a, b) in [((8, -2.5 - up * 0.4), (11, -8.5 - up * 0.5)), ((21, -9 - up * 1.3), (26, -9.5 - up * 1.4)),
                       ((21, -9 - up * 1.3), (23, -14 - up * 1.6)), ((15, -5.5 - up * 0.8), (19, -3 - up * 0.8))] as [((Double, Double), (Double, Double))] {
            c.move(to: CGPoint(x: a.0, y: a.1)); c.addLine(to: CGPoint(x: b.0, y: b.1))
        }
        c.strokePath()
        c.setStrokeColor(CGColor(srgbRed: 1, green: 220 / 255, blue: 180 / 255, alpha: 0.28)); c.setLineWidth(0.6)
        c.move(to: CGPoint(x: 1, y: -1)); c.addLine(to: CGPoint(x: 14, y: -6 - up * 0.8)); c.strokePath()
        c.setFillColor(pal.top)
        c.saveGState(); c.translateBy(x: 10.5, y: -4.6 - up * 0.6); c.rotate(by: -0.3)
        c.fillEllipse(in: CGRect(x: -2.6, y: -1, width: 5.2, height: 2)); c.restoreGState()
        c.restoreGState()
    }

    static func carrot(_ c: CGContext, _ x: Double, _ y: Double, len: Double, ang: Double) {
        c.saveGState()
        c.translateBy(x: x, y: y); c.rotate(by: ang)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: -2.4))
        p.addQuadCurve(to: CGPoint(x: len, y: 0), control: CGPoint(x: len * 0.55, y: -1.3))
        p.addQuadCurve(to: CGPoint(x: 0, y: 2.4), control: CGPoint(x: len * 0.55, y: 1.6))
        p.closeSubpath()
        fillLinear(c, p, from: CGPoint(x: 0, y: -2.4), to: CGPoint(x: 0, y: 2.4), [(0, rgb(0xFFBE70)), (0.45, rgb(0xF07D26)), (1, rgb(0xB04E0E))])
        c.setStrokeColor(CGColor(srgbRed: 120 / 255, green: 45 / 255, blue: 8 / 255, alpha: 0.7)); c.setLineWidth(0.5)
        for u in [0.25, 0.45, 0.66] {
            let hw = 2.2 * (1 - u)
            c.move(to: CGPoint(x: len * u, y: -hw)); c.addLine(to: CGPoint(x: len * u + 0.7, y: -hw * 0.1))
        }
        c.strokePath()
        c.restoreGState()
    }

    static func scarfColors(_ s: SnowmanScarf) -> (main: UInt32, dark: UInt32, light: UInt32) {
        switch s {
        case .red: return (0xD8392E, 0x9E231B, 0xF2705B)
        case .blue: return (0x2F6FD0, 0x1B4590, 0x5E98F0)
        case .green: return (0x2E9A55, 0x1B6435, 0x5CC27E)
        }
    }

    /// Шарф: петля вокруг шеи и два хвоста; `sway` — снос хвостов ветром (0 — висят).
    static func scarf(_ c: CGContext, yN: Double, rw: Double, colors: (main: UInt32, dark: UInt32, light: UInt32), sway: Double = 0) {
        let red = rgb(colors.main), dark = rgb(colors.dark), light = rgb(colors.light)
        let band = CGMutablePath()
        band.move(to: CGPoint(x: -rw - 1.6, y: yN - 2.6))
        band.addQuadCurve(to: CGPoint(x: rw + 1.6, y: yN - 2.6), control: CGPoint(x: 0, y: yN + 1.6))
        band.addLine(to: CGPoint(x: rw + 1.2, y: yN + 2))
        band.addQuadCurve(to: CGPoint(x: -rw - 1.2, y: yN + 2), control: CGPoint(x: 0, y: yN + 6.8))
        band.closeSubpath()
        fillLinear(c, band, from: CGPoint(x: -rw - 2, y: 0), to: CGPoint(x: rw + 2, y: 0), [(0, dark), (0.32, light), (0.68, red), (1, dark)])
        c.setStrokeColor(CGColor(srgbRed: 80 / 255, green: 10 / 255, blue: 6 / 255, alpha: 0.45)); c.setLineWidth(0.7)
        c.move(to: CGPoint(x: -rw + 1.5, y: yN - 0.4)); c.addQuadCurve(to: CGPoint(x: rw - 3, y: yN - 0.2), control: CGPoint(x: -1, y: yN + 3.2))
        c.move(to: CGPoint(x: -rw + 3.5, y: yN + 2.4)); c.addQuadCurve(to: CGPoint(x: rw - 5, y: yN + 2.8), control: CGPoint(x: -1, y: yN + 4.6))
        c.strokePath()
        let kx = rw * 0.45, ky = yN + 2.6
        for (ln, wd, dx0) in [(16.0, 4.4, 1.0), (12.5, 3.8, 4.0)] {
            let dx = dx0 + sway * 11
            let tx = kx + dx, ty = ky + ln - abs(dx) * 0.3, mx = kx + dx * 0.3, my = ky + ln * 0.5
            let tail = CGMutablePath()
            tail.move(to: CGPoint(x: kx - wd / 2, y: ky))
            tail.addQuadCurve(to: CGPoint(x: tx - wd / 2, y: ty), control: CGPoint(x: mx - wd / 2, y: my))
            tail.addLine(to: CGPoint(x: tx + wd / 2, y: ty + 0.6))
            tail.addQuadCurve(to: CGPoint(x: kx + wd / 2, y: ky), control: CGPoint(x: mx + wd / 2, y: my))
            tail.closeSubpath()
            fillLinear(c, tail, from: CGPoint(x: kx, y: ky), to: CGPoint(x: tx, y: ty), [(0, red), (1, dark)])
            c.setStrokeColor(red); c.setLineWidth(0.7)
            for k in 0..<4 {
                let fx = tx - wd / 2 + 0.5 + Double(k) * (wd - 1) / 3
                c.move(to: CGPoint(x: fx, y: ty + 0.2)); c.addLine(to: CGPoint(x: fx + dx * 0.06, y: ty + 2.4))
            }
            c.strokePath()
        }
        c.saveGState()
        c.addEllipse(in: CGRect(x: kx - 2.8, y: ky - 2.3, width: 5.6, height: 4.6)); c.clip()
        c.drawRadialGradient(gradient([(0, light), (1, dark)]), startCenter: CGPoint(x: kx - 0.8, y: ky - 0.8), startRadius: 0,
                             endCenter: CGPoint(x: kx, y: ky), endRadius: 3, options: [.drawsAfterEndLocation])
        c.restoreGState()
    }

    /// Ведро на голове (единицы макета, начало — центр головы).
    static func bucket(_ c: CGContext, y: Double, _ pal: WinterPalette) {
        c.saveGState()
        c.translateBy(x: 1.5, y: y); c.rotate(by: -0.16)
        let w0 = 8.2, w1 = 6.0, h = 10.0
        let body = CGMutablePath()
        body.addLines(between: [CGPoint(x: -w0, y: 0), CGPoint(x: -w1, y: -h), CGPoint(x: w1, y: -h), CGPoint(x: w0, y: 0)])
        body.closeSubpath()
        fillLinear(c, body, from: CGPoint(x: -w0, y: 0), to: CGPoint(x: w0, y: 0),
                   [(0, rgb(0x38434F)), (0.28, rgb(0x93A2B3)), (0.42, rgb(0xD2DBE5)), (0.6, rgb(0x7B8A9B)), (1, rgb(0x2C3540))])
        c.setStrokeColor(CGColor(srgbRed: 25 / 255, green: 34 / 255, blue: 46 / 255, alpha: 0.35)); c.setLineWidth(0.6)
        c.move(to: CGPoint(x: -w0 + 0.7, y: -3)); c.addQuadCurve(to: CGPoint(x: w0 - 0.7, y: -3), control: CGPoint(x: 0, y: -2))
        c.move(to: CGPoint(x: -w1 - 0.6, y: -7.4)); c.addQuadCurve(to: CGPoint(x: w1 + 0.6, y: -7.4), control: CGPoint(x: 0, y: -6.5))
        c.strokePath()
        c.setFillColor(rgb(0x46525F)); c.fillEllipse(in: CGRect(x: -w0 - 0.9, y: -1.8, width: 2 * (w0 + 0.9), height: 3.6))
        c.setFillColor(CGColor(gray: 1, alpha: 0.65))
        c.move(to: CGPoint(x: -3, y: -1.2)); c.addLine(to: CGPoint(x: -2.2, y: -h + 1)); c.addLine(to: CGPoint(x: -1.2, y: -h + 1)); c.addLine(to: CGPoint(x: -1.8, y: -1.2)); c.fillPath()
        // Снежная шапочка на дне ведра.
        let sh = 1 + 0.8 * 3.4
        let snow = CGMutablePath()
        snow.move(to: CGPoint(x: -w1 - 1, y: -h + 0.8))
        snow.addQuadCurve(to: CGPoint(x: 0, y: -h - sh), control: CGPoint(x: -w1 + 0.5, y: -h - sh * 1.15))
        snow.addQuadCurve(to: CGPoint(x: w1 + 1.1, y: -h + 1), control: CGPoint(x: w1 - 0.5, y: -h - sh * 1.05))
        snow.addQuadCurve(to: CGPoint(x: -w1 - 1, y: -h + 0.8), control: CGPoint(x: 0, y: -h + 2.2))
        fillLinear(c, snow, from: CGPoint(x: 0, y: -h - sh), to: CGPoint(x: 0, y: -h + 1.5), [(0, pal.top), (1, pal.shade)])
        c.restoreGState()
    }

    /// Вязаная шапка с помпоном (в цвет шарфа).
    static func beanie(_ c: CGContext, y: Double, colors: (main: UInt32, dark: UInt32, light: UInt32), _ pal: WinterPalette) {
        c.saveGState()
        c.translateBy(x: 0.6, y: y); c.rotate(by: -0.08)
        let dome = CGMutablePath()
        dome.move(to: CGPoint(x: -8.4, y: 0))
        dome.addCurve(to: CGPoint(x: 0, y: -10.5), control1: CGPoint(x: -8.8, y: -6), control2: CGPoint(x: -5, y: -10.5))
        dome.addCurve(to: CGPoint(x: 8.4, y: 0), control1: CGPoint(x: 5, y: -10.5), control2: CGPoint(x: 8.8, y: -6))
        dome.closeSubpath()
        fillRadial(c, dome, from: CGPoint(x: -3, y: -7), 0.5, to: CGPoint(x: 0, y: -3), 11, [(0, rgb(colors.light)), (0.55, rgb(colors.main)), (1, rgb(colors.dark))])
        c.setStrokeColor(rgb(colors.dark, 0.55)); c.setLineWidth(0.6)
        for x in stride(from: -6.0, through: 6.0, by: 2.4) {
            c.move(to: CGPoint(x: x, y: -1)); c.addQuadCurve(to: CGPoint(x: x * 0.4, y: -9.6), control: CGPoint(x: x * 0.95, y: -6))
        }
        c.strokePath()
        let cuff = CGPath(roundedRect: CGRect(x: -9.2, y: -3.2, width: 18.4, height: 4.4), cornerWidth: 2, cornerHeight: 2, transform: nil)
        fillLinear(c, cuff, from: CGPoint(x: 0, y: -3.2), to: CGPoint(x: 0, y: 1.2), [(0, rgb(colors.light)), (1, rgb(colors.dark))])
        let pom = blob(0, -12, 3, seed: 7, lump: 3)
        fillRadial(c, pom, from: CGPoint(x: -1, y: -13), 0.3, to: CGPoint(x: 0, y: -12), 3.3, [(0, pal.top), (0.7, pal.mid), (1, pal.shade)])
        c.restoreGState()
    }

    // MARK: Снеговик

    /// Рамка битмапа снеговика относительно точки опоры (y вниз).
    package static func snowmanBounds(_ d: WinterDecor) -> CGRect {
        let r0 = d.tiers.first ?? 1
        let centers = d.tierCenters
        let topY = (centers.last ?? 0) - (d.tiers.last ?? 0) - (d.tiers.last ?? 0) * 1.6 - 4
        var half = r0 * 1.7 + 4
        if d.tiers.count >= 2 {
            let mi = d.tiers.count - 2
            half = max(half, d.tiers[mi] + 28 * d.tiers[mi] / 12.5 + 4)
        }
        return CGRect(x: -half, y: topY, width: 2 * half, height: -topY + r0 * 0.45 + 4)
    }

    /// Снеговик целиком (2–3 яруса) или неподвижный ком; начало координат — точка опоры.
    package static func drawSnowman(_ c: CGContext, _ d: WinterDecor, _ pal: WinterPalette) {
        let R = d.tiers, Y = d.tierCenters
        guard let r0 = R.first else { return }
        contact(c, 2 * r0 / 17, 0, rx: r0 * 27 / 17, ry: r0 * 6 / 17, pal, a: 0.42)
        if R.count == 1 {
            snowBall(c, 0, Y[0], r0, seed: d.seed + 1, pal, rot: d.roll)
            return
        }
        let top = R.count - 1, midI = R.count - 2
        let kH = R[top] / 9.2, kM = R[midI] / 12.5
        for i in 0..<R.count {
            if i == midI {
                // Ветки — из яруса под головой, сзади него.
                c.saveGState(); c.translateBy(x: 0, y: Y[i]); c.scaleBy(x: kM, y: kM)
                arm(c, dir: -1, -12.5 + 2, -1, up: 5, pal)
                arm(c, dir: 1, 12.5 - 2, -1, up: -1.5, pal)
                c.restoreGState()
            }
            snowBall(c, 0, Y[i], R[i], seed: d.seed + 1 + i, pal)
            if i == midI {
                c.saveGState(); c.translateBy(x: 0, y: Y[i]); c.scaleBy(x: kM, y: kM)
                coal(c, 1.2, -6, 1.9, seed: 1); coal(c, 1.6, 0.6, 2.2, seed: 2); coal(c, 1.3, 7, 1.7, seed: 3)
                c.restoreGState()
            }
            if i < top { occlusion(c, 0, Y[i], R[i], seed: d.seed + 1 + i, ux: 0, uy: Y[i + 1] + R[i + 1] - 1, ur: R[i + 1] * 0.9, pal) }
        }
        // Голова: шарф, лицо, нос, шапка (в единицах макета вокруг центра головы).
        c.saveGState(); c.translateBy(x: 0, y: Y[top]); c.scaleBy(x: kH, y: kH)
        scarf(c, yN: 9.2 - 1.5, rw: 9.2, colors: scarfColors(d.scarf))
        coal(c, -1.8, -2.6, 1.7, seed: 4); coal(c, 4.4, -2.9, 1.35, seed: 5)
        for i in 0..<5 {
            let a = 0.45 + Double(i) * 0.55
            coal(c, 1.4 + cos(a) * 5.2, 0.4 + sin(a) * 4.4, 0.75 + Double(i % 2) * 0.2, seed: 6 + i)
        }
        carrot(c, 2.6, -0.2, len: 12, ang: 0.1)
        switch d.hat {
        case .bucket: bucket(c, y: -9.2 + 3.2, pal)
        case .beanie: beanie(c, y: -9.2 + 4.6, colors: scarfColors(d.scarf), pal)
        case .none: break
        }
        c.restoreGState()
    }

    // MARK: Ёлка

    /// Ярусы ёлки: низ яруса, полуширина, высота (единицы макета).
    static let treeTiers: [(Double, Double, Double)] = [(-14, 34, 30), (-35, 28, 26), (-54, 22, 22), (-71, 16, 19), (-85, 10.5, 15)]
    package static let treeLightColors: [UInt32] = [0xFFC14D, 0xFF5E5E, 0x6EC1FF, 0xFFE08A, 0xFF8A4D, 0x9BE07A]
    /// Масштаб ёлки относительно макета.
    package static func treeUnit(_ d: WinterDecor) -> Double { d.scale * WinterConstants.treeHeight / 110 }

    package static func treeBounds(_ d: WinterDecor) -> CGRect {
        let k = treeUnit(d)
        return CGRect(x: -42 * k, y: -118 * k, width: 84 * k, height: 126 * k)
    }

    static func tierPath(_ by: Double, _ hw: Double, _ hh: Double) -> (CGPath, Int) {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: by - hh))
        p.addQuadCurve(to: CGPoint(x: -hw, y: by + 2), control: CGPoint(x: -hw * 0.42, y: by - hh * 0.38))
        let k = max(4, Int((hw / 5).rounded()))
        for i in 0..<k {
            let x0 = -hw + 2 * hw * Double(i) / Double(k), x1 = -hw + 2 * hw * Double(i + 1) / Double(k)
            p.addQuadCurve(to: CGPoint(x: x1, y: by + (i % 2 == 1 ? 2 : 3.2) * (1 - abs(x1) / hw * 0.3)), control: CGPoint(x: (x0 + x1) / 2, y: by - 2.6))
        }
        p.addQuadCurve(to: CGPoint(x: 0, y: by - hh), control: CGPoint(x: hw * 0.42, y: by - hh * 0.38))
        p.closeSubpath()
        return (p, k)
    }

    /// Ёлка без огоньков (их рисуют отдельные слои) — ствол, ярусы, снег на лапах, провод и звезда. Начало — точка опоры.
    package static func drawTree(_ c: CGContext, _ d: WinterDecor, _ pal: WinterPalette) {
        let k = treeUnit(d)
        c.saveGState(); c.scaleBy(x: k, y: k)
        contact(c, 3, 0, rx: 36, ry: 7, pal, a: 0.45)
        let trunk = CGPath(rect: CGRect(x: -4, y: -14, width: 8, height: 14.5), transform: nil)
        fillLinear(c, trunk, from: CGPoint(x: -4, y: 0), to: CGPoint(x: 4, y: 0), [(0, rgb(0x4A3022)), (0.4, rgb(0x7A5238)), (1, rgb(0x3B261A))])
        for (by, hw, hh) in treeTiers {
            let (path, n) = tierPath(by, hw, hh)
            fillLinear(c, path, from: CGPoint(x: -hw, y: 0), to: CGPoint(x: hw, y: 0), [(0, rgb(0x1F4F35)), (0.3, rgb(0x3F8758)), (0.6, rgb(0x2A6243)), (1, rgb(0x123323))])
            c.saveGState(); c.addPath(path); c.clip()
            c.drawLinearGradient(gradient([(0, CGColor(srgbRed: 4 / 255, green: 18 / 255, blue: 10 / 255, alpha: 0.45)), (0.45, CGColor(srgbRed: 4 / 255, green: 18 / 255, blue: 10 / 255, alpha: 0))]),
                                 start: CGPoint(x: 0, y: by - hh), end: CGPoint(x: 0, y: by), options: [])
            c.setStrokeColor(CGColor(srgbRed: 8 / 255, green: 30 / 255, blue: 18 / 255, alpha: 0.35)); c.setLineWidth(0.7)
            for i in 1..<n { let ex = -hw + 2 * hw * Double(i) / Double(n); c.move(to: CGPoint(x: ex * 0.15, y: by - hh * 0.55)); c.addLine(to: CGPoint(x: ex * 0.92, y: by)) }
            c.strokePath()
            c.setStrokeColor(CGColor(srgbRed: 140 / 255, green: 210 / 255, blue: 160 / 255, alpha: 0.18))
            for i in stride(from: 1, to: n, by: 2) { let ex = -hw + 2 * hw * Double(i) / Double(n); c.move(to: CGPoint(x: ex * 0.2, y: by - hh * 0.5)); c.addLine(to: CGPoint(x: ex * 0.85, y: by - 1.5)) }
            c.strokePath()
            c.restoreGState()
            // Снег на лапах.
            for i in 0..<n {
                if (i * 7 + Int(hw)) % 3 == 2 { continue }
                let x0 = -hw + 2 * hw * Double(i) / Double(n) + 1.2, x1 = -hw + 2 * hw * Double(i + 1) / Double(n) - 1.2, mx = (x0 + x1) / 2
                let yy = by + (i % 2 == 1 ? 0.6 : 1.4) * (1 - abs(mx) / hw * 0.3), hh2 = 2.6 + Double((i * 5 + Int(hw)) % 3)
                let s = CGMutablePath()
                s.move(to: CGPoint(x: x0, y: yy))
                s.addQuadCurve(to: CGPoint(x: x1, y: yy - 0.4), control: CGPoint(x: mx - 1, y: yy - hh2 * 1.5))
                s.addQuadCurve(to: CGPoint(x: mx, y: yy + 1.2), control: CGPoint(x: x1 + 0.6, y: yy + 1.6))
                s.addQuadCurve(to: CGPoint(x: x0, y: yy), control: CGPoint(x: x0 - 0.6, y: yy + 1.8))
                fillLinear(c, s, from: CGPoint(x: 0, y: yy - hh2), to: CGPoint(x: 0, y: yy + 1.5), [(0, pal.top), (1, pal.shade)])
            }
        }
        // Провод гирлянды.
        c.setStrokeColor(CGColor(srgbRed: 30 / 255, green: 40 / 255, blue: 30 / 255, alpha: 0.55)); c.setLineWidth(0.6)
        for (by, hw, hh) in treeTiers {
            let y = by - hh * 0.42, w = hw * 0.78
            c.move(to: CGPoint(x: -w, y: y - 3)); c.addQuadCurve(to: CGPoint(x: w, y: y - 3), control: CGPoint(x: 0, y: y + 5))
        }
        c.strokePath()
        // Лампочки (тело; свечение — слоями).
        for l in treeLightPoints(scale: 1) {
            c.setFillColor(rgb(l.color)); c.fillEllipse(in: CGRect(x: l.x - 1.6, y: l.y + 0.6 - 1.6, width: 3.2, height: 3.2))
            c.setFillColor(CGColor(gray: 1, alpha: 0.85)); c.fillEllipse(in: CGRect(x: l.x - 0.4 - 0.6, y: l.y + 0.2 - 0.6, width: 1.2, height: 1.2))
        }
        // Звезда.
        let sy = treeStarY
        let star = CGMutablePath()
        for i in 0..<10 {
            let a = -Double.pi / 2 + Double(i) * .pi / 5, rr = i % 2 == 1 ? 2.6 : 6.2
            let p = CGPoint(x: cos(a) * rr, y: sy + sin(a) * rr)
            if i == 0 { star.move(to: p) } else { star.addLine(to: p) }
        }
        star.closeSubpath()
        fillRadial(c, star, from: CGPoint(x: -1, y: sy - 1.5), 0, to: CGPoint(x: 0, y: sy), 6.5, [(0, rgb(0xFFF6C8)), (0.5, rgb(0xFFC93D)), (1, rgb(0xD88A12))])
        c.restoreGState()
    }

    static let treeStarY = -85.0 - 15 - 4

    /// Огоньки ёлки в единицах макета × `scale`: точка и цвет (как `pts` в `drawTree`).
    package static func treeLightPoints(scale k: Double) -> [(x: Double, y: Double, color: UInt32, i: Int)] {
        var out: [(Double, Double, UInt32, Int)] = []
        for (ti, (by, hw, hh)) in treeTiers.enumerated() {
            let y = by - hh * 0.42, w = hw * 0.78
            let m = max(2, Int((w / 7).rounded()))
            for i in 0...m {
                let u = Double(i) / Double(m)
                let py = (1 - u) * (1 - u) * (y - 3) + 2 * (1 - u) * u * (y + 5) + u * u * (y - 3)
                let idx = ti * 5 + i
                out.append((WinterMath.lerp(-w, w, u) * k, py * k, treeLightColors[idx % treeLightColors.count], idx))
            }
        }
        return out
    }

    /// Звезда: центр свечения в единицах макета × scale.
    package static func treeStar(scale k: Double) -> CGPoint { CGPoint(x: 0, y: treeStarY * k) }
}
