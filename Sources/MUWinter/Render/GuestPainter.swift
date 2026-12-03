import CoreGraphics
import Foundation

/// Процедурный мех (перенос `furSprite` из макета): часть тела — «шар» с объёмом и окрасом, посчитанными попиксельно
/// (свет сверху-слева и мягкий ободок сзади), сверху сотни волосков, по контуру — пушинки. Рисуется один раз в битмап;
/// в кадре гость собирается из готовых спрайтов с поворотом и масштабом (дыхание, наклон головы).
package struct FurShape {
    var cx = 0.0, cy = 0.0, rx: Double, ry: Double, rot = 0.0, egg = 0.0
    var seed = 11, dens = 7.0, len = 1.6, edgeLen = 1.4, flow = 0.45, edge = 16.0
    var noEdge = false
    /// Верх части плавно гаснет на этой высоте (ноги уходят в тело без шва); 0 — не гаснет.
    var fadeTop = 0.0
    /// Сила светлого ободка на пушинках края (на тёмных «чулках» меньше).
    var rimK = 1.0
    var edgeMask: ((Double) -> Bool)?
    var col: (_ ux: Double, _ uy: Double, _ nx: Double, _ ny: Double) -> RGB
}

package typealias RGB = (Double, Double, Double)

package final class FurSprite {
    package let image: CGImage
    /// Размер и опорная точка в единицах макета.
    package let w: Double, h: Double, ox: Double, oy: Double
    init(image: CGImage, w: Double, h: Double, ox: Double, oy: Double) { self.image = image; self.w = w; self.h = h; self.ox = ox; self.oy = oy }
}

package enum Fur {
    /// Пикселей спрайта на единицу макета (как `FUR_S`).
    static let S = 6.0

    static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t) }
    static func smooth01(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let u = WinterMath.clamp((x - a) / (b - a), 0, 1)
        return u * u * (3 - 2 * u)
    }

    static func blobR(_ sh: FurShape, _ a: Double) -> Double {
        let c = cos(a - sh.rot), s = sin(a - sh.rot)
        return 1 / ((c / sh.rx) * (c / sh.rx) + (s / sh.ry) * (s / sh.ry)).squareRoot() * (1 + sh.egg * sin(a))
    }

    static func rgba(_ c: RGB, _ a: Double) -> CGColor {
        CGColor(srgbRed: min(255, max(0, c.0)) / 255, green: min(255, max(0, c.1)) / 255, blue: min(255, max(0, c.2)) / 255, alpha: a)
    }

    package static func sprite(w: Double, h: Double, ox: Double, oy: Double, shapes: [FurShape]) -> FurSprite {
        let cw = Int((w * S).rounded(.up)), ch = Int((h * S).rounded(.up))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Рисуем «y вниз», как в макете.
        ctx.translateBy(x: 0, y: CGFloat(ch))
        ctx.scaleBy(x: 1, y: -1)
        let (Lx, Ly, Lz) = (-0.42, -0.62, 0.66)
        for sh in shapes {
            let cx = sh.cx + ox, cy = sh.cy + oy
            var rnd = WinterRandom(seed: Double(sh.seed))
            // 1) Объём и окрас — попиксельно.
            let rmax = max(sh.rx, sh.ry) * 1.2 * (1 + abs(sh.egg))
            let x0 = max(0, Int(((cx - rmax) * S).rounded(.down))), x1 = min(cw, Int(((cx + rmax) * S).rounded(.up)))
            let y0 = max(0, Int(((cy - rmax) * S).rounded(.down))), y1 = min(ch, Int(((cy + rmax) * S).rounded(.up)))
            if x1 > x0, y1 > y0 {
                let bw = x1 - x0, bh = y1 - y0
                var px = [UInt8](repeating: 0, count: bw * bh * 4)
                for py in y0..<y1 {
                    for pxx in x0..<x1 {
                        let ux = (Double(pxx) + 0.5) / S - cx, uy = (Double(py) + 0.5) / S - cy
                        let dist = (ux * ux + uy * uy).squareRoot(), a = atan2(uy, ux), r = blobR(sh, a)
                        if dist > r + 0.3 { continue }
                        let nx = ux / r, ny = uy / r, nz = max(0, 1 - nx * nx - ny * ny).squareRoot()
                        let lam = max(0, nx * Lx + ny * Ly + nz * Lz), rim = pow(1 - nz, 3) * max(0, 0.3 + nx * 0.5 - ny * 0.4)
                        let c = sh.col(ux, uy, nx, ny), k = 0.64 + 0.46 * lam
                        var alpha = WinterMath.clamp((r - dist) * S * 0.7 + 0.3, 0, 1)
                        if sh.fadeTop > 0 { alpha *= smooth01(-sh.ry, -sh.ry + sh.fadeTop, uy) }
                        if alpha <= 0 { continue }
                        let o = ((py - y0) * bw + (pxx - x0)) * 4
                        px[o] = UInt8(WinterMath.clamp(c.0 * k + rim * 90 + lam * 12, 0, 255) * alpha)
                        px[o + 1] = UInt8(WinterMath.clamp(c.1 * k + rim * 95 + lam * 5, 0, 255) * alpha)
                        px[o + 2] = UInt8(WinterMath.clamp(c.2 * k + rim * 105 - lam * 2, 0, 255) * alpha)
                        px[o + 3] = UInt8(255 * alpha)
                    }
                }
                let data = Data(px) as CFData
                if let provider = CGDataProvider(data: data),
                   let img = CGImage(width: bw, height: bh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bw * 4, space: space,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                                     decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                    drawYDown(ctx, img, CGRect(x: x0, y: y0, width: bw, height: bh))
                }
            }
            // 2) Волоски по телу.
            ctx.saveGState()
            ctx.scaleBy(x: CGFloat(S), y: CGFloat(S))
            ctx.translateBy(x: cx, y: cy)
            ctx.setLineCap(.round)
            let outline = CGMutablePath()
            for i in 0...64 {
                let a = Double(i) / 64 * 2 * .pi, r = blobR(sh, a)
                let p = CGPoint(x: cos(a) * r, y: sin(a) * r)
                if i == 0 { outline.move(to: p) } else { outline.addLine(to: p) }
            }
            outline.closeSubpath()
            ctx.saveGState()
            ctx.addPath(outline); ctx.clip()
            let n = Int((sh.rx * sh.ry * sh.dens).rounded())
            for _ in 0..<n {
                let a = rnd.next() * 2 * .pi, t = rnd.next().squareRoot(), br = blobR(sh, a), r = br * t
                let ux = cos(a) * r, uy = sin(a) * r
                var dx = cos(a) * (0.4 + t * 0.6), dy = sin(a) * (0.4 + t * 0.6) + sh.flow
                dx += (rnd.next() - 0.5) * 0.7; dy += (rnd.next() - 0.5) * 0.7
                let m = max(1e-6, (dx * dx + dy * dy).squareRoot()); dx /= m; dy /= m
                let L = sh.len * (0.5 + rnd.next() * 0.7) * (0.45 + 0.55 * t)
                let nx = ux / br, ny = uy / br, nz = max(0, 1 - nx * nx - ny * ny).squareRoot()
                let lam = max(0, nx * Lx + ny * Ly + nz * Lz), k = 0.5 + 0.62 * lam
                let c = sh.col(ux, uy, nx, ny), fade = sh.fadeTop > 0 ? smooth01(-sh.ry, -sh.ry + sh.fadeTop, uy) : 1
                if fade <= 0.02 { continue }
                ctx.setAlpha(fade)
                defer { ctx.setAlpha(1) }
                ctx.setStrokeColor(rgba((c.0 * k * 0.8, c.1 * k * 0.8, c.2 * k * 0.8), 0.2)); ctx.setLineWidth(0.3)
                ctx.move(to: CGPoint(x: ux, y: uy)); ctx.addLine(to: CGPoint(x: ux + dx * L, y: uy + dy * L)); ctx.strokePath()
                let kk = min(1.25, k * 1.16)
                ctx.setStrokeColor(rgba((c.0 * kk, c.1 * kk, c.2 * kk), 0.34)); ctx.setLineWidth(0.2)
                ctx.move(to: CGPoint(x: ux + dx * L * 0.35, y: uy + dy * L * 0.35)); ctx.addLine(to: CGPoint(x: ux + dx * L * 1.05, y: uy + dy * L * 1.05)); ctx.strokePath()
            }
            ctx.restoreGState()
            // 3) Пушинки по контуру с ободком света.
            if !sh.noEdge {
                let per = 2 * .pi * (sh.rx + sh.ry) / 2, m = Int((per * sh.edge).rounded())
                for i in 0..<m {
                    let a = Double(i) / Double(m) * 2 * .pi + (rnd.next() - 0.5) * 0.05, r = blobR(sh, a) * (0.9 + rnd.next() * 0.1)
                    let ux = cos(a) * r, uy = sin(a) * r
                    if let mask = sh.edgeMask, !mask(a) { continue }
                    var dx = cos(a) + (rnd.next() - 0.5) * 0.8, dy = sin(a) + sh.flow * 0.8 + (rnd.next() - 0.5) * 0.6
                    let q = max(1e-6, (dx * dx + dy * dy).squareRoot()); dx /= q; dy /= q
                    let L = sh.edgeLen * (0.3 + rnd.next() * 0.6), c = sh.col(ux, uy, cos(a), sin(a))
                    let lam = max(0, cos(a) * Lx + sin(a) * Ly + 0.25), rim = max(0, 0.35 + cos(a) * 0.6 - sin(a) * 0.3)
                    let k = 0.74 + 0.4 * lam, cc = mix((c.0 * k, c.1 * k, c.2 * k), (255, 248, 240), min(0.7, rim * 0.75) * sh.rimK)
                    ctx.setStrokeColor(rgba(cc, 0.28 + rim * 0.3 * sh.rimK)); ctx.setLineWidth(0.16 + rnd.next() * 0.1)
                    ctx.move(to: CGPoint(x: ux - dx * L * 0.4, y: uy - dy * L * 0.4))
                    ctx.addQuadCurve(to: CGPoint(x: ux + dx * L, y: uy + dy * L), control: CGPoint(x: ux + dx * L * 0.5 + (rnd.next() - 0.5) * 0.5, y: uy + dy * L * 0.5))
                    ctx.strokePath()
                }
            }
            ctx.restoreGState()
        }
        return FurSprite(image: ctx.makeImage()!, w: w, h: h, ox: ox, oy: oy)
    }

    /// Нарисовать картинку в контексте «y вниз» правильной стороной вверх.
    static func drawYDown(_ c: CGContext, _ img: CGImage, _ r: CGRect) {
        c.saveGState()
        c.translateBy(x: r.minX, y: r.maxY)
        c.scaleBy(x: 1, y: -1)
        c.draw(img, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        c.restoreGState()
    }

    /// `drawSpr`: спрайт так, что опорная точка части (ax, ay) — в начале координат.
    static func draw(_ c: CGContext, _ sp: FurSprite, ax: Double = 0, ay: Double = 0) {
        drawYDown(c, sp.image, CGRect(x: -sp.ox - ax, y: -sp.oy - ay, width: sp.w, height: sp.h))
    }
}

/// Спрайты гостей: считаются один раз на процесс (окрас не зависит от темы).
package final class GuestSprites: @unchecked Sendable {
    package static let shared = GuestSprites()
    private let lock = NSLock()
    private var cache: [String: FurSprite] = [:]

    private func cached(_ key: String, _ make: () -> FurSprite) -> FurSprite {
        lock.lock(); defer { lock.unlock() }
        if let s = cache[key] { return s }
        let s = make()
        cache[key] = s
        return s
    }

    // Пингвинёнок (птенец императорского): серо-белый пух, тёмная «шапочка», белые щёки.
    var penguinBody: FurSprite {
        cached("pen.body") {
            let down: RGB = (246, 241, 240), grey: RGB = (222, 217, 221)
            return Fur.sprite(w: 34, h: 34, ox: 17, oy: 17, shapes: [FurShape(rx: 12.6, ry: 13.6, egg: 0.1, seed: 3, dens: 9, len: 1.5, edgeLen: 1.3,
                col: { ux, uy, _, _ in Fur.mix(down, grey, Fur.smooth01(2, 13, uy) * 0.5 + Fur.smooth01(6, 13, abs(ux)) * 0.35) })])
        }
    }
    var penguinHead: FurSprite {
        cached("pen.head") {
            let dark: RGB = (58, 50, 52), white: RGB = (250, 249, 250)
            return Fur.sprite(w: 30, h: 28, ox: 15, oy: 14, shapes: [FurShape(rx: 11.6, ry: 10.6, seed: 5, dens: 10, len: 1.1, edgeLen: 1.1, flow: 0.25,
                col: { ux, uy, _, _ in
                    func f(_ fx: Double) -> Double { Fur.smooth01(1.08, 0.8, (((ux - fx) / 5.3) * ((ux - fx) / 5.3) + ((uy - 1.9) / 6.6) * ((uy - 1.9) / 6.6)).squareRoot()) }
                    let face = max(f(-5.6), f(5.6)), chin = Fur.smooth01(5, 8.5, uy)
                    return Fur.mix(dark, white, max(face, chin * 0.9))
                })])
        }
    }
    var penguinFlip: FurSprite {
        cached("pen.flip") {
            Fur.sprite(w: 10, h: 20, ox: 5, oy: 3, shapes: [FurShape(cx: 0, cy: 6.5, rx: 2.9, ry: 7.4, egg: 0.12, seed: 9, dens: 9, len: 1, edgeLen: 0.9, flow: 0.6,
                col: { _, uy, _, _ in Fur.mix((242, 238, 238), (214, 210, 216), Fur.smooth01(-2, 6, uy)) })])
        }
    }

    // Снегирь: самец с красной грудью, самка серо-бурая.
    func bullfinchBody(male: Bool) -> FurSprite {
        cached("bf.body.\(male)") {
            let red: RGB = male ? (232, 78, 56) : (182, 165, 150), grey: RGB = male ? (128, 137, 150) : (140, 132, 124)
            let white: RGB = (240, 238, 234)
            return Fur.sprite(w: 24, h: 22, ox: 12, oy: 11, shapes: [
                FurShape(rx: 8.7, ry: 8.1, seed: 21, dens: 12, len: 0.9, edgeLen: 0.6, flow: 0.35, col: { ux, uy, _, _ in
                    let br = Fur.smooth01(-2.2, 1.2, ux * 0.62 + uy * 0.8), wh = Fur.smooth01(3.6, 6.6, uy) * Fur.smooth01(1.5, -2.5, ux)
                    return Fur.mix(Fur.mix(grey, red, br), white, wh)
                }),
            ])
        }
    }
    func bullfinchHead(male: Bool) -> FurSprite {
        cached("bf.head.\(male)") {
            let red: RGB = male ? (232, 78, 56) : (182, 165, 150), grey: RGB = male ? (128, 137, 150) : (140, 132, 124), black: RGB = (30, 32, 38)
            return Fur.sprite(w: 16, h: 16, ox: 8, oy: 8, shapes: [FurShape(rx: 5.5, ry: 5.3, seed: 25, dens: 14, len: 0.7, edgeLen: 0.55, flow: 0.2,
                col: { ux, uy, _, _ in
                    let cap = Fur.smooth01(-0.2, -1.2, uy - ux * 0.12), bib = Fur.smooth01(2.6, 3.8, ux) * Fur.smooth01(-1.5, 0.5, uy), nape = Fur.smooth01(-1.2, -3, ux)
                    return Fur.mix(Fur.mix(Fur.mix(red, grey, nape * 0.85), black, cap), black, bib)
                })])
        }
    }

    // Заяц-беляк: зимой белый, кончики ушей чёрные.
    var hareBody: FurSprite {
        cached("hare.body") {
            let white: RGB = (247, 247, 249), shade: RGB = (214, 216, 224)
            return Fur.sprite(w: 36, h: 30, ox: 18, oy: 18, shapes: [
                FurShape(cx: -6, cy: 4, rx: 7.6, ry: 6.6, seed: 31, dens: 9, len: 1.3, edgeLen: 1.2, col: { _, uy, _, _ in Fur.mix(white, shade, Fur.smooth01(0, 7, uy) * 0.5) }),
                FurShape(cx: -1, cy: 0, rx: 11, ry: 9.6, egg: 0.08, seed: 33, dens: 9, len: 1.5, edgeLen: 1.4, col: { ux, uy, _, _ in
                    Fur.mix(white, shade, Fur.smooth01(2, 10, uy) * 0.45 + Fur.smooth01(6, 11, abs(ux)) * 0.2)
                }),
            ])
        }
    }
    var hareHead: FurSprite {
        cached("hare.head") {
            let white: RGB = (248, 248, 250), shade: RGB = (220, 220, 228), warm: RGB = (238, 230, 222)
            return Fur.sprite(w: 18, h: 16, ox: 9, oy: 8, shapes: [FurShape(rx: 6.6, ry: 5.8, rot: 0.15, seed: 35, dens: 12, len: 0.9, edgeLen: 0.9, flow: 0.25,
                col: { ux, uy, _, _ in Fur.mix(Fur.mix(white, warm, Fur.smooth01(2, 5.5, ux) * 0.5), shade, Fur.smooth01(2, 6, uy) * 0.4) })])
        }
    }
    var hareEar: FurSprite {
        cached("hare.ear") {
            let white: RGB = (246, 246, 248), black: RGB = (40, 36, 38), pink: RGB = (236, 206, 206)
            return Fur.sprite(w: 8, h: 18, ox: 4, oy: 16, shapes: [FurShape(cx: 0, cy: -7.5, rx: 2, ry: 7.6, seed: 37, dens: 10, len: 0.6, edgeLen: 0.6, flow: -0.2,
                col: { ux, uy, _, _ in Fur.mix(Fur.mix(white, pink, Fur.smooth01(1.2, 0, abs(ux)) * Fur.smooth01(4, -2, uy) * 0.5), black, Fur.smooth01(-4.5, -6.5, uy)) })])
        }
    }
    var hareTail: FurSprite {
        cached("hare.tail") {
            Fur.sprite(w: 9, h: 9, ox: 4.5, oy: 4.5, shapes: [FurShape(rx: 2.9, ry: 2.7, seed: 39, dens: 14, len: 0.7, edgeLen: 0.9, col: { _, _, _, _ in (250, 250, 252) })])
        }
    }

    /// Сегмент ноги из меха вдоль +y: сустав — в (0, 0), длина `L`, книзу сужается.
    /// `stock` — с какой доли длины начинается «чулок» цвета `bottom`; `shade` < 1 — дальняя нога (темнее).
    func leg(_ key: String, L: Double, w: Double, top: RGB, bottom: RGB, stock: Double, seed: Int, shade: Double, len: Double = 0.9, fade: Bool = true) -> FurSprite {
        cached("leg.\(key).\(shade)") {
            let k = shade, t: RGB = (top.0 * k, top.1 * k, top.2 * k), b: RGB = (bottom.0 * k, bottom.1 * k, bottom.2 * k)
            let cy = L / 2 - 0.2
            return Fur.sprite(w: w + 5, h: L + 6, ox: (w + 5) / 2, oy: 2.5, shapes: [
                // Пух по краю только с боков и снизу: верх сегмента уходит в тело (или в бедро) без светлого шва.
                FurShape(cx: 0, cy: cy, rx: w / 2, ry: L / 2 + 0.9, egg: -0.4, seed: seed, dens: 12, len: 0.7, edgeLen: 0.75, flow: 0.9,
                         fadeTop: fade ? L * 0.45 : 0, rimK: 0.25, edgeMask: { sin($0) > -0.25 }, col: { _, uy, _, _ in Fur.mix(t, b, Fur.smooth01(L * stock - 1, L * stock + 1.5, uy + cy)) }),
            ])
        }
    }
    /// Лапа: пушистая подушечка вперёд от щиколотки.
    func paw(_ key: String, rx: Double, ry: Double, color: RGB, seed: Int, shade: Double) -> FurSprite {
        cached("paw.\(key).\(shade)") {
            let k = shade, c: RGB = (color.0 * k, color.1 * k, color.2 * k)
            return Fur.sprite(w: rx * 2 + 4, h: ry * 2 + 4, ox: rx * 0.6 + 2, oy: ry + 2, shapes: [
                FurShape(cx: rx * 0.4, cy: 0, rx: rx, ry: ry, seed: seed, dens: 14, len: 0.5, edgeLen: 0.6, flow: 0.2, rimK: 0.3, col: { _, _, _, _ in c }),
            ])
        }
    }

    // Лиса: рыжая, белая грудь и щёки, кончик хвоста белый.
    var foxBody: FurSprite {
        cached("fox.body") {
            let orange: RGB = (214, 108, 44), deep: RGB = (176, 78, 30), cream: RGB = (244, 230, 212)
            return Fur.sprite(w: 36, h: 22, ox: 18, oy: 11, shapes: [FurShape(rx: 14, ry: 7.4, egg: -0.05, seed: 41, dens: 8, len: 1.4, edgeLen: 1.1, flow: 0.3,
                col: { ux, uy, _, _ in Fur.mix(Fur.mix(orange, deep, Fur.smooth01(-2, -7, uy) * 0.5), cream, Fur.smooth01(3, 6.5, uy) * Fur.smooth01(-4, 8, ux)) })])
        }
    }
    var foxHead: FurSprite {
        cached("fox.head") {
            let orange: RGB = (222, 116, 48), white: RGB = (248, 244, 238)
            return Fur.sprite(w: 22, h: 16, ox: 9, oy: 8, shapes: [
                FurShape(rx: 6.6, ry: 5.8, seed: 43, dens: 11, len: 1, edgeLen: 1, flow: 0.25, col: { ux, uy, _, _ in Fur.mix(orange, white, Fur.smooth01(0.5, 3.5, uy) * Fur.smooth01(-3, 2, ux)) }),
                FurShape(cx: 5.6, cy: 1.4, rx: 4.6, ry: 2.6, rot: 0.08, seed: 45, dens: 12, len: 0.6, edgeLen: 0.5, flow: 0.15, edgeMask: { cos($0) > -0.3 },
                         col: { _, uy, _, _ in Fur.mix(orange, white, Fur.smooth01(-0.8, 1.2, uy)) }),
            ])
        }
    }
    var foxTail: FurSprite {
        cached("fox.tail") {
            let orange: RGB = (210, 104, 42), white: RGB = (250, 248, 244)
            return Fur.sprite(w: 28, h: 16, ox: 23, oy: 6, shapes: [FurShape(cx: -9, cy: 1, rx: 11, ry: 4.8, rot: 0.08, seed: 47, dens: 9, len: 1.6, edgeLen: 1.6, flow: 0.2,
                col: { ux, _, _, _ in Fur.mix(orange, white, Fur.smooth01(-6.5, -9.5, ux)) })])
        }
    }
}

/// Кадр гостя (перенос `drawPenguin` / `drawBird` из макета; заяц и лиса — в том же стиле).
/// Начало координат — точка опоры (на снегу), единицы макета; масштаб и отражение задаёт вызывающий.
package enum GuestPainter {
    /// Рамка битмапа кадра относительно опоры (единицы макета, y вниз), с запасом на прыжок и крылья.
    package static func frameBox(_ s: GuestSpecies) -> CGRect {
        let b = s.bodyBox
        let up: Double = s.flies ? 20 : (s == .fox ? 26 : s == .hare ? 12 : 4)
        let side: Double = s.flies ? 8 : 4
        let w = max(abs(b.minX), abs(b.maxX)) + side
        return CGRect(x: -w, y: b.minY - up, width: 2 * w, height: -b.minY + up + 5)
    }

    package static func draw(_ c: CGContext, _ g: WinterGuest, time T: Double, pal: WinterPalette, gust: Double, calm: Bool) {
        let sp = GuestSprites.shared
        switch g.species {
        case .penguin: penguin(c, g.pose, T, pal, gust, calm, sp)
        case .bullfinchMale, .bullfinchFemale: bird(c, g.pose, male: g.species == .bullfinchMale, T, pal, sp)
        case .hare: hare(c, g.pose, T, pal, calm, sp)
        case .fox: fox(c, g.pose, T, pal, gust, calm, sp)
        }
    }

    static func eye(_ c: CGContext, _ r: Double, blink: Double, lid: CGColor, iris: (UInt32, UInt32) = (0x2B3A52, 0x05070A)) {
        let path = CGPath(ellipseIn: CGRect(x: -r, y: -r * 1.08, width: 2 * r, height: 2.16 * r), transform: nil)
        DecorPainter.fillRadial(c, path, from: CGPoint(x: -0.22 * r, y: -0.3 * r), 0.1 * r, to: .zero, 1.15 * r,
                                [(0, rgb(iris.0)), (0.6, rgb(0x0C1018)), (1, rgb(iris.1))])
        c.setFillColor(CGColor(gray: 1, alpha: 0.95))
        c.fillEllipse(in: CGRect(x: -0.33 * r - 0.31 * r, y: -0.42 * r - 0.27 * r, width: 0.62 * r, height: 0.54 * r))
        c.setFillColor(CGColor(gray: 1, alpha: 0.55))
        c.fillEllipse(in: CGRect(x: 0.36 * r - 0.14 * r, y: 0.38 * r - 0.14 * r, width: 0.28 * r, height: 0.28 * r))
        if blink > 0 {
            c.setFillColor(lid)
            // Веко сверху вниз (как в макете: центр −1.1r + 1.1r·blink, высота 1.15r·blink).
            let cy = -1.1 * r + blink * 1.1 * r, ry = blink * 1.15 * r
            c.fillEllipse(in: CGRect(x: -1.1 * r, y: cy - ry, width: 2.2 * r, height: 2 * ry))
        }
    }

    static func blinkAt(_ T: Double, _ x: Double, period: Double, len: Double) -> Double {
        let t = (T * 1.07 + x * 0.01).truncatingRemainder(dividingBy: period)
        return t < len ? sin(t / len * .pi) : 0
    }

    // MARK: Пингвинёнок

    static func penguin(_ c: CGContext, _ st: GuestPose, _ T: Double, _ pal: WinterPalette, _ g: Double, _ quiet: Bool, _ P: GuestSprites) {
        let walk = st.mode == .walk, sn = sin(st.ph)
        let breath = quiet ? 0 : sin(T * 2.3), blink = blinkAt(T, st.x, period: 3.9, len: 0.16)
        DecorPainter.contact(c, 0, 0, rx: 13, ry: 3, pal, a: 0.36)
        c.saveGState()
        // Лапки.
        for (fx, ph) in [(-4.4, 1.0), (4.4, -1.0)] {
            let lift = walk ? max(0, sn * ph) * 1.8 : 0
            let foot = CGPath(ellipseIn: CGRect(x: fx + 0.6 - 3.4, y: -0.9 - lift - 1.5, width: 6.8, height: 3), transform: nil)
            DecorPainter.fillLinear(c, foot, from: CGPoint(x: 0, y: -2 - lift), to: CGPoint(x: 0, y: -lift), [(0, rgb(0x5B4E4B)), (1, rgb(0x2E2624))])
        }
        c.rotate(by: walk ? sn * 0.1 : sin(T * 0.9) * 0.015)
        c.translateBy(x: 0, y: walk ? -abs(sn) * 0.8 : 0)
        let fl = st.flap * 0.7 + (walk ? sn * 0.18 : 0) + (quiet ? 0 : sin(T * 1.7) * 0.03)
        for side in [-1.0, 1.0] {
            c.saveGState(); c.translateBy(x: side * 10.2, y: -19); c.rotate(by: -side * (0.36 + fl + g * 0.05))
            Fur.draw(c, P.penguinFlip); c.restoreGState()
        }
        c.saveGState(); c.translateBy(x: 0, y: -13.6); c.scaleBy(x: 1 + breath * 0.012, y: 1 + breath * 0.02)
        c.concatenate(CGAffineTransform(a: 1, b: 0, c: quiet ? 0 : (g * 0.03 + sin(T * 3.1) * 0.006), d: 1, tx: 0, ty: 0))
        Fur.draw(c, P.penguinBody); c.restoreGState()
        c.saveGState(); c.translateBy(x: 0, y: -24.5 - breath * 0.25); c.rotate(by: st.tilt); c.translateBy(x: 0, y: -5.8)
        Fur.draw(c, P.penguinHead)
        let gx = st.gaze * 1.1
        for ex in [-4.9, 4.9] {
            c.saveGState(); c.translateBy(x: ex + gx, y: 1.3); c.scaleBy(x: 0.8, y: 0.8)
            eye(c, 2.3, blink: blink, lid: rgb(0xF3F1F4))
            c.restoreGState()
        }
        c.saveGState(); c.translateBy(x: gx * 0.8, y: 3.1)
        let beak = CGMutablePath()
        beak.move(to: CGPoint(x: -1.5, y: -0.4)); beak.addQuadCurve(to: CGPoint(x: 1.5, y: -0.4), control: CGPoint(x: 0, y: -1.2))
        beak.addQuadCurve(to: CGPoint(x: 0, y: 2.6), control: CGPoint(x: 0.6, y: 2.2)); beak.addQuadCurve(to: CGPoint(x: -1.5, y: -0.4), control: CGPoint(x: -0.6, y: 2.2))
        DecorPainter.fillLinear(c, beak, from: CGPoint(x: 0, y: -1), to: CGPoint(x: 0, y: 2.4), [(0, rgb(0x5A4440)), (1, rgb(0x231A18))])
        c.restoreGState()
        c.restoreGState()
        c.restoreGState()
    }

    // MARK: Снегирь

    static func bird(_ c: CGContext, _ st: GuestPose, male: Bool, _ T: Double, _ pal: WinterPalette, _ B: GuestSprites) {
        let fly = st.mode == .fly
        let f = 1 + st.fluff * 0.09, breath = sin(T * 3.1 + st.x) * 0.015
        let blink = blinkAt(T * 1.06, st.x * 3, period: 4.3, len: 0.14)
        if !fly { DecorPainter.contact(c, 0, 0, rx: 7.5, ry: 1.6, pal, a: 0.3) }
        c.saveGState()
        if st.squash != 0 { c.scaleBy(x: 1 + st.squash * 0.14, y: 1 - st.squash * 0.2) }
        c.rotate(by: fly ? -0.08 : st.peck * 0.3)
        func wing(_ near: Bool) {
            c.saveGState(); c.translateBy(x: near ? 0.5 : 1.5, y: -11.5); c.scaleBy(x: 1, y: max(0.05, abs(st.wing)) * (st.wing < 0 ? -1 : 1))
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 2.5, y: 0)); p.addCurve(to: CGPoint(x: -14, y: -13), control1: CGPoint(x: 1, y: -9), control2: CGPoint(x: -6, y: -15))
            p.addLine(to: CGPoint(x: -11, y: -8.5)); p.addLine(to: CGPoint(x: -12.5, y: -6.5)); p.addLine(to: CGPoint(x: -8, y: -3)); p.closeSubpath()
            c.addPath(p); c.setFillColor(rgb(near ? 0x1A1D23 : 0x0E1014)); c.fillPath()
            // Маховые перья: тонкие светлые стержни-каёмки веером от плеча к заднему краю.
            c.saveGState(); c.addPath(p); c.clip()
            c.setStrokeColor(rgb(near ? 0x56606B : 0x2C3138, 0.9)); c.setLineWidth(0.35); c.setLineCap(.round)
            for (tx, ty) in [(-13.6, -12.2), (-12.6, -10.4), (-11.4, -8.6), (-12.0, -6.9), (-10.2, -5.0), (-8.0, -3.4)] {
                c.move(to: CGPoint(x: 1.2, y: -1.2)); c.addQuadCurve(to: CGPoint(x: tx, y: ty), control: CGPoint(x: (1.2 + tx) / 2, y: (ty - 1.2) / 2 - 1.6))
            }
            c.strokePath()
            c.restoreGState()
            if near {
                let bar = CGMutablePath()
                bar.move(to: CGPoint(x: 0.6, y: -4)); bar.addCurve(to: CGPoint(x: -6.5, y: -10.4), control1: CGPoint(x: -1.5, y: -8), control2: CGPoint(x: -4, y: -10))
                bar.addLine(to: CGPoint(x: -5.6, y: -8)); bar.addCurve(to: CGPoint(x: -0.2, y: -2.6), control1: CGPoint(x: -3.6, y: -7.4), control2: CGPoint(x: -1.6, y: -5.6))
                bar.closeSubpath(); c.addPath(bar); c.setFillColor(rgb(0xD5DBE1)); c.fillPath()
            }
            c.restoreGState()
        }
        if fly && !st.folded { wing(false) }
        let tY = fly ? -9.0 : -4.0
        let tail = CGMutablePath()
        tail.move(to: CGPoint(x: -5.5, y: -10.5)); tail.addLine(to: CGPoint(x: -14, y: tY - 2))
        tail.addQuadCurve(to: CGPoint(x: -14.2, y: tY + 1.4), control: CGPoint(x: -12.6, y: tY)); tail.addLine(to: CGPoint(x: -5, y: -6.2)); tail.closeSubpath()
        c.addPath(tail); c.setFillColor(rgb(0x16191E)); c.fillPath()
        c.saveGState(); c.translateBy(x: -6.8, y: -9.8); c.rotate(by: -0.3)
        c.setFillColor(rgb(0xF2F1ED)); c.fillEllipse(in: CGRect(x: -3, y: -2, width: 6, height: 4)); c.restoreGState()
        if !fly {
            c.setStrokeColor(rgb(0x2C3036)); c.setLineWidth(0.9); c.setLineCap(.round)
            for (a, b) in [((-0.6, -3.0), (-1.0, 0.0)), ((-2.6, 0.0), (0.6, 0.1)), ((2.0, -3.0), (2.0, 0.0)), ((0.6, 0.0), (3.6, 0.1))] {
                c.move(to: CGPoint(x: a.0, y: a.1)); c.addLine(to: CGPoint(x: b.0, y: b.1))
            }
            c.strokePath()
        }
        c.saveGState(); c.translateBy(x: 0, y: -8.7); c.scaleBy(x: f * (1 + breath), y: f * (1 + breath * 1.4))
        Fur.draw(c, B.bullfinchBody(male: male))
        if !fly || st.folded { foldedWing(c) }
        c.restoreGState()
        if fly && !st.folded { wing(true) }
        c.saveGState(); c.translateBy(x: 4.6, y: -14.3); c.rotate(by: st.peck * 0.7 + st.tilt); c.scaleBy(x: st.head == 0 ? 0.01 : st.head, y: 1)
        Fur.draw(c, B.bullfinchHead(male: male))
        let beak = CGMutablePath()
        beak.move(to: CGPoint(x: 4.6, y: -1.6)); beak.addQuadCurve(to: CGPoint(x: 7.7, y: 0.8), control: CGPoint(x: 8, y: -1))
        beak.addQuadCurve(to: CGPoint(x: 4.7, y: 1.8), control: CGPoint(x: 6.4, y: 2)); beak.closeSubpath()
        c.addPath(beak); c.setFillColor(rgb(0x16191E)); c.fillPath()
        c.translateBy(x: 2.6, y: -0.8)
        eye(c, 1.35, blink: blink, lid: rgb(0x1B1E24), iris: (0x33405A, 0x050608))
        c.restoreGState()
        c.restoreGState()
    }

    /// Сложенное крыло снегиря: плотное, из перьев — чёрные маховые с каёмкой, светлая полоса кроющих, чешуйки сверху.
    /// Координаты — от середины тела (как у спрайта тела).
    static func foldedWing(_ c: CGContext) {
        let wing = CGMutablePath()
        wing.move(to: CGPoint(x: 3.4, y: -3.6))
        wing.addCurve(to: CGPoint(x: -9.8, y: 1.4), control1: CGPoint(x: 0.4, y: -5.6), control2: CGPoint(x: -6.6, y: -4.4))
        wing.addCurve(to: CGPoint(x: 2.4, y: 1.2), control1: CGPoint(x: -6.2, y: 2.9), control2: CGPoint(x: -1.2, y: 2.7))
        wing.addQuadCurve(to: CGPoint(x: 3.4, y: -3.6), control: CGPoint(x: 4.6, y: -1.2))
        wing.closeSubpath()
        c.saveGState()
        // Мягкая тень крыла на теле.
        c.setShadow(offset: CGSize(width: 0, height: 0.4), blur: 1.2, color: CGColor(gray: 0, alpha: 0.35))
        c.addPath(wing); c.setFillColor(rgb(0x1A1D23)); c.fillPath()
        c.restoreGState()
        c.saveGState()
        c.addPath(wing); c.clip()
        DecorPainter.fillLinear(c, wing, from: CGPoint(x: 0, y: -5), to: CGPoint(x: 0, y: 2.6), [(0, rgb(0x343A44)), (0.45, rgb(0x1E2228)), (1, rgb(0x0F1114))])
        // Маховые и третьестепенные: перья лежат назад, каждое с тонкой светлой каёмкой.
        c.setLineCap(.round)
        for i in 0..<5 {
            let t = Double(i)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: -2.2 - t * 1.4, y: -3.4 + t * 0.35))
            p.addQuadCurve(to: CGPoint(x: -4.2 - t * 1.35, y: 2.2 + t * 0.05), control: CGPoint(x: -2.4 - t * 1.6, y: -0.4))
            c.addPath(p); c.setStrokeColor(rgb(0x58616D, 0.85)); c.setLineWidth(0.32); c.strokePath()
            c.addPath(p.copy(using: [CGAffineTransform(translationX: 0.35, y: 0)])!); c.setStrokeColor(rgb(0x07080A, 0.7)); c.setLineWidth(0.45); c.strokePath()
        }
        // Светлая полоса больших кроющих.
        let bar = CGMutablePath()
        bar.move(to: CGPoint(x: 1.2, y: -4.4))
        bar.addCurve(to: CGPoint(x: -0.4, y: 2.0), control1: CGPoint(x: 1.6, y: -2.2), control2: CGPoint(x: 0.6, y: 0.4))
        bar.addLine(to: CGPoint(x: -1.9, y: 2.2))
        bar.addCurve(to: CGPoint(x: -0.9, y: -4.0), control1: CGPoint(x: -0.9, y: 0.4), control2: CGPoint(x: -0.6, y: -2.0))
        bar.closeSubpath()
        DecorPainter.fillLinear(c, bar, from: CGPoint(x: 0, y: -4.4), to: CGPoint(x: 0, y: 2.2), [(0, rgb(0xE2E6EB)), (1, rgb(0xAEB6C0))])
        // Кончики кроющих — чешуйками по краю полосы.
        c.setStrokeColor(rgb(0x7D8590, 0.9)); c.setLineWidth(0.28)
        for k in 0..<5 {
            let y = -3.4 + Double(k) * 1.25, x = -1.2 + (Double(k) * 0.12) - 0.1 * Double(k * k) * 0.1
            c.move(to: CGPoint(x: x + 0.1, y: y - 0.5)); c.addQuadCurve(to: CGPoint(x: x + 0.2, y: y + 0.6), control: CGPoint(x: x - 0.7, y: y + 0.1))
        }
        c.strokePath()
        // Малые кроющие у плеча — мелкая чешуя.
        c.setStrokeColor(rgb(0x4A525D, 0.8)); c.setLineWidth(0.25)
        for (x, y) in [(2.4, -3.0), (2.6, -1.6), (2.2, -0.2), (3.2, -2.2), (3.1, -0.8)] {
            c.move(to: CGPoint(x: x + 0.5, y: y - 0.4)); c.addQuadCurve(to: CGPoint(x: x + 0.5, y: y + 0.5), control: CGPoint(x: x - 0.3, y: y))
        }
        c.strokePath()
        c.restoreGState()
        // Блик по верхней кромке.
        let top = CGMutablePath()
        top.move(to: CGPoint(x: 3.0, y: -3.7)); top.addCurve(to: CGPoint(x: -8.6, y: 0.6), control1: CGPoint(x: 0.2, y: -5.4), control2: CGPoint(x: -6.2, y: -4.0))
        c.addPath(top); c.setStrokeColor(rgb(0x8D96A2, 0.55)); c.setLineWidth(0.3); c.strokePath()
    }

    // MARK: Заяц-беляк

    static func hare(_ c: CGContext, _ st: GuestPose, _ T: Double, _ pal: WinterPalette, _ quiet: Bool, _ H: GuestSprites) {
        let hop = st.mode == .hop && st.lift > 0.2
        let air = WinterMath.clamp(st.lift / 8, 0, 1)
        let breath = quiet ? 0 : sin(T * 3.4)
        let blink = blinkAt(T * 0.93, st.x, period: 4.6, len: 0.15)
        DecorPainter.contact(c, -1, 0, rx: 14 * (1 - 0.35 * air), ry: 2.8 * (1 - 0.35 * air), pal, a: 0.34)
        c.saveGState()
        c.translateBy(x: 0, y: -st.lift)
        c.rotate(by: hop ? -0.18 * sin(air * .pi) + (st.lift > 0 ? 0.08 : 0) : 0)
        // Лапы из того же белого меха: длинная задняя стопа под бедром, тонкие передние с двумя суставами.
        // В прыжке задние вытягиваются назад, передние тянутся вперёд. Дальние — темнее, под телом.
        func hind(near: Bool) {
            let k = near ? 1.0 : 0.8
            let foot = H.leg("hare.hf", L: 8.4, w: 3.2, top: (244, 244, 247), bottom: (226, 227, 234), stock: 0.7, seed: 81, shade: k, len: 0.8)
            c.saveGState()
            c.translateBy(x: (near ? -9.2 : -10.6) - 3.5 * air, y: -2.2 - 1.5 * air)
            // Стопа лежит вперёд (ось +y сегмента → вперёд по x); в прыжке отталкивается и уходит назад-вниз.
            c.rotate(by: -.pi / 2 + 0.12 + (hop ? 2.2 * air : 0))
            Fur.draw(c, foot)
            c.restoreGState()
        }
        func front(near: Bool) {
            let k = near ? 1.0 : 0.8
            let up = H.leg("hare.fu", L: 4.6, w: 3.0, top: (246, 246, 249), bottom: (236, 236, 241), stock: 0.8, seed: 83, shade: k)
            let lo = H.leg("hare.fl", L: 4.6, w: 1.9, top: (240, 240, 244), bottom: (250, 250, 252), stock: 0.6, seed: 84, shade: k, fade: false)
            let pawS = H.paw("hare", rx: 1.7, ry: 1.05, color: (248, 248, 250), seed: 85, shade: k)
            let sh = CGPoint(x: near ? 6.6 : 5.0, y: -8.4)
            let foot = CGPoint(x: sh.x + 0.8 + 4.5 * air, y: -1.0 - 2.5 * air)
            let j = glowIK(sh.x, sh.y, foot.x, foot.y, 4.2, 4.3, -1)
            for (sp, a, b) in [(lo, j, foot), (up, sh, j)] {
                c.saveGState(); c.translateBy(x: a.x, y: a.y); c.rotate(by: atan2(b.y - a.y, b.x - a.x) - .pi / 2); Fur.draw(c, sp); c.restoreGState()
            }
            c.saveGState(); c.translateBy(x: foot.x, y: foot.y + 0.2); c.rotate(by: air * 0.6); Fur.draw(c, pawS); c.restoreGState()
        }
        hind(near: false)
        front(near: false)
        Fur.draw(c, H.hareTail, ax: 14, ay: 10.5)
        c.saveGState(); c.translateBy(x: 0, y: -11)
        c.scaleBy(x: (hop ? 1 + 0.15 * air : 1) * (1 + breath * 0.01), y: (hop ? 1 - 0.1 * air : 1) * (1 + breath * 0.015))
        Fur.draw(c, H.hareBody); c.restoreGState()
        hind(near: true)
        front(near: true)
        // Голова и уши.
        c.saveGState(); c.translateBy(x: 8.5, y: -20.5); c.rotate(by: st.tilt * 0.7 + (hop ? 0.12 * air : 0))
        let tw = st.twitch
        for (dx, rot, s) in [(-2.2, -0.55 - tw * 0.12, 0.92), (0.6, -0.25 + tw * 0.08, 1.0)] {
            c.saveGState(); c.translateBy(x: dx, y: -4); c.rotate(by: rot - (hop ? 0.35 * air : 0)); c.scaleBy(x: s, y: s)
            Fur.draw(c, H.hareEar); c.restoreGState()
        }
        Fur.draw(c, H.hareHead)
        c.saveGState(); c.translateBy(x: 2.4 + st.gaze * 0.4, y: -0.9)
        eye(c, 1.55, blink: blink, lid: rgb(0xF2F2F5), iris: (0x5A4632, 0x120C08))
        c.restoreGState()
        // Нос и усы.
        let wig = quiet ? 0 : sin(T * 9) * 0.2
        c.setFillColor(rgb(0xD9A3A8)); c.fillEllipse(in: CGRect(x: 6.1, y: 0.3 + wig, width: 1.6, height: 1.2))
        c.setStrokeColor(CGColor(gray: 0.55, alpha: 0.6)); c.setLineWidth(0.25)
        for (y1, y2) in [(1.0, 0.2), (1.2, 1.4), (1.4, 2.6)] { c.move(to: CGPoint(x: 6.6, y: y1)); c.addLine(to: CGPoint(x: 10.5, y: y2)) }
        c.strokePath()
        c.restoreGState()
        c.restoreGState()
    }

    // MARK: Лиса

    static func fox(_ c: CGContext, _ st: GuestPose, _ T: Double, _ pal: WinterPalette, _ g: Double, _ quiet: Bool, _ F: GuestSprites) {
        let trot = st.mode == .walk, pounce = st.mode == .pounce
        let ph = st.ph, breath = quiet ? 0 : sin(T * 2.6)
        let blink = blinkAt(T * 1.1, st.x, period: 4.1, len: 0.15)
        DecorPainter.contact(c, -2, 0, rx: 24 * (pounce ? 0.6 : 1), ry: 3.4, pal, a: pounce ? 0.18 : 0.34)
        c.saveGState()
        c.translateBy(x: 0, y: -st.lift)
        c.rotate(by: st.tilt)
        // Ноги из того же меха: пушистое бедро/плечо уходит в тело, голень тоньше, тёмный «чулок», пушистая лапа.
        // Рысь — диагональные пары, два сустава (как `gaitFoot` + `ik2` в макете). Дальние ноги темнее и рисуются под телом.
        let gait = ph * 0.5 / (2 * .pi), bob = trot ? -0.5 * (0.5 + 0.5 * cos(gait * 4 * .pi)) : 0
        func leg(hx: Double, hy: Double, front: Bool, ph: Double, near: Bool) {
            let k = near ? 1.0 : 0.66
            let upper = front ? F.leg("fox.fu", L: 7.6, w: 4.2, top: (210, 104, 42), bottom: (140, 66, 32), stock: 0.8, seed: 71, shade: k)
                : F.leg("fox.hu", L: 8.0, w: 5.6, top: (210, 102, 40), bottom: (160, 76, 32), stock: 0.85, seed: 73, shade: k)
            let lower = front ? F.leg("fox.fl", L: 7.0, w: 2.2, top: (150, 72, 32), bottom: (58, 38, 30), stock: 0.2, seed: 72, shade: k, fade: false)
                : F.leg("fox.hl", L: 6.6, w: 2.4, top: (176, 84, 34), bottom: (58, 38, 30), stock: 0.35, seed: 74, shade: k, fade: false)
            let pawS = F.paw("fox", rx: 1.55, ry: 0.85, color: (52, 36, 29), seed: 75, shade: k)
            let hip = CGPoint(x: hx, y: hy + bob)
            var foot: CGPoint, down = true
            if pounce {
                foot = CGPoint(x: hx + (front ? 5 : -6), y: hy + 8.6)
                down = false
            } else {
                let f = glowGaitFoot(gait, ph, duty: 0.5, amp: trot ? 3.4 : 0, lift: front ? 2.4 : 2)
                foot = CGPoint(x: hx + (front ? 0.6 : -0.4) + f.dx, y: f.dy - 1.1)
                down = f.down
            }
            let (L1, L2) = front ? (7.2, 7.0) : (7.7, 6.6)
            let j = glowIK(hip.x, hip.y, foot.x, foot.y, L1, L2, front ? -1 : 1)
            func seg(_ sp: FurSprite, _ a: CGPoint, _ b: CGPoint) {
                c.saveGState(); c.translateBy(x: a.x, y: a.y); c.rotate(by: atan2(b.y - a.y, b.x - a.x) - .pi / 2); Fur.draw(c, sp); c.restoreGState()
            }
            seg(lower, j, foot)
            seg(upper, hip, j)
            c.saveGState(); c.translateBy(x: foot.x, y: foot.y + 0.3); c.rotate(by: down ? 0 : 0.8); Fur.draw(c, pawS); c.restoreGState()
        }
        // Пары по диагонали: ближняя задняя с дальней передней.
        leg(hx: -10.4, hy: -15.4, front: false, ph: 0.5, near: false)
        leg(hx: 8.6, hy: -15.0, front: true, ph: 0, near: false)
        // Хвост — пышный, покачивается.
        let swish = quiet ? 0 : sin(T * 1.6) * 0.08 + g * 0.1 + (trot ? sin(ph * 0.5) * 0.05 : 0)
        c.saveGState(); c.translateBy(x: -12, y: -17); c.rotate(by: 0.32 + swish + (pounce ? -0.4 : 0))
        Fur.draw(c, F.foxTail); c.restoreGState()
        c.saveGState(); c.translateBy(x: 0, y: -17 + bob); c.scaleBy(x: 1 + breath * 0.008, y: 1 + breath * 0.016)
        Fur.draw(c, F.foxBody); c.restoreGState()
        leg(hx: -8.6, hy: -15.2, front: false, ph: 0, near: true)
        leg(hx: 10.4, hy: -14.8, front: true, ph: 0.5, near: true)
        // Голова, уши, морда.
        c.saveGState(); c.translateBy(x: 13, y: -21.5 + bob); c.rotate(by: st.tilt * 0.4 + (pounce ? 0.5 : 0) + (st.mode == .stand ? st.gaze * 0.06 : 0))
        for (ex, rot) in [(-3.6, -0.25), (0.4, 0.05)] {
            c.saveGState(); c.translateBy(x: ex, y: -4.2); c.rotate(by: rot + st.twitch * 0.1)
            let ear = CGMutablePath()
            ear.move(to: CGPoint(x: -2.4, y: 0.6)); ear.addQuadCurve(to: CGPoint(x: 0.2, y: -6.4), control: CGPoint(x: -1.6, y: -4))
            ear.addQuadCurve(to: CGPoint(x: 2.6, y: 0.8), control: CGPoint(x: 1.8, y: -3.6)); ear.closeSubpath()
            DecorPainter.fillLinear(c, ear, from: CGPoint(x: 0, y: -6.4), to: CGPoint(x: 0, y: 0.8), [(0, rgb(0x2A1C16)), (0.45, rgb(0x9A4A20)), (1, rgb(0xD06A2C))])
            c.restoreGState()
        }
        Fur.draw(c, F.foxHead)
        c.setFillColor(rgb(0x18120F)); c.fillEllipse(in: CGRect(x: 9.6, y: 0.4, width: 2.2, height: 1.8))
        c.saveGState(); c.translateBy(x: 2.6 + st.gaze * 0.3, y: -1.6)
        eye(c, 1.15, blink: blink, lid: rgb(0xC4602A), iris: (0xC98A2E, 0x140C06))
        c.restoreGState()
        c.restoreGState()
        c.restoreGState()
    }
}
