import CoreGraphics
import Foundation
import ImageIO
import QuartzCore
import UniformTypeIdentifiers
@testable import MUWinter

/// Тестовый «рабочий стол» для офскрин-снимков: небо, холмы, два окна, Док и строка меню (как сцена Mac в макете),
/// поверх — настоящие слои оверлея (`WinterLayerRenderer`), отрендеренные без окна на экране.
enum WinterStage {
    static let size = CGSize(width: 1440, height: 900)
    static let menuBar = 24.0
    static let notes = CGRect(x: 120, y: 230, width: 650, height: 390)
    static let report = CGRect(x: 690, y: 300, width: 620, height: 370)
    static let dock = CGRect(x: 400, y: 826, width: 640, height: 68)

    static var windows: [WinterWindow] {
        // Спереди назад: «Отчёт» поверх «Заметок».
        [WinterWindow(id: 202, pid: 900, frame: report), WinterWindow(id: 101, pid: 901, frame: notes)]
    }

    static var geometry: WinterScreenGeometry {
        WinterScreenGeometry(key: "main", frame: CGRect(origin: .zero, size: size), menuBarHeight: menuBar)
    }

    /// Сцена, «простоявшая» `minutes` минут: сугробы наросли, снег в воздухе разошёлся.
    static func scene(settings: WinterSettings = WinterSettings(), minutes: Double = 20, windows: [WinterWindow]? = nil) -> WinterScene {
        var s = settings
        s.enabled = true
        var scene = WinterScene(geometry: geometry, seed: 5)
        let wins = windows ?? self.windows
        scene.updateSurfaces(windows: wins, dock: WinterDockInfo(frame: dock), settings: s, rules: WinterSurfaceRules(ownPID: 1),
                             ownWindowIDs: [], now: 0)
        scene.advanceGrowth(seconds: minutes * 60, density: s.density)
        let count = SnowField.target(width: size.width, height: size.height, settings: s)
        var t = 0.0
        for _ in 0..<90 {
            t += 1.0 / 30
            scene.step(dt: 1.0 / 30, time: t, settings: s, running: true, calm: false, flakeCount: count)
        }
        return scene
    }

    // MARK: Рисование

    static func render(scene: WinterScene, settings: WinterSettings = WinterSettings(), dark: Bool, time: Double = 3,
                       scale: Double = WinterStage.shotScale, background: Bool = true) -> CGImage {
        let renderer = WinterLayerRenderer(dark: dark, scale: scale)
        let garland = settings.garlandOn ? Garland(width: size.width, y0: menuBar, settings: settings, calm: false) : nil
        renderer.render(scene: scene, garland: garland, time: time, gust: 0.3, calm: false, drawSnow: settings.snowOn)
        let w = Int(size.width * scale), h = Int(size.height * scale)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if background {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
            drawDesktop(ctx, dark: dark)
            ctx.restoreGState()
        }
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        renderer.renderSnapshot(in: ctx, scene: scene, time: time, calm: false)
        return ctx.makeImage()!
    }

    static func drawDesktop(_ c: CGContext, dark: Bool) {
        let W = size.width, H = size.height
        func col(_ hex: UInt32, _ a: Double = 1) -> CGColor { rgb(hex, a) }
        let sky = CGGradient(colorsSpace: nil, colors: (dark ? [col(0x070D18), col(0x1C2C45)] : [col(0xA9C2DD), col(0xE4ECF4)]) as CFArray, locations: [0, 0.8])!
        c.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: H), options: [.drawsAfterEndLocation])
        if dark {
            var r = WinterRandom(seed: 11)
            c.setFillColor(CGColor(gray: 1, alpha: 0.8))
            for _ in 0..<70 { let s = 0.8 + r.next() * 1.6; c.fillEllipse(in: CGRect(x: r.next() * W, y: 50 + r.next() * 420, width: s, height: s)) }
            c.setFillColor(col(0xF2F0E6)); c.fillEllipse(in: CGRect(x: 1205, y: 105, width: 54, height: 54))
        }
        // Дальние холмы и ближний склон.
        let far = CGMutablePath()
        far.move(to: CGPoint(x: 0, y: H))
        var x = 0.0
        while x <= W { far.addLine(to: CGPoint(x: x, y: 580 - 34 * sin(x * 0.008 + 0.6) - 20 * sin(x * 0.021 + 2))); x += 12 }
        far.addLine(to: CGPoint(x: W, y: H)); far.closeSubpath()
        c.addPath(far); c.setFillColor(dark ? col(0x16243A) : col(0xB7CADF)); c.fillPath()
        let near = CGMutablePath()
        near.move(to: CGPoint(x: 0, y: 706))
        near.addQuadCurve(to: CGPoint(x: 607, y: 680), control: CGPoint(x: 315, y: 598))
        near.addQuadCurve(to: CGPoint(x: W, y: 688), control: CGPoint(x: 1000, y: 620))
        near.addLine(to: CGPoint(x: W, y: H)); near.addLine(to: CGPoint(x: 0, y: H)); near.closeSubpath()
        c.addPath(near); c.setFillColor(dark ? col(0x22344F) : col(0xBFD0E2)); c.fillPath()
        // Окна: «Заметки» сзади, «Отчёт» спереди.
        for (f, title) in [(notes, "Заметки"), (report, "Отчёт за ноябрь")] {
            // Тень окна — несколько полупрозрачных слоёв (размытие CG на весь кадр слишком медленное для тестов).
            for k in stride(from: 24.0, through: 2, by: -4) {
                c.addPath(CGPath(roundedRect: f.insetBy(dx: -k * 0.6, dy: -k * 0.6).offsetBy(dx: 0, dy: 10), cornerWidth: 12 + k, cornerHeight: 12 + k, transform: nil))
                c.setFillColor(CGColor(srgbRed: 11 / 255, green: 24 / 255, blue: 48 / 255, alpha: (dark ? 0.6 : 0.2) / 7))
                c.fillPath()
            }
            c.addPath(CGPath(roundedRect: f, cornerWidth: 12, cornerHeight: 12, transform: nil))
            c.setFillColor(dark ? col(0x171A1F) : col(0xFFFFFF)); c.fillPath()
            c.addPath(CGPath(roundedRect: f, cornerWidth: 12, cornerHeight: 12, transform: nil))
            c.setStrokeColor(dark ? col(0x2A2F37) : col(0xD9DDD3)); c.setLineWidth(1); c.strokePath()
            c.setFillColor(dark ? col(0x2A2F37) : col(0xD9DDD3)); c.fill(CGRect(x: f.minX, y: f.minY + 52, width: f.width, height: 1))
            for (i, hex) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
                c.setFillColor(col(UInt32(hex))); c.fillEllipse(in: CGRect(x: f.minX + 18 + Double(i) * 20, y: f.minY + 20, width: 12, height: 12))
            }
            _ = title
            for i in 0..<Int((f.height - 90) / 34) {
                let w = (f.width - 64) * [0.9, 0.7, 0.82, 0.55][i % 4]
                c.addPath(CGPath(roundedRect: CGRect(x: f.minX + 32, y: f.minY + 84 + Double(i) * 34, width: w, height: 12), cornerWidth: 6, cornerHeight: 6, transform: nil))
                c.setFillColor(dark ? col(0x1F2329) : col(0xEEF0EA)); c.fillPath()
            }
        }
        // Док.
        c.addPath(CGPath(roundedRect: dock, cornerWidth: 22, cornerHeight: 22, transform: nil))
        c.setFillColor(dark ? col(0x171A1F, 0.82) : CGColor(gray: 1, alpha: 0.82)); c.fillPath()
        for (i, hex) in [0x4C8DF6, 0x34C759, 0xFF9F0A, 0xAF52DE, 0xFF5F57, 0x5AC8FA, 0x8E8E93].enumerated() {
            c.addPath(CGPath(roundedRect: CGRect(x: dock.minX + 24 + Double(i) * 86, y: dock.minY + 9, width: 52, height: 52), cornerWidth: 13, cornerHeight: 13, transform: nil))
            c.setFillColor(col(UInt32(hex))); c.fillPath()
        }
        // Строка меню.
        c.setFillColor(dark ? col(0x171A1F, 0.82) : CGColor(gray: 1, alpha: 0.82))
        c.fill(CGRect(x: 0, y: 0, width: W, height: menuBar))
    }

    // MARK: Файлы

    /// Снимки для людей — в @2x; в обычном прогоне тестов хватает @1x (рендер слоёв офскрин небыстрый).
    static var shotScale: Double { ProcessInfo.processInfo.environment["MU_WINTER_SHOTS"] == nil ? 1 : 2 }

    /// Куда класть снимки: `MU_WINTER_SHOTS` (например `.audit/winter-design/shots-app`), иначе временная папка.
    static var shotsDir: URL {
        if let p = ProcessInfo.processInfo.environment["MU_WINTER_SHOTS"], !p.isEmpty { return URL(fileURLWithPath: p, isDirectory: true) }
        return FileManager.default.temporaryDirectory.appendingPathComponent("mu-winter-shots", isDirectory: true)
    }

    @discardableResult
    static func write(_ image: CGImage, name: String) -> URL {
        let dir = shotsDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name + ".png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return url
    }

    /// Пиксель (RGBA 0…255) в точке экрана (pt).
    static func pixel(_ image: CGImage, x: Double, y: Double, scale: Double = WinterStage.shotScale) -> (r: Int, g: Int, b: Int, a: Int) {
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x * scale, y: -(Double(image.height) - y * scale - 1), width: Double(image.width), height: Double(image.height)))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return (Int(p[0]), Int(p[1]), Int(p[2]), Int(p[3]))
    }
}
