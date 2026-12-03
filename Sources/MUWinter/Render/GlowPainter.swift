import CoreGraphics
import Foundation

// Сияющие звери из света (перенос `buildGlowPart` / `drawGlowPart` / `drawFox` / `drawDeer` / `drawOwl` из макета v6).
// Часть тела готовится один раз: маска силуэта → «туманность» N (мягкий свет внутри), волоски света A и B
// (в кадре мерцают попеременно), ореол H (уменьшенная копия = размытие без фильтров), на светлой теме — белая аура.
// В кадре части только поворачиваются и масштабируются; ноги — светящиеся «кости» с суставами по шагу.

/// Разбор `d` из SVG: M, L, C, Q, Z с абсолютными координатами (так записаны формы в макете).
package enum SVGPath {
    package static func parse(_ d: String) -> CGPath {
        let p = CGMutablePath()
        var nums: [Double] = []
        var cmd: Character = " "
        func flush() {
            switch cmd {
            case "M": if nums.count >= 2 { p.move(to: CGPoint(x: nums[0], y: nums[1])); var i = 2; while i + 1 < nums.count { p.addLine(to: CGPoint(x: nums[i], y: nums[i + 1])); i += 2 } }
            case "L": var i = 0; while i + 1 < nums.count { p.addLine(to: CGPoint(x: nums[i], y: nums[i + 1])); i += 2 }
            case "C": var i = 0; while i + 5 < nums.count {
                p.addCurve(to: CGPoint(x: nums[i + 4], y: nums[i + 5]), control1: CGPoint(x: nums[i], y: nums[i + 1]), control2: CGPoint(x: nums[i + 2], y: nums[i + 3])); i += 6 }
            case "Q": var i = 0; while i + 3 < nums.count { p.addQuadCurve(to: CGPoint(x: nums[i + 2], y: nums[i + 3]), control: CGPoint(x: nums[i], y: nums[i + 1])); i += 4 }
            case "Z": p.closeSubpath()
            default: break
            }
            nums = []
        }
        var tok = ""
        func endNumber() { if let v = Double(tok) { nums.append(v) }; tok = "" }
        for ch in d {
            if "MLCQZ".contains(ch) { endNumber(); flush(); cmd = ch; if ch == "Z" { flush() } }
            else if ch == "," || ch == " " { endNumber() }
            else if ch == "-" { if !tok.isEmpty && tok.last != "e" { endNumber() }; tok.append(ch) }
            else if ch == "." { if tok.contains(".") { endNumber() }; tok.append(ch) }
            else { tok.append(ch) }
        }
        endNumber(); flush()
        return p
    }
}

/// Куда рисуется зверь из света: в битмап (`CGContext`, подготовка и проверки) или в список слоёв (`GlowRecorder`):
/// на экране зверь — слои Core Animation, кадр собирает GPU, процессор только двигает их.
package protocol GlowSurface: AnyObject {
    func saveGState()
    func restoreGState()
    func translateBy(x: CGFloat, y: CGFloat)
    func rotate(by angle: CGFloat)
    func scaleBy(x: CGFloat, y: CGFloat)
    func concatenate(_ transform: CGAffineTransform)
    /// Картинка в прямоугольнике (единицы текущей системы, y вниз).
    func glowImage(_ img: CGImage, _ r: CGRect, alpha: Double, blend: CGBlendMode)
    /// Линия света (скруглённая).
    func glowStroke(_ path: CGPath, width: Double, color: CGColor, blend: CGBlendMode)
}

extension CGContext: GlowSurface {
    package func glowImage(_ img: CGImage, _ r: CGRect, alpha: Double, blend: CGBlendMode) {
        guard alpha > 0.002 else { return }
        saveGState()
        setBlendMode(blend); setAlpha(alpha); interpolationQuality = .low
        Fur.drawYDown(self, img, r)
        restoreGState()
    }

    package func glowStroke(_ path: CGPath, width: Double, color: CGColor, blend: CGBlendMode) {
        saveGState()
        setBlendMode(blend); setLineCap(.round); setLineJoin(.round); setLineWidth(width); setStrokeColor(color)
        addPath(path); strokePath()
        restoreGState()
    }
}

/// Записывает кадр зверя как список картинок и линий с готовыми преобразованиями — по нему двигаются слои.
package final class GlowRecorder: GlowSurface {
    package enum Item {
        case image(CGImage, CGRect, CGAffineTransform, Double)
        case stroke(CGPath, Double, CGColor)
    }
    package private(set) var items: [Item] = []
    private var ctm = CGAffineTransform.identity
    private var stack: [CGAffineTransform] = []

    package init(transform: CGAffineTransform = .identity) { ctm = transform }

    package func saveGState() { stack.append(ctm) }
    package func restoreGState() { if let t = stack.popLast() { ctm = t } }
    package func translateBy(x: CGFloat, y: CGFloat) { ctm = CGAffineTransform(translationX: x, y: y).concatenating(ctm) }
    package func rotate(by angle: CGFloat) { ctm = CGAffineTransform(rotationAngle: angle).concatenating(ctm) }
    package func scaleBy(x: CGFloat, y: CGFloat) { ctm = CGAffineTransform(scaleX: x, y: y).concatenating(ctm) }
    package func concatenate(_ transform: CGAffineTransform) { ctm = transform.concatenating(ctm) }
    package func glowImage(_ img: CGImage, _ r: CGRect, alpha: Double, blend: CGBlendMode) {
        guard alpha > 0.003 else { return }
        items.append(.image(img, r, ctm, min(1, alpha)))
    }
    package func glowStroke(_ path: CGPath, width: Double, color: CGColor, blend: CGBlendMode) {
        var t = ctm
        guard let p = path.copy(using: &t) else { return }
        items.append(.stroke(p, width * abs(ctm.a * ctm.d - ctm.b * ctm.c).squareRoot(), color))
    }
}

/// Цвета света: на тёмной теме складываются (lighter), на светлой — синие штрихи на белой ауре (мягче).
struct GlowPal {
    let dark: Bool
    var op: CGBlendMode { dark ? .plusLighter : .normal }
    var str: (Double, Double, Double) { dark ? (214, 238, 255) : (38, 98, 204) }
    var fill: CGColor { dark ? rgb(0x6EB0FF, 0.15) : rgb(0x8CBEFC, 0.55) }
    var blob: UInt32 { dark ? 0x9CCBFF : 0xFFFFFF }
    var ba: Double { dark ? 0.07 : 0.3 }
    var halo: UInt32 { dark ? 0x7FBDFF : 0xFFFFFF }
    var core: UInt32 { dark ? 0xF4FBFF : 0x2459B8 }
    var mid: UInt32 { dark ? 0x9FD0FF : 0x7FB0F0 }
    var ha: Double { dark ? 0.55 : 0.95 }
}

/// Мягкая светящаяся точка (`glow(col)` макета): радиальный градиент, вписанный в прямоугольник.
enum GlowDot {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [UInt32: CGGradient] = [:]
    nonisolated(unsafe) private static var sprites: [UInt32: CGImage] = [:]

    /// Готовая точка 48×48 (как `glow(col)` макета): в кадре только копируется со смешением — без градиента на каждую искру.
    static func sprite(_ hex: UInt32) -> CGImage {
        lock.lock()
        if let s = sprites[hex] { lock.unlock(); return s }
        lock.unlock()
        let n = 48, g = gradient(hex)
        let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let m = Double(n) / 2
        c.drawRadialGradient(g, startCenter: CGPoint(x: m, y: m), startRadius: 0, endCenter: CGPoint(x: m, y: m), endRadius: m, options: [])
        let img = c.makeImage()!
        lock.lock(); sprites[hex] = img; lock.unlock()
        return img
    }

    static func gradient(_ hex: UInt32) -> CGGradient {
        lock.lock(); defer { lock.unlock() }
        if let g = cache[hex] { return g }
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(hex, 1), rgb(hex, 0.8), rgb(hex, 0.22), rgb(hex, 0)] as CFArray,
                           locations: [0, 0.16, 0.42, 1])!
        cache[hex] = g
        return g
    }

    static func draw(_ c: GlowSurface, _ hex: UInt32, _ r: CGRect, alpha: Double, blend: CGBlendMode = .normal) {
        guard alpha > 0.002, r.width > 0, r.height > 0 else { return }
        c.glowImage(sprite(hex), r, alpha: alpha, blend: blend)
    }
}

/// Генератор для построения части (общий для замыканий `custom`).
final class GlowRand {
    var r: WinterRandom
    init(_ seed: Int) { r = WinterRandom(seed: Double(seed)) }
    func next() -> Double { r.next() }
}

/// Что получает `custom` части: холсты и «линия из света».
struct GlowCustom {
    let ax: CGContext, bx: CGContext, nx: CGContext
    let rnd: GlowRand
    let line: (CGContext, [CGPoint], Double, Double) -> Void
}

/// Описание части (как `BEASTS[kind]()[part]` в макете).
struct GlowPartDef {
    var seed = 7
    var box: CGRect
    var dens = 3.2
    var len: (Double, Double) = (0.6, 1.5)
    var path: CGPath?
    var mask: ((CGContext) -> Void)?
    var noFill = false
    var flow: (Double, Double) -> (Double, Double) = { _, _ in (-1, 0) }
    var weight: (Double, Double) -> Double = { _, _ in 0.6 }
    var custom: ((GlowCustom) -> Void)?
}

/// Готовая часть.
/// В кадре у части две картинки: тело (туманность + волоски A и B, сложенные заранее) и аура (ореол, на светлой теме — белая аура).
final class GlowPart: @unchecked Sendable {
    let body: CGImage, aura: CGImage
    let ox: Double, oy: Double, w: Double, h: Double
    let inner: [(Double, Double, Double)]
    let ph: Double
    init(body: CGImage, aura: CGImage, ox: Double, oy: Double, w: Double, h: Double, inner: [(Double, Double, Double)], ph: Double) {
        self.body = body; self.aura = aura; self.ox = ox; self.oy = oy; self.w = w; self.h = h; self.inner = inner; self.ph = ph
    }
}

enum GlowPass { case all, aura, body }

package enum GlowPainter {
    /// Пикселей части на единицу макета: как на экране (зверь ×1.5 × Retina 2 ≈ 3–4), чтобы в кадре не пережимать большие картинки.
    static let R = 6.0

    private static func smooth01(_ a: Double, _ b: Double, _ x: Double) -> Double { Fur.smooth01(a, b, x) }

    // MARK: Построение части

    static func build(_ def: GlowPartDef, dark: Bool) -> GlowPart {
        let pad = 7.0, R = Self.R, P = GlowPal(dark: dark), rnd = GlowRand(def.seed)
        let bx = Double(def.box.minX), by = Double(def.box.minY), bw = Double(def.box.width), bh = Double(def.box.height)
        let W = Int(((bw + pad * 2) * R).rounded(.up)), H = Int(((bh + pad * 2) * R).rounded(.up))
        let ox = bx - pad, oy = by - pad
        func setT(_ x: CGContext) {
            x.translateBy(x: 0, y: CGFloat(H)); x.scaleBy(x: 1, y: -1)
            x.scaleBy(x: R, y: R); x.translateBy(x: -ox, y: -oy)
        }
        // Маска силуэта: «внутри» и поиск края без проверки по контуру.
        let mk = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                           bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        setT(mk)
        mk.setFillColor(gray: 1, alpha: 1); mk.setStrokeColor(gray: 1, alpha: 1)
        if let p = def.path { mk.addPath(p); mk.fillPath() }
        def.mask?(mk)
        let bpr = mk.bytesPerRow, md = mk.data!.assumingMemoryBound(to: UInt8.self)
        func inside(_ x: Double, _ y: Double) -> Bool {
            let px = Int((x - ox) * R), py = Int((y - oy) * R)
            return px >= 0 && py >= 0 && px < W && py < H && md[py * bpr + px] > 100
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func canvas() -> CGContext {
            let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            setT(c); c.setBlendMode(P.op); c.setLineCap(.round)
            return c
        }
        let nx = canvas(), ax = canvas(), bxc = canvas()
        // Туманность.
        if let p = def.path, !def.noFill { nx.setFillColor(P.fill); nx.addPath(p); nx.fillPath() }
        func pick() -> (Double, Double)? {
            for _ in 0..<12 { let x = bx + rnd.next() * bw, y = by + rnd.next() * bh; if inside(x, y) { return (x, y) } }
            return nil
        }
        var cnt = 0
        for py in stride(from: 0, to: H, by: 2) { for px in stride(from: 0, to: W, by: 2) where md[py * bpr + px] > 100 { cnt += 1 } }
        let area = Double(cnt) * 4 / (R * R), nb = Int((area * 0.16).rounded())
        for _ in 0..<nb {
            guard let p = pick() else { continue }
            let w = def.weight(p.0, p.1), r = 2.2 + rnd.next() * 3.6
            GlowDot.draw(nx, P.blob, CGRect(x: p.0 - r, y: p.1 - r, width: r * 2, height: r * 2), alpha: P.ba * (0.3 + w), blend: P.op)
        }
        // Волоски.
        var inner: [(Double, Double, Double)] = []
        let n = Int((area * def.dens).rounded()), (l0, l1) = def.len
        let dirs: [(Double, Double)] = [(1, 0), (-1, 0), (0, 1), (0, -1), (0.7, 0.7), (-0.7, 0.7), (0.7, -0.7), (-0.7, -0.7)]
        let (cr, cg, cb) = P.str
        for i in 0..<n {
            guard let (x, y) = pick() else { continue }
            let w = def.weight(x, y)
            var (dx, dy) = def.flow(x, y)
            var m = max(1e-9, (dx * dx + dy * dy).squareRoot()); dx /= m; dy /= m
            var ex = 0.0, ey = 0.0
            for (u, v) in dirs where !inside(x + u * 1.3, y + v * 1.3) { ex += u; ey += v }
            let isEdge = ex != 0 || ey != 0
            var L = l0 + (l1 - l0) * rnd.next()
            if isEdge {
                let q = max(1e-9, (ex * ex + ey * ey).squareRoot())
                dx = dx * 0.8 + ex / q * 0.6; dy = dy * 0.8 + ey / q * 0.6
                m = max(1e-9, (dx * dx + dy * dy).squareRoot()); dx /= m; dy /= m; L *= 1.1
                _ = rnd.next()
            } else if inner.count < 14, rnd.next() < 0.02 {
                inner.append((x, y, rnd.next() * 2 * .pi))
            }
            dx += (rnd.next() - 0.5) * 0.35; dy += (rnd.next() - 0.5) * 0.35
            let ctx = i & 1 == 1 ? ax : bxc
            let al = (dark ? 0.1 + 0.2 * rnd.next() : 0.15 + 0.22 * rnd.next()) * (0.35 + 0.65 * w), bend = (rnd.next() - 0.5) * 0.5 * L
            ctx.setLineWidth(0.14 + rnd.next() * 0.2)
            let x1 = x + dx * L, y1 = y + dy * L, mx2 = (x + x1) / 2 - dy * bend, my2 = (y + y1) / 2 + dx * bend
            ctx.setStrokeColor(CGColor(srgbRed: cr / 255, green: cg / 255, blue: cb / 255, alpha: al))
            ctx.move(to: CGPoint(x: x - dx * L * 0.15, y: y - dy * L * 0.15))
            ctx.addQuadCurve(to: CGPoint(x: x1, y: y1), control: CGPoint(x: mx2, y: my2))
            ctx.strokePath()
            if isEdge {
                ctx.setStrokeColor(CGColor(srgbRed: cr / 255, green: cg / 255, blue: cb / 255, alpha: al * 0.45))
                ctx.move(to: CGPoint(x: x1, y: y1)); ctx.addLine(to: CGPoint(x: x1 + dx * L * 0.6, y: y1 + dy * L * 0.6)); ctx.strokePath()
            }
        }
        def.custom?(GlowCustom(ax: ax, bx: bxc, nx: nx, rnd: rnd, line: { x, pts, w, al in stroke(x, pts, w, al, P) }))
        let N = nx.makeImage()!, A = ax.makeImage()!, B = bxc.makeImage()!
        // Ореол — уменьшенная копия всего.
        let hw = max(4, Int((Double(W) / 6).rounded(.up))), hh = max(4, Int((Double(H) / 6).rounded(.up)))
        let small = CGRect(x: 0, y: 0, width: hw, height: hh)
        func smallCanvas() -> CGContext {
            let c = CGContext(data: nil, width: hw, height: hh, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.interpolationQuality = .medium
            return c
        }
        let hx = smallCanvas()
        for img in [N, A, B] { hx.draw(img, in: small) }
        var Hw: CGImage?
        if !dark {
            let wx = smallCanvas()
            wx.draw(hx.makeImage()!, in: small)
            wx.setBlendMode(.sourceIn); wx.setFillColor(gray: 1, alpha: 1); wx.fill(small)
            Hw = wx.makeImage()
            hx.setBlendMode(.sourceIn); hx.setFillColor(rgb(P.mid)); hx.fill(small)
        }
        let Himg = hx.makeImage()!
        // Тело: N + A + B одной картинкой (мерцание A/B в кадре заменено мягким дыханием света и искорками внутри).
        let bc = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bc.setBlendMode(P.op)
        let full = CGRect(x: 0, y: 0, width: W, height: H)
        bc.draw(N, in: full); bc.setAlpha(dark ? 0.85 : 1); bc.draw(A, in: full); bc.draw(B, in: full)
        // Аура: ореол (и белая аура на светлой теме), с полями 5 ед. со всех сторон; размытая — хватает трети разрешения.
        let w = Double(W) / R, h = Double(H) / R, k = R / 3
        let AW = Int(((w + 10) * k).rounded(.up)), AH = Int(((h + 10) * k).rounded(.up))
        let ac = CGContext(data: nil, width: AW, height: AH, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ac.interpolationQuality = .medium
        ac.setBlendMode(P.op)
        let inset = CGRect(x: 3 * k, y: 3 * k, width: (w + 4) * k, height: (h + 4) * k)
        if let Hw {
            ac.draw(Hw, in: CGRect(x: 0, y: 0, width: AW, height: AH))
            ac.draw(Hw, in: inset)
        }
        ac.setAlpha(P.ha); ac.draw(Himg, in: inset)
        let picked = Array(inner.prefix(12))
        return GlowPart(body: bc.makeImage()!, aura: ac.makeImage()!, ox: ox, oy: oy, w: w, h: h, inner: picked, ph: rnd.next() * 2 * .pi)
    }

    /// Яркая линия из света (стержни перьев, рога).
    static func stroke(_ x: CGContext, _ pts: [CGPoint], _ w: Double, _ al: Double, _ P: GlowPal) {
        guard pts.count > 1 else { return }
        x.saveGState()
        x.setBlendMode(P.op); x.setLineCap(.round); x.setLineJoin(.round)
        let path = CGMutablePath(); path.addLines(between: pts)
        for (k, a, col) in [(3.2, 0.07, P.mid), (1.7, 0.16, P.mid), (0.55, 0.75, P.core)] {
            x.setLineWidth(w * k); x.setStrokeColor(rgb(col, al * a * (P.dark ? 1 : 0.9)))
            x.addPath(path); x.strokePath()
        }
        x.restoreGState()
    }

    // MARK: Готовые наборы частей (один раз на тему)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var sets: [String: [String: GlowPart]] = [:]

    static func parts(_ kind: GlowKind, dark: Bool) -> [String: GlowPart] {
        let key = kind.rawValue + (dark ? "d" : "l")
        lock.lock()
        if let s = sets[key] { lock.unlock(); return s }
        lock.unlock()
        var out: [String: GlowPart] = [:]
        for (name, def) in defs(kind) { out[name] = build(def, dark: dark) }
        lock.lock(); sets[key] = out; lock.unlock()
        return out
    }

    /// Подготовить заранее (в простое, не в кадре).
    package static func prewarm(_ kind: GlowKind, dark: Bool) { _ = parts(kind, dark: dark) }

    // MARK: Кадр части

    static func drawPart(_ c: GlowSurface, _ G: GlowPart?, _ a: Double, _ T: Double, _ P: GlowPal, _ pass: GlowPass) {
        guard let G, a > 0 else { return }
        if pass != .body { c.glowImage(G.aura, CGRect(x: G.ox - 5, y: G.oy - 5, width: G.w + 10, height: G.h + 10), alpha: a, blend: P.op) }
        if pass != .aura {
            let tw = 0.5 + 0.5 * sin(T * 1.6 + G.ph)
            c.glowImage(G.body, CGRect(x: G.ox, y: G.oy, width: G.w, height: G.h), alpha: a * (0.92 + 0.08 * tw), blend: P.op)
            for (x, y, ph) in G.inner {
                let k = max(0, sin(T * 2.3 + ph))
                if k < 0.2 { continue }
                let r = 0.7 + k * 1.1
                GlowDot.draw(c, P.dark ? 0xFFFFFF : 0x5A93DE, CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2), alpha: a * k * (P.dark ? 0.9 : 0.6), blend: P.op)
            }
        }
    }

    /// Нога из света: сегменты сужаются, в суставах свет складывается.
    static func lightLimb(_ c: GlowSurface, _ pts: [CGPoint], _ w0: Double, _ w1: Double, _ a: Double, _ P: GlowPal, _ pass: GlowPass) {
        guard pass != .aura, pts.count >= 2 else { return }
        let up = CGMutablePath(); up.addLines(between: [pts[0], pts[1]])
        let lo = CGMutablePath(); lo.addLines(between: Array(pts[1...]))
        let layers: [(Double, Double, UInt32)] = P.dark ? [(3.4, 0.07, P.halo), (1.9, 0.2, P.mid), (0.8, 0.62, P.core)]
            : [(3.4, 0.18, 0xFFFFFF), (1.8, 0.34, P.mid), (0.62, 0.42, P.core)]
        for (k, al, col) in layers {
            let core = k < 1
            c.glowStroke(up, width: core ? min(w0 * k, 0.75) : w0 * k, color: rgb(col, al * a * (core ? 0.8 : 1)), blend: P.op)
            c.glowStroke(lo, width: core ? min(w1 * k, 0.6) : w1 * k, color: rgb(col, al * a), blend: P.op)
        }
    }

    static func drawLeg(_ c: GlowSurface, _ S: [String: GlowPart], front: Bool, hip: CGPoint, j: CGPoint, ank: CGPoint, paw: CGPoint, pawRot: Double,
                        _ a: Double, _ T: Double, _ P: GlowPal, _ pass: GlowPass) {
        func seg(_ G: GlowPart?, _ p0: CGPoint, _ p1: CGPoint) {
            c.saveGState(); c.translateBy(x: p0.x, y: p0.y); c.rotate(by: atan2(p1.y - p0.y, p1.x - p0.x) - .pi / 2)
            drawPart(c, G, a, T, P, pass); c.restoreGState()
        }
        seg(front ? S["fu"] : S["hu"], hip, j)
        seg(front ? S["fl"] : S["hl"], j, ank)
        c.saveGState(); c.translateBy(x: paw.x, y: paw.y); c.rotate(by: pawRot); drawPart(c, S["paw"], a, T, P, pass); c.restoreGState()
    }

    private static func eyeDot(_ c: GlowSurface, _ r: CGRect, _ a: Double, _ P: GlowPal, _ pass: GlowPass) {
        guard pass != .aura else { return }
        GlowDot.draw(c, P.dark ? 0xFFFFFF : 0x2F6CC4, r, alpha: a * (P.dark ? 1 : 0.85), blend: P.op)
    }

    // MARK: Звери (начало координат — опора: земля под зверем или точка совы)

    static func fox(_ c: GlowSurface, _ st: GlowPose, _ T: Double, _ P: GlowPal, s: Double, a: Double, quiet: Bool, _ pass: GlowPass) {
        let F = parts(.fox, dark: P.dark)
        let tr = st.mode == .trot, g = st.g, breath = quiet ? 0 : sin(T * 2.1) * 0.25
        let bob = -1.8 + (tr ? -0.8 * (0.5 + 0.5 * cos(g * 4 * .pi)) : breath * 0.3), pitch = tr ? sin(g * 4 * .pi) * 0.015 : 0
        c.saveGState(); c.scaleBy(x: s * st.dir, y: s)
        let A = tr ? 6.6 : 0.0
        let legs: [(hx: Double, hy: Double, ph: Double, front: Bool, near: Bool)] = [(-13, -12.6, 0, false, false), (11, -12.2, 0.5, true, false), (-11.4, -12.4, 0.5, false, true), (12.6, -12, 0, true, true)]
        func leg(_ L: (hx: Double, hy: Double, ph: Double, front: Bool, near: Bool)) {
            let f = glowGaitFoot(g, L.ph, duty: 0.5, amp: A, lift: L.front ? 3 : 2.6)
            let nx = L.hx + (L.front ? 0.6 : -0.4) + f.dx, ankY = f.dy - 1, hy = L.hy + bob + 1
            let j = L.front ? glowIK(L.hx, hy, nx, ankY, 7.2, 5.8, -1) : glowIK(L.hx, hy, nx, ankY, 7.4, 6.2, 1)
            drawLeg(c, F, front: L.front, hip: CGPoint(x: L.hx, y: hy), j: j, ank: CGPoint(x: nx, y: ankY),
                    paw: f.down ? CGPoint(x: nx, y: f.dy - 0.8) : CGPoint(x: nx, y: ankY), pawRot: f.down ? 0 : 0.9, a * (L.near ? 1 : 0.5), T, P, pass)
        }
        for L in legs where !L.near { leg(L) }
        c.saveGState(); c.translateBy(x: -15.5, y: -19.5 + bob); c.rotate(by: (tr ? -0.1 : 0.12) + sin(T * (tr ? 5.2 : 1.9)) * (tr ? 0.05 : 0.1))
        drawPart(c, F["tail"], a, T, P, pass); c.restoreGState()
        c.saveGState(); c.translateBy(x: 0, y: bob); c.rotate(by: pitch); c.scaleBy(x: 1, y: 1 + breath * 0.012)
        drawPart(c, F["torso"], a, T, P, pass); c.restoreGState()
        for L in legs where L.near { leg(L) }
        c.saveGState(); c.translateBy(x: 18.6, y: -25.8 + bob * 1.1)
        c.rotate(by: -st.look * 0.32 + (tr ? sin(g * 4 * .pi) * 0.04 : sin(T * 0.9) * 0.02))
        drawPart(c, F["head"], a, T, P, pass)
        let blink = (T * 1.1).truncatingRemainder(dividingBy: 3.6) < 0.12
        eyeDot(c, CGRect(x: 5.9 - 1.4, y: -2.4 - (blink ? 0.3 : 1.1), width: 2.8, height: blink ? 0.6 : 2.2), a, P, pass)
        c.restoreGState()
        c.restoreGState()
    }

    static func deer(_ c: GlowSurface, _ st: GlowPose, _ T: Double, _ P: GlowPal, s: Double, a: Double, quiet: Bool, _ pass: GlowPass) {
        let D = parts(.deer, dark: P.dark)
        let wk = st.mode == .walk, g = st.g, breath = quiet ? 0 : sin(T * 1.8) * 0.25
        let bob = wk ? -0.45 * (0.5 + 0.5 * cos(g * 4 * .pi)) : breath * 0.3
        c.saveGState(); c.scaleBy(x: s * st.dir, y: s)
        let A = wk ? 8.4 : 0.0
        let legs: [(hx: Double, hy: Double, ph: Double, front: Bool, near: Bool)] = [(-15.6, -17.6, 0.5, false, false), (11.8, -16.8, 0.75, true, false), (-14, -17.4, 0, false, true), (13.4, -16.6, 0.25, true, true)]
        func leg(_ L: (hx: Double, hy: Double, ph: Double, front: Bool, near: Bool)) {
            let f = glowGaitFoot(g, L.ph, duty: 0.62, amp: A, lift: L.front ? 3.6 : 3)
            let nx = L.hx + (L.front ? 0.4 : -0.8) + f.dx, ankY = f.dy - 1.4, hy = L.hy + bob + 1
            let j = L.front ? glowIK(L.hx, hy, nx, ankY, 8.6, 7.6, -1) : glowIK(L.hx, hy, nx, ankY, 8.4, 9.4, 1)
            drawLeg(c, D, front: L.front, hip: CGPoint(x: L.hx, y: hy), j: j, ank: CGPoint(x: nx, y: ankY),
                    paw: f.down ? CGPoint(x: nx, y: f.dy - 0.3) : CGPoint(x: nx, y: ankY + 0.9), pawRot: f.down ? 0 : 1, a * (L.near ? 1 : 0.5), T, P, pass)
        }
        for L in legs where !L.near { leg(L) }
        c.saveGState(); c.translateBy(x: 0, y: bob); c.scaleBy(x: 1, y: 1 + breath * 0.01); drawPart(c, D["torso"], a, T, P, pass); c.restoreGState()
        for L in legs where L.near { leg(L) }
        let nk = st.neck
        c.saveGState(); c.translateBy(x: 13.5 + max(0, nk) * 1.2, y: -27 + bob + max(0, nk) * 2.6); c.rotate(by: nk + (wk ? sin(g * 4 * .pi) * 0.03 : 0))
        drawPart(c, D["neck"], a, T, P, pass)
        c.translateBy(x: 5.2, y: -15.6); c.rotate(by: nk * 0.5 - 0.05); c.scaleBy(x: 1.2, y: 1.2)
        c.saveGState(); c.translateBy(x: 1.2, y: -3.2); c.rotate(by: st.ear * 0.2); c.translateBy(x: -1.2, y: 3.2); drawPart(c, D["antlers"], a, T, P, pass); c.restoreGState()
        drawPart(c, D["head"], a, T, P, pass)
        if pass != .aura {
            for (pts, far) in antler {
                let t = pts[pts.count - 1], k = 0.5 + 0.5 * sin(T * 3.1 + t.x * 2 + t.y), r = 1 + k * 1.4
                GlowDot.draw(c, P.dark ? 0xFFFFFF : 0x3F7FD0, CGRect(x: t.x - r, y: t.y - r, width: r * 2, height: r * 2), alpha: a * k * (far ? 0.5 : 1) * (P.dark ? 1 : 0.7), blend: P.op)
            }
        }
        let blink = (T * 0.9).truncatingRemainder(dividingBy: 4.1) < 0.13
        eyeDot(c, CGRect(x: 5.7 - 1.3, y: -0.7 - (blink ? 0.3 : 1), width: 2.6, height: blink ? 0.6 : 2), a, P, pass)
        c.restoreGState()
        c.restoreGState()
    }

    static func owl(_ c: GlowSurface, _ st: GlowPose, _ T: Double, _ P: GlowPal, s: Double, a: Double, _ pass: GlowPass) {
        let O = parts(.owl, dark: P.dark)
        c.saveGState(); c.scaleBy(x: s * st.dir, y: s)
        if st.mode == .perch {
            let breath = sin(T * 1.7) * 0.02, land = st.land, t = st.turn
            c.scaleBy(x: 1 + land * 0.06, y: 1 - land * 0.08)
            c.saveGState(); c.scaleBy(x: 1 + breath, y: 1 + breath); drawPart(c, O["body"], a, T, P, pass); c.restoreGState()
            for side in [1.0, -1.0] {
                c.saveGState(); c.scaleBy(x: side, y: 1); c.translateBy(x: 0, y: -land * 2); c.rotate(by: -land * 0.5); drawPart(c, O["wing"], a, T, P, pass); c.restoreGState()
            }
            // Голова поворачивается почти на месте — как у настоящей совы.
            c.saveGState(); c.translateBy(x: t * 1.6, y: 0); c.translateBy(x: 0, y: -25); c.scaleBy(x: 1 - abs(t) * 0.08, y: 1); c.translateBy(x: 0, y: 25)
            drawPart(c, O["head"], a, T, P, pass); c.restoreGState()
            for ex in [-3.8, 3.8] {
                let r = st.blink ? 1.6 : 2.8
                eyeDot(c, CGRect(x: ex + t * 2.4 - r, y: -24.6 - (st.blink ? 0.35 : r), width: r * 2, height: st.blink ? 0.7 : r * 2), a, P, pass)
                eyeDot(c, CGRect(x: ex + t * 2.4 - r * 0.6, y: -24.6 - (st.blink ? 0.2 : r * 0.6), width: r * 1.2, height: st.blink ? 0.4 : r * 1.2), a, P, pass)
            }
            lightLimb(c, [CGPoint(x: t * 2.2, y: -23), CGPoint(x: t * 2.2, y: -21.4)], 0.9, 0.5, a, P, pass)
            for fx in [-3.2, 3.2] { lightLimb(c, [CGPoint(x: fx, y: 0.4), CGPoint(x: fx + 0.9 * (fx < 0 ? -1 : 1), y: 1.8)], 0.8, 0.5, a * 0.8, P, pass) }
        } else {
            // Летит на зрителя с раскинутыми крыльями: крылья машут вокруг плеч.
            let f = st.flap
            c.rotate(by: st.dir * 0.1); c.translateBy(x: 0, y: 14)
            for side in [-1.0, 1.0] {
                c.saveGState(); c.scaleBy(x: side, y: 1); c.translateBy(x: 5.5, y: -16); c.rotate(by: -f * 0.55)
                c.concatenate(CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 0, ty: 0)); c.scaleBy(x: 1.2, y: 1.1 + 0.1 * abs(f))
                drawPart(c, O["flyWing"], a, T, P, pass); c.restoreGState()
            }
            c.saveGState(); c.scaleBy(x: 0.86, y: 0.86); c.translateBy(x: 0, y: -2)
            drawPart(c, O["body"], a, T, P, pass); drawPart(c, O["head"], a, T, P, pass)
            for ex in [-3.8, 3.8] { eyeDot(c, CGRect(x: ex - 2.6, y: -24.6 - 2.6, width: 5.2, height: 5.2), a, P, pass) }
            c.restoreGState()
        }
        c.restoreGState()
    }

    // MARK: Сцена зверя: отсвет, зверь, следы, искры

    /// Рамка всего, что рисует зверь, в координатах экрана (y вниз).
    package static func bounds(_ f: GlowField) -> CGRect? {
        var r = CGRect.null
        if let b = f.beast, b.pose.mode != .gone {
            let s = b.s, base = b.kind == .owl ? CGPoint(x: b.pose.x, y: b.pose.y) : CGPoint(x: b.pose.x, y: b.groundY)
            let box: CGRect
            switch b.kind {
            case .deer: box = CGRect(x: -48, y: -92, width: 96, height: 104)
            case .fox: box = CGRect(x: -52, y: -48, width: 104, height: 58)
            case .owl: box = b.pose.mode == .perch ? CGRect(x: -26, y: -46, width: 52, height: 56) : CGRect(x: -48, y: -48, width: 96, height: 90)
            }
            r = CGRect(x: base.x + box.minX * s, y: base.y + box.minY * s, width: box.width * s, height: box.height * s)
            let rw = lightRadius(b)
            let c = b.center
            r = r.union(CGRect(x: c.x - rw * 1.4, y: c.y - rw * 1.4, width: rw * 2.8, height: rw * 2.8))
        }
        for p in f.sparks { r = r.union(CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)) }
        for p in f.prints { r = r.union(CGRect(x: p.x - 5, y: p.y - 3, width: 10, height: 6)) }
        return r.isNull ? nil : r.insetBy(dx: -4, dy: -4).integral
    }

    private static func lightRadius(_ b: GlowBeast) -> Double {
        (b.kind == .deer ? 50 : b.kind == .fox ? 44 : 30) * b.s / 1.4
    }

    /// Нарисовать всё в контексте «y вниз» в координатах экрана.
    package static func draw(_ c: GlowSurface, _ f: GlowField, time T: Double, dark: Bool, brightness: Double, light: Bool, quiet: Bool) {
        let P = GlowPal(dark: dark), k = brightness
        if let b = f.beast, b.pose.mode != .gone {
            let st = b.pose, a = st.a * k, cy = b.center.y, x = st.x
            if light {
                let sy = b.kind == .owl ? (st.mode == .perch ? st.y : st.y + 34) : b.groundY, rw = lightRadius(b)
                GlowDot.draw(c, dark ? 0x8CC8FF : 0x7FB0E8, CGRect(x: x - rw, y: sy - rw * 0.2, width: rw * 2, height: rw * 0.4), alpha: a * (dark ? 0.5 : 0.22), blend: P.op)
                GlowDot.draw(c, dark ? 0x8CC8FF : 0x7FB0E8, CGRect(x: x - rw * 1.4, y: cy - rw * 1.4, width: rw * 2.8, height: rw * 2.8), alpha: a * (dark ? 0.18 : 0.07), blend: P.op)
            }
            for pass in [GlowPass.aura, .body] {
                c.saveGState()
                switch b.kind {
                case .owl: c.translateBy(x: st.x, y: st.y); owl(c, st, T, P, s: b.s, a: a, pass)
                case .deer: c.translateBy(x: st.x, y: b.groundY); deer(c, st, T, P, s: b.s, a: a, quiet: quiet, pass)
                case .fox: c.translateBy(x: st.x, y: b.groundY); fox(c, st, T, P, s: b.s, a: a, quiet: quiet, pass)
                }
                c.restoreGState()
            }
        }
        for p in f.prints {
            let age = T - p.t0
            guard age >= 0, age <= WinterConstants.glowPrintSeconds else { continue }
            let q = 1 - age / WinterConstants.glowPrintSeconds, r = 2 + q * 1.6
            GlowDot.draw(c, dark ? 0xCDEBFF : 0x6FA8E8, CGRect(x: p.x - r, y: p.y - r * 0.6, width: r * 2, height: r * 1.2), alpha: q * (dark ? 0.9 : 0.55) * k, blend: P.op)
        }
        for p in f.sparks {
            let a = WinterMath.clamp(p.life / p.l0, 0, 1) * (0.55 + 0.45 * sin(T * 14 + p.x * 3)), r = p.r * 1.9
            GlowDot.draw(c, dark ? 0xD6EEFF : 0x5E98E2, CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2), alpha: a * (dark ? 1 : 0.75) * k, blend: P.op)
        }
    }
}
