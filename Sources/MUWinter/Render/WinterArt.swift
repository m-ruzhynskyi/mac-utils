import CoreGraphics
import Foundation

/// Цвета снега для светлой и тёмной темы (как `PAL` в макете).
package struct WinterPalette: Sendable {
    package let dark: Bool
    package let top: CGColor
    package let mid: CGColor
    package let shade: CGColor
    package let deep: CGColor
    package let rim: CGColor
    package let wire: CGColor
    private let topRGB: (Double, Double, Double)
    private let shadowRGB: (Double, Double, Double)

    package init(dark: Bool) {
        self.dark = dark
        if dark {
            top = rgb(0xE4ECF7); mid = rgb(0xBACADD); shade = rgb(0x7990AF); deep = rgb(0x506687)
            rim = CGColor(srgbRed: 240 / 255, green: 246 / 255, blue: 1, alpha: 0.8); wire = rgb(0x4E7459)
            topRGB = (228, 236, 247); shadowRGB = (2, 8, 22)
        } else {
            top = rgb(0xFFFFFF); mid = rgb(0xEEF3F9); shade = rgb(0xC5D4E5); deep = rgb(0x9DB2CB)
            rim = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95); wire = rgb(0x2D4A37)
            topRGB = (255, 255, 255); shadowRGB = (44, 70, 108)
        }
    }

    package func topA(_ a: Double) -> CGColor { CGColor(srgbRed: topRGB.0 / 255, green: topRGB.1 / 255, blue: topRGB.2 / 255, alpha: a) }
    package func shadow(_ a: Double) -> CGColor {
        CGColor(srgbRed: shadowRGB.0 / 255, green: shadowRGB.1 / 255, blue: shadowRGB.2 / 255, alpha: dark ? min(1, a * 1.6) : a)
    }
}

package func rgb(_ hex: UInt32, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: a)
}

package func rgbScaled(_ hex: UInt32, _ f: Double) -> CGColor {
    func ch(_ v: UInt32) -> Double { min(255, max(0, Double(v) * f)) / 255 }
    return CGColor(srgbRed: ch(hex >> 16 & 255), green: ch(hex >> 8 & 255), blue: ch(hex & 255), alpha: 1)
}

/// Битмап-контекст, в котором рисуют в координатах «y вниз» (как макет), а картинка выходит правильной стороной вверх.
package enum WinterBitmap {
    package static func make(width: Double, height: Double, scale: Double, draw: (CGContext) -> Void) -> CGImage? {
        let w = max(1, Int((width * scale).rounded(.up))), h = max(1, Int((height * scale).rounded(.up)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        draw(ctx)
        return ctx.makeImage()
    }
}

/// Спрайты: рисуются один раз на тему, в кадре только выводятся (как `sprites()` в макете).
package final class WinterSprites {
    package let dark: Bool
    package let far: CGImage
    package let mid: CGImage
    package let bokeh: CGImage
    package let crystal: CGImage
    private var glows: [UInt32: CGImage] = [:]
    private var bulbs: [String: CGImage] = [:]

    package init(dark: Bool) {
        self.dark = dark
        let e: (Double, Double, Double) = dark ? (255, 255, 255) : (120, 150, 190)
        func c(_ v: (Double, Double, Double), _ a: Double) -> CGColor { CGColor(srgbRed: v.0 / 255, green: v.1 / 255, blue: v.2 / 255, alpha: a) }
        let white = (255.0, 255.0, 255.0)
        far = Self.radial(48, [(0, c(white, 1)), (0.28, c(white, 0.8)), (0.6, c(e, dark ? 0.18 : 0.2)), (1, c(e, 0))])
        mid = Self.radial(48, [(0, c(white, 1)), (0.38, c(white, 0.95)), (0.6, c(e, dark ? 0.25 : 0.28)), (1, c(e, 0))])
        bokeh = Self.radial(96, [(0, c(white, 0.5)), (0.45, c(white, 0.42)), (0.72, c(dark ? white : (235, 242, 250), 0.2)), (1, c(white, 0))])
        crystal = WinterBitmap.make(width: 64, height: 64, scale: 1) { x in
            x.translateBy(x: 32, y: 32)
            x.setStrokeColor(CGColor(gray: 1, alpha: 1))
            x.setLineCap(.round)
            x.setShadow(offset: .zero, blur: 4, color: dark ? CGColor(gray: 1, alpha: 0.7) : CGColor(srgbRed: 110 / 255, green: 140 / 255, blue: 185 / 255, alpha: 0.9))
            for _ in 0..<6 {
                x.rotate(by: .pi / 3)
                x.setLineWidth(2.6)
                x.beginPath()
                x.move(to: CGPoint(x: 0, y: 0)); x.addLine(to: CGPoint(x: 0, y: -26))
                x.move(to: CGPoint(x: 0, y: -11)); x.addLine(to: CGPoint(x: -6, y: -17))
                x.move(to: CGPoint(x: 0, y: -11)); x.addLine(to: CGPoint(x: 6, y: -17))
                x.move(to: CGPoint(x: 0, y: -19)); x.addLine(to: CGPoint(x: -4, y: -23))
                x.move(to: CGPoint(x: 0, y: -19)); x.addLine(to: CGPoint(x: 4, y: -23))
                x.strokePath()
            }
            x.setFillColor(CGColor(gray: 1, alpha: 1))
            x.fillEllipse(in: CGRect(x: -3.5, y: -3.5, width: 7, height: 7))
        }!
    }

    static func radial(_ n: Int, _ stops: [(CGFloat, CGColor)]) -> CGImage {
        WinterBitmap.make(width: Double(n), height: Double(n), scale: 1) { x in
            let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
            let c = CGPoint(x: Double(n) / 2, y: Double(n) / 2)
            x.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(n) / 2, options: [])
        }!
    }

    /// Ком снега (как `clump()` в макете): неровный шар с градиентом сверху вниз. 8 вариантов формы.
    package private(set) lazy var clumps: [CGImage] = (0..<8).map { seed in
        let pal = WinterPalette(dark: dark)
        return WinterBitmap.make(width: 24, height: 24, scale: 2) { x in
            var r = WinterRandom(seed: Double(seed * 17 + 3))
            let n = 11, rad = 10.0
            let pts = (0..<n).map { i -> CGPoint in
                let a = Double(i) / Double(n) * 2 * .pi, k = rad * (0.8 + r.next() * 0.35)
                return CGPoint(x: 12 + cos(a) * k, y: 12 + sin(a) * k)
            }
            let p = CGMutablePath()
            p.move(to: CGPoint(x: (pts[n - 1].x + pts[0].x) / 2, y: (pts[n - 1].y + pts[0].y) / 2))
            for i in 0..<n {
                let a = pts[i], b = pts[(i + 1) % n]
                p.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
            }
            x.addPath(p)
            x.clip()
            let g = CGGradient(colorsSpace: nil, colors: [pal.top, pal.mid, pal.shade] as CFArray, locations: [0, 0.55, 1])!
            x.drawLinearGradient(g, start: CGPoint(x: 0, y: 1), end: CGPoint(x: 0, y: 23), options: [])
        }!
    }

    /// Ореол огонька цвета `hex` (как `glow()` в макете).
    package func glow(_ hex: UInt32) -> CGImage {
        if let g = glows[hex] { return g }
        let g = Self.radial(64, [(0, rgb(hex)), (0.16, rgb(hex, 0.8)), (0.42, rgb(hex, 0.22)), (1, rgb(hex, 0))])
        glows[hex] = g
        return g
    }

    /// Лампочка (без ореола): цоколь сверху, стекло — шар, звёздочка или ёлочка. Размер 12×14 pt, точка подвеса — (6, 0).
    package static let bulbSize = CGSize(width: 12, height: 14)

    package func bulb(_ kind: GarlandBulb.Kind, color hex: UInt32, scale: Double = 2) -> CGImage {
        let key = "\(kind.rawValue)-\(hex)-\(scale)"
        if let b = bulbs[key] { return b }
        let img = WinterBitmap.make(width: Self.bulbSize.width, height: Self.bulbSize.height, scale: scale) { x in
            x.translateBy(x: 6, y: 0)
            x.setFillColor(rgb(0x2B3B30))
            x.fill(CGRect(x: -1.6, y: 0, width: 3.2, height: 2.6))
            let path = CGMutablePath()
            switch kind {
            case .star:
                for i in 0..<10 {
                    let a = -Double.pi / 2 + Double(i) * .pi / 5, r = i % 2 == 1 ? 2.0 : 4.6
                    let p = CGPoint(x: cos(a) * r, y: 7 + sin(a) * r)
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                path.closeSubpath()
            case .tree:
                path.move(to: CGPoint(x: 0, y: 2.4)); path.addLine(to: CGPoint(x: 4.4, y: 10.5)); path.addLine(to: CGPoint(x: -4.4, y: 10.5))
                path.closeSubpath()
            case .bulb:
                path.addEllipse(in: CGRect(x: -3.3, y: 2.2, width: 6.6, height: 9.6))
            }
            let col: UInt32 = kind == .tree ? 0x5FB36B : hex
            let hot: UInt32 = kind == .tree ? 0xC9F2C0 : 0xFFF8E0
            let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                               colors: [rgb(hot), rgb(col), rgbScaled(col, 0.62)] as CFArray, locations: [0, 0.4, 1])!
            x.saveGState()
            x.addPath(path)
            x.clip()
            x.drawRadialGradient(g, startCenter: CGPoint(x: -0.8, y: 5.6), startRadius: 0.3, endCenter: CGPoint(x: 0, y: 7), endRadius: 5.4,
                                 options: [.drawsAfterEndLocation])
            x.restoreGState()
            x.saveGState()
            x.translateBy(x: -1.2, y: 5.2)
            x.rotate(by: -0.3)
            x.setFillColor(CGColor(gray: 1, alpha: 0.7))
            x.fillEllipse(in: CGRect(x: -0.8, y: -1.6, width: 1.6, height: 3.2))
            x.restoreGState()
        }!
        bulbs[key] = img
        return img
    }
}
