import CoreGraphics
import Foundation

/// Зимние обои (этап 7): восемь своих картин, рисуются процедурно под размер экрана — без готовых картинок.
/// Ставятся только по явному действию пользователя (`WinterWallpaperManager`).
package enum WinterWallpaper: String, CaseIterable, Sendable, Identifiable {
    case nightForest, morningAfter, aurora, duskPines, village, moonMountains, frozenLake, blizzard

    package var id: String { rawValue }

    package var title: String {
        switch self {
        case .nightForest: return L("Ночная опушка")
        case .morningAfter: return L("Утро после снегопада")
        case .aurora: return L("Северное сияние")
        case .duskPines: return L("Сумерки в ельнике")
        case .village: return L("Огни деревни")
        case .moonMountains: return L("Горы и луна")
        case .frozenLake: return L("Замёрзшее озеро")
        case .blizzard: return L("Метель")
        }
    }

    package var dark: Bool { ![.morningAfter, .blizzard].contains(self) }

    private var seed: Double { Double(WinterWallpaper.allCases.firstIndex(of: self)! * 7919 + 101) }

    /// Картина в пикселях `width × height`. Детерминирована: тот же размер — та же картинка.
    package func render(width: Int, height: Int) -> CGImage? {
        WinterBitmap.make(width: Double(width), height: Double(height), scale: 1) { c in
            var p = WPPainter(c: c, W: Double(width), H: Double(height), rng: WinterRandom(seed: seed))
            switch self {
            case .nightForest: p.nightForest()
            case .morningAfter: p.morningAfter()
            case .aurora: p.aurora()
            case .duskPines: p.duskPines()
            case .village: p.village()
            case .moonMountains: p.moonMountains()
            case .frozenLake: p.frozenLake()
            case .blizzard: p.blizzard()
            }
        }
    }
}

/// Кисти обоев. Координаты в пикселях, y вниз; `u` — тысячная доля высоты (размеры не зависят от разрешения).
struct WPPainter {
    let c: CGContext
    let W: Double, H: Double
    var rng: WinterRandom
    var u: Double { H / 1000 }

    init(c: CGContext, W: Double, H: Double, rng: WinterRandom) { self.c = c; self.W = W; self.H = H; self.rng = rng }

    mutating func r(_ a: Double, _ b: Double) -> Double { a + (b - a) * rng.next() }

    // MARK: Кисти

    func sky(_ stops: [(UInt32, Double)], from y0: Double = 0, to y1: Double? = nil) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map { rgb($0.0) } as CFArray, locations: stops.map { CGFloat($0.1) })!
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: y0), end: CGPoint(x: 0, y: y1 ?? H), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    func glow(_ x: Double, _ y: Double, _ radius: Double, _ hex: UInt32, _ a: Double) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(hex, a), rgb(hex, a * 0.35), rgb(hex, 0)] as CFArray, locations: [0, 0.35, 1])!
        c.drawRadialGradient(g, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: radius, options: [])
    }

    mutating func stars(_ n: Int, maxY: Double, _ a: Double = 0.9) {
        for _ in 0..<n {
            let x = r(0, W), y = pow(rng.next(), 1.6) * maxY, s = r(0.6, 1.9) * u, k = r(0.3, 1)
            c.setFillColor(rgb(0xF4F8FF, a * k * (1 - y / maxY * 0.6)))
            c.fillEllipse(in: CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s))
            if k > 0.94 { glow(x, y, s * 5, 0xCFE2FF, 0.35 * a) }
        }
    }

    func moon(_ x: Double, _ y: Double, _ radius: Double, glowHex: UInt32 = 0xCFE0FF) {
        glow(x, y, radius * 7, glowHex, 0.22)
        glow(x, y, radius * 2.4, glowHex, 0.35)
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(0xFFFDF4), rgb(0xE9E7DA)] as CFArray, locations: [0, 1])!
        c.saveGState()
        c.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)); c.clip()
        c.drawRadialGradient(g, startCenter: CGPoint(x: x - radius * 0.3, y: y - radius * 0.3), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: radius * 1.1, options: [])
        c.setFillColor(rgb(0xC9C6B8, 0.35))
        for (dx, dy, rr) in [(0.3, 0.1, 0.22), (-0.25, 0.35, 0.14), (-0.1, -0.35, 0.1), (0.42, -0.3, 0.08)] {
            c.fillEllipse(in: CGRect(x: x + dx * radius - rr * radius, y: y + dy * radius - rr * radius, width: rr * radius * 2, height: rr * radius * 2))
        }
        c.restoreGState()
    }

    /// Гребень: сумма гладких случайных волн. `base` — средняя высота, `amp` — размах, `rough` — сколько мелких зубцов.
    mutating func ridge(base: Double, amp: Double, rough: Double, step: Double = 6) -> [CGPoint] {
        var octaves: [(Double, Double, Double)] = []
        var a = 1.0, f = 1.6 / W
        for _ in 0..<5 { octaves.append((a, f, r(0, 2 * .pi))); a *= rough; f *= 2.1 }
        let norm = octaves.reduce(0) { $0 + $1.0 }
        var pts: [CGPoint] = []
        let dx = step * u
        var x = -dx
        while x < W + 2 * dx {
            var y = 0.0
            for (a, f, ph) in octaves { y += a * sin(x * f * 2 * .pi + ph) }
            pts.append(CGPoint(x: x, y: base - amp * y / norm))
            x += dx
        }
        return pts
    }

    func fillBelow(_ pts: [CGPoint], _ top: UInt32, _ bottom: UInt32, topA: Double = 1, bottomA: Double = 1) {
        guard let first = pts.first, let last = pts.last else { return }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: first.x, y: H + 2))
        for p in pts { path.addLine(to: p) }  // addLines(between:) начал бы новый контур — заливка закрылась бы наискось
        path.addLine(to: CGPoint(x: last.x, y: H + 2)); path.closeSubpath()
        let minY = pts.map(\.y).min() ?? 0
        c.saveGState(); c.addPath(path); c.clip()
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(top, topA), rgb(bottom, bottomA)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: minY), end: CGPoint(x: 0, y: H), options: [])
        c.restoreGState()
    }

    /// Сугроб переднего плана: мягкий градиент и светлая кромка.
    mutating func drift(base: Double, amp: Double, _ top: UInt32, _ bottom: UInt32, rim: UInt32, rimA: Double = 0.8) {
        let pts = ridge(base: base, amp: amp, rough: 0.35, step: 8)
        fillBelow(pts, top, bottom)
        let rimPath = CGMutablePath(); rimPath.addLines(between: pts)
        c.saveGState()
        c.setLineCap(.round); c.setLineJoin(.round)
        c.setStrokeColor(rgb(rim, rimA * 0.35)); c.setLineWidth(5 * u); c.addPath(rimPath); c.strokePath()
        c.setStrokeColor(rgb(rim, rimA)); c.setLineWidth(1.6 * u); c.addPath(rimPath); c.strokePath()
        c.restoreGState()
    }

    /// Ель: ярусы-треугольники с провисшими ветками, на ярусах снег.
    mutating func pine(_ x: Double, _ baseY: Double, _ h: Double, _ col: UInt32, snow: UInt32?, snowA: Double = 0.95) {
        let tiers = 5 + Int(rng.next() * 3)
        let w = h * r(0.36, 0.46)
        c.setFillColor(rgb(col))
        c.fill(CGRect(x: x - h * 0.02, y: baseY - h * 0.12, width: h * 0.04, height: h * 0.12))
        for i in 0..<tiers {
            let t0 = Double(i) / Double(tiers), t1 = Double(i + 1) / Double(tiers)
            let top = baseY - h + h * 0.92 * t0 * 0.95, bot = baseY - h * 0.1 - (1 - t1) * h * 0.86 * 0.2
            let half = w * (0.18 + 0.82 * pow(t1, 0.9)) * 0.5
            let tierTop = top - (i == 0 ? h * 0.06 : 0)
            let tierBot = min(bot, baseY - h * 0.1 - (Double(tiers - 1 - i)) * h * 0.86 / Double(tiers))
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x, y: tierTop))
            path.addQuadCurve(to: CGPoint(x: x + half, y: tierBot), control: CGPoint(x: x + half * 0.45, y: tierTop + (tierBot - tierTop) * 0.65))
            path.addQuadCurve(to: CGPoint(x: x - half, y: tierBot), control: CGPoint(x: x, y: tierBot - h * 0.05))
            path.addQuadCurve(to: CGPoint(x: x, y: tierTop), control: CGPoint(x: x - half * 0.45, y: tierTop + (tierBot - tierTop) * 0.65))
            c.setFillColor(rgb(col)); c.addPath(path); c.fillPath()
            if let snow {
                let s = CGMutablePath(), sh = (tierBot - tierTop) * 0.42
                s.move(to: CGPoint(x: x, y: tierTop + 0.5))
                s.addQuadCurve(to: CGPoint(x: x + half * 0.78, y: tierBot - sh * 0.15), control: CGPoint(x: x + half * 0.42, y: tierTop + (tierBot - tierTop) * 0.55))
                s.addQuadCurve(to: CGPoint(x: x - half * 0.7, y: tierBot - sh * 0.25), control: CGPoint(x: x, y: tierBot - sh * 1.1))
                s.addQuadCurve(to: CGPoint(x: x, y: tierTop + 0.5), control: CGPoint(x: x - half * 0.4, y: tierTop + (tierBot - tierTop) * 0.55))
                c.setFillColor(rgb(snow, snowA)); c.addPath(s); c.fillPath()
            }
        }
    }

    /// Ряд елей по гребню `pts`.
    mutating func forest(_ pts: [CGPoint], count: Int, h: ClosedRange<Double>, _ col: UInt32, snow: UInt32?, snowA: Double = 0.95, sink: Double = 6) {
        var items: [(Double, Double)] = []
        for _ in 0..<count { items.append((r(-20, W + 20), r(h.lowerBound, h.upperBound) * u)) }
        for (x, hh) in items.sorted(by: { $0.1 < $1.1 }) {
            let y = yAt(pts, x) + sink * u
            pine(x, y, hh, col, snow: snow, snowA: snowA)
        }
    }

    func yAt(_ pts: [CGPoint], _ x: Double) -> Double {
        guard let i = pts.firstIndex(where: { $0.x >= x }), i > 0 else { return pts.first.map { Double($0.y) } ?? H }
        let a = pts[i - 1], b = pts[i], t = (x - a.x) / max(1e-9, b.x - a.x)
        return a.y + (b.y - a.y) * t
    }

    func fog(_ y: Double, _ h: Double, _ hex: UInt32, _ a: Double) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(hex, 0), rgb(hex, a), rgb(hex, 0)] as CFArray, locations: [0, 0.5, 1])!
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: y - h / 2), end: CGPoint(x: 0, y: y + h / 2), options: [])
    }

    mutating func snowfall(_ n: Int, size: ClosedRange<Double>, _ a: Double, streak: Double = 0) {
        c.saveGState()
        c.setLineCap(.round)
        for _ in 0..<n {
            let x = r(0, W), y = r(0, H), s = r(size.lowerBound, size.upperBound) * u, k = r(0.35, 1)
            if streak > 0 {
                c.setStrokeColor(rgb(0xFFFFFF, a * k)); c.setLineWidth(s)
                c.move(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: x + streak * u * k * 0.8, y: y + streak * u * k * 0.35)); c.strokePath()
            } else {
                c.setFillColor(rgb(0xFFFFFF, a * k))
                c.fillEllipse(in: CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s))
            }
        }
        c.restoreGState()
    }

    /// Избушка: стены, крыша под снегом, тёплые окна и свет на снег.
    mutating func house(_ x: Double, _ baseY: Double, _ w: Double, wall: UInt32, roof: UInt32) {
        let h = w * 0.62, rh = w * 0.42
        glow(x, baseY - h * 0.4, w * 1.6, 0xFFB15C, 0.22)
        c.setFillColor(rgb(wall)); c.fill(CGRect(x: x - w / 2, y: baseY - h, width: w, height: h))
        let roofPath = CGMutablePath()
        roofPath.move(to: CGPoint(x: x - w * 0.62, y: baseY - h + 2))
        roofPath.addLine(to: CGPoint(x: x, y: baseY - h - rh)); roofPath.addLine(to: CGPoint(x: x + w * 0.62, y: baseY - h + 2)); roofPath.closeSubpath()
        c.setFillColor(rgb(roof)); c.addPath(roofPath); c.fillPath()
        let snowPath = CGMutablePath()
        snowPath.move(to: CGPoint(x: x - w * 0.66, y: baseY - h + 3))
        snowPath.addLine(to: CGPoint(x: x, y: baseY - h - rh - 3 * u)); snowPath.addLine(to: CGPoint(x: x + w * 0.66, y: baseY - h + 3))
        snowPath.addQuadCurve(to: CGPoint(x: x - w * 0.66, y: baseY - h + 3), control: CGPoint(x: x, y: baseY - h - rh * 0.55))
        c.setFillColor(rgb(0xEEF4FB)); c.addPath(snowPath); c.fillPath()
        let ww = w * 0.16
        for dx in [-0.22, 0.22] where rng.next() < 0.85 {
            let wr = CGRect(x: x + dx * w - ww / 2, y: baseY - h * 0.68, width: ww, height: ww * 1.1)
            glow(wr.midX, wr.midY, ww * 2.2, 0xFFC373, 0.55)
            c.setFillColor(rgb(0xFFD58A)); c.fill(wr)
            c.setFillColor(rgb(wall, 0.9)); c.fill(CGRect(x: wr.midX - ww * 0.05, y: wr.minY, width: ww * 0.1, height: wr.height))
        }
        c.setFillColor(rgb(roof)); c.fill(CGRect(x: x + w * 0.22, y: baseY - h - rh * 0.75, width: w * 0.1, height: rh * 0.45))
    }

    // MARK: Картины

    mutating func nightForest() {
        sky([(0x081224, 0), (0x13254A, 0.55), (0x2A4370, 1)])
        stars(Int(W * H / 9000), maxY: H * 0.6)
        moon(W * 0.76, H * 0.2, 46 * u)
        let far = ridge(base: H * 0.64, amp: 60 * u, rough: 0.45)
        fillBelow(far, 0x2B436C, 0x22385C)
        forest(far, count: Int(W / (14 * u)), h: 50...95, 0x1C2F50, snow: 0x7E96BE, snowA: 0.5)
        fog(H * 0.7, 120 * u, 0x5C77A4, 0.25)
        let mid = ridge(base: H * 0.78, amp: 40 * u, rough: 0.4)
        fillBelow(mid, 0xB9CBE4, 0x8FA6C9)
        forest(mid, count: Int(W / (60 * u)), h: 140...230, 0x142640, snow: 0xD7E4F4)
        drift(base: H * 0.9, amp: 26 * u, 0xEAF1FA, 0xA9BEDC, rim: 0xFFFFFF)
        snowfall(Int(W * H / 14000), size: 1.2...3.2, 0.7)
    }

    mutating func morningAfter() {
        sky([(0x9FC0E4, 0), (0xD8E5F2, 0.55), (0xF6E7DE, 0.8), (0xFBEBDD, 1)])
        glow(W * 0.28, H * 0.62, 420 * u, 0xFFE4C2, 0.55)
        glow(W * 0.28, H * 0.62, 70 * u, 0xFFF6E8, 0.9)
        let far = ridge(base: H * 0.62, amp: 50 * u, rough: 0.5)
        fillBelow(far, 0xC6D5E8, 0xB8C9E0)
        forest(far, count: Int(W / (22 * u)), h: 40...75, 0x8FA4C2, snow: 0xF2F6FB, snowA: 0.8)
        let mid = ridge(base: H * 0.74, amp: 36 * u, rough: 0.45)
        fillBelow(mid, 0xF4F7FB, 0xD8E3F0)
        forest(mid, count: Int(W / (110 * u)), h: 150...240, 0x3C5872, snow: 0xFFFFFF)
        drift(base: H * 0.88, amp: 30 * u, 0xFFFFFF, 0xD4DEEC, rim: 0xFFFFFF, rimA: 0.9)
        snowfall(Int(W * H / 40000), size: 1...2.4, 0.8)
    }

    mutating func aurora() {
        sky([(0x04101C, 0), (0x0B2634, 0.5), (0x164056, 1)])
        stars(Int(W * H / 8000), maxY: H * 0.65)
        // Занавеси сияния: тонкие вертикальные пряди вдоль двух волн, ярче у нижнего края.
        c.saveGState()
        c.setBlendMode(.plusLighter)
        for (band, (hex, top, len, amp, f)) in [(0x5CF2A8 as UInt32, 0.12, 0.32, 0.08, 1.3), (0x8F7CFF, 0.06, 0.22, 0.06, 2.1), (0x5CF2C8, 0.22, 0.2, 0.05, 2.7)].enumerated() {
            let ph = r(0, 2 * .pi)
            var x = 0.0
            while x < W {
                let t = x / W
                let y0 = H * (top + amp * sin(t * f * 2 * .pi + ph) + 0.03 * sin(t * 13 + ph))
                // Лучи разной длины: мелкая рябь поверх плавной волны, низ занавеса ярче и мягко гаснет.
                let ray = 0.75 + 0.25 * sin(t * 90 + ph) * sin(t * 37 + ph * 3) + r(-0.08, 0.08)
                let l = H * len * (0.6 + 0.4 * sin(t * 7 + ph * 2 + Double(band))) * ray
                let a = 0.13 * (0.35 + 0.65 * pow(sin(t * .pi), 0.6)) * r(0.55, 1) * (0.6 + 0.4 * ray)
                let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(hex, 0), rgb(hex, a * 0.45), rgb(hex, a), rgb(hex, 0)] as CFArray, locations: [0, 0.6, 0.9, 1])!
                c.saveGState()
                c.clip(to: CGRect(x: x, y: y0, width: 3.2 * u, height: l))
                c.drawLinearGradient(g, start: CGPoint(x: 0, y: y0), end: CGPoint(x: 0, y: y0 + l), options: [])
                c.restoreGState()
                x += 2.4 * u
            }
        }
        c.restoreGState()
        glow(W * 0.5, H * 0.35, W * 0.6, 0x3FBF8F, 0.08)
        let far = ridge(base: H * 0.66, amp: 110 * u, rough: 0.55, step: 4)
        fillBelow(far, 0x2E5466, 0x1B3442)
        let mid = ridge(base: H * 0.8, amp: 30 * u, rough: 0.4)
        fillBelow(mid, 0xA8D2CF, 0x6F9AA6)
        forest(mid, count: Int(W / (70 * u)), h: 120...200, 0x0C2027, snow: 0xBFE6DD, snowA: 0.8)
        drift(base: H * 0.91, amp: 22 * u, 0xD9F0EC, 0x86B3B6, rim: 0xE8FFF8)
    }

    mutating func duskPines() {
        sky([(0x2B2350, 0), (0x6A4A7A, 0.45), (0xD9877A, 0.75), (0xF2B98A, 1)], to: H * 0.7)
        glow(W * 0.62, H * 0.66, 360 * u, 0xFFC28A, 0.5)
        stars(Int(W * H / 40000), maxY: H * 0.25, 0.6)
        for (i, (base, amp, col, snow, n, hmin, hmax)) in [(0.6, 30.0, 0x5B4672 as UInt32, 0x8F7AA6 as UInt32, 26.0, 60.0, 110.0), (0.7, 40, 0x3C2F55, 0x9C8FB8, 40, 100, 170), (0.82, 35, 0x221B36, 0xC9C3DE, 80, 170, 280)].enumerated() {
            let pts = ridge(base: H * base, amp: amp * u, rough: 0.4)
            fillBelow(pts, i == 2 ? 0xE6E0F0 : col, i == 2 ? 0xB3A9CF : col)
            forest(pts, count: Int(W / (n * u)), h: hmin...hmax, col, snow: snow, snowA: 0.7)
            fog(H * (base + 0.03), 90 * u, 0xF0B7A0, 0.18 - Double(i) * 0.05)
        }
        drift(base: H * 0.93, amp: 18 * u, 0xEDE8F5, 0xB2A8CC, rim: 0xFFFFFF)
        snowfall(Int(W * H / 30000), size: 1...2.6, 0.55)
    }

    mutating func village() {
        sky([(0x0B1630, 0), (0x1D2F57, 0.6), (0x34497A, 1)])
        stars(Int(W * H / 11000), maxY: H * 0.55)
        moon(W * 0.18, H * 0.17, 34 * u, glowHex: 0xE6E2FF)
        let far = ridge(base: H * 0.6, amp: 55 * u, rough: 0.45)
        fillBelow(far, 0x2C4170, 0x223660)
        forest(far, count: Int(W / (18 * u)), h: 45...85, 0x1B2D52, snow: 0x7D93BD, snowA: 0.5)
        let hill = ridge(base: H * 0.76, amp: 45 * u, rough: 0.35)
        fillBelow(hill, 0xC4D2EA, 0x8EA3CB)
        // Избушки по склону, у каждой тёплые окна.
        let n = max(4, Int(W / (260 * u)))
        for i in 0..<n {
            let x = W * (Double(i) + r(0.25, 0.75)) / Double(n)
            house(x, yAt(hill, x) + 8 * u, r(70, 110) * u, wall: 0x4A3A3A, roof: 0x5E2F2F)
        }
        forest(hill, count: Int(W / (140 * u)), h: 120...210, 0x152842, snow: 0xDCE6F4, sink: 14)
        drift(base: H * 0.92, amp: 22 * u, 0xEDF2FA, 0xA9BBDA, rim: 0xFFFFFF)
        snowfall(Int(W * H / 12000), size: 1.2...3, 0.75)
    }

    mutating func moonMountains() {
        sky([(0x060E1E, 0), (0x142848, 0.6), (0x2C4A72, 1)])
        stars(Int(W * H / 7000), maxY: H * 0.5)
        moon(W * 0.64, H * 0.24, 70 * u)
        // Хребет: острые пики, освещённые склоны светлее.
        let peaks = ridge(base: H * 0.5, amp: 170 * u, rough: 0.62, step: 3)
        fillBelow(peaks, 0x8FA7CB, 0x4B6488)
        c.saveGState()
        for i in 1..<peaks.count {
            let a = peaks[i - 1], b = peaks[i]
            if b.y < a.y {
                c.setStrokeColor(rgb(0xEAF2FF, 0.35)); c.setLineWidth(1.2 * u)
                c.move(to: a); c.addLine(to: CGPoint(x: b.x, y: b.y + (H * 0.62 - b.y) * 0.5)); c.strokePath()
            }
        }
        c.restoreGState()
        let rim = CGMutablePath(); rim.addLines(between: peaks)
        c.setStrokeColor(rgb(0xF5F9FF, 0.7)); c.setLineWidth(1.4 * u); c.addPath(rim); c.strokePath()
        fog(H * 0.66, 160 * u, 0x9DB4D6, 0.35)
        let mid = ridge(base: H * 0.8, amp: 35 * u, rough: 0.4)
        fillBelow(mid, 0xC7D6EC, 0x8DA3C7)
        forest(mid, count: Int(W / (90 * u)), h: 110...190, 0x13253F, snow: 0xD9E5F5)
        drift(base: H * 0.92, amp: 20 * u, 0xEEF3FB, 0xA7BAD8, rim: 0xFFFFFF)
    }

    mutating func frozenLake() {
        sky([(0x1A2A4E, 0), (0x4D5F8C, 0.5), (0xA9A9C9, 1)], to: H * 0.62)
        glow(W * 0.45, H * 0.6, 300 * u, 0xF3D0C8, 0.35)
        stars(Int(W * H / 30000), maxY: H * 0.3, 0.6)
        let shore = H * 0.62
        let far = ridge(base: shore - 20 * u, amp: 40 * u, rough: 0.45)
        fillBelow(far, 0x3E4E78, 0x34436A)
        let treeRng = rng
        forest(far, count: Int(W / (30 * u)), h: 70...150, 0x1F2C4C, snow: 0xB8C4DE, snowA: 0.7)
        // Лёд: отражение неба и берега, гладкий блик.
        c.saveGState()
        c.clip(to: CGRect(x: 0, y: shore, width: W, height: H - shore))
        sky([(0xA4A8C8, 0), (0x55658F, 0.5), (0x2A3A60, 1)], from: shore, to: H)
        c.translateBy(x: 0, y: shore * 2); c.scaleBy(x: 1, y: -1)
        c.setAlpha(0.35)
        var mirror = WPPainter(c: c, W: W, H: H, rng: treeRng)
        mirror.forest(far, count: Int(W / (30 * u)), h: 70...150, 0x1F2C4C, snow: nil)
        c.restoreGState()
        fog(shore + 6 * u, 40 * u, 0xE6E6F4, 0.45)
        c.setStrokeColor(rgb(0xFFFFFF, 0.18)); c.setLineWidth(1 * u)
        for _ in 0..<Int(W / (120 * u)) {
            let y = r(shore + 30 * u, H * 0.85), x = r(0, W), l = r(60, 220) * u
            c.move(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: x + l, y: y + r(-4, 4) * u)); c.strokePath()
        }
        drift(base: H * 0.93, amp: 18 * u, 0xF1F3FA, 0xB6BED8, rim: 0xFFFFFF)
        snowfall(Int(W * H / 40000), size: 1...2.2, 0.6)
    }

    mutating func blizzard() {
        sky([(0x8496AE, 0), (0xB2BFCF, 0.5), (0xD8DFE8, 1)])
        for (base, amp, col, a) in [(0.6, 30.0, 0x9AA9BE as UInt32, 0.6), (0.7, 35, 0x7D8EA6, 0.75), (0.82, 30, 0x5E7088, 0.9)] {
            let pts = ridge(base: H * base, amp: amp * u, rough: 0.4)
            c.saveGState(); c.setAlpha(a)
            forest(pts, count: Int(W / (45 * u)), h: 90...200, col, snow: 0xE9EEF4, snowA: 0.6, sink: 30)
            c.restoreGState()
            fog(H * base, 200 * u, 0xD6DDE6, 0.55)
        }
        drift(base: H * 0.9, amp: 30 * u, 0xF3F6FA, 0xC9D3E0, rim: 0xFFFFFF)
        snowfall(Int(W * H / 2500), size: 1...3.4, 0.75, streak: 14)
        snowfall(Int(W * H / 30000), size: 4...8, 0.5)
    }
}
