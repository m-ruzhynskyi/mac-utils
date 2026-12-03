import CoreGraphics
import ImageIO
import XCTest
@testable import MUWinter

/// Этап 5: сияющие звери — олень, лиса, сова из света. Поведение, искры, следы, настройки, кропы.
final class WinterGlowTests: XCTestCase {
    private func run(_ s: inout WinterScene, from t0: Double, to t1: Double, calm: Bool = false, check: ((WinterScene, Double) -> Void)? = nil) {
        var t = t0
        while t < t1 {
            t += 1.0 / 30
            s.step(dt: 1.0 / 30, time: t, settings: WinterSettings(), running: true, calm: calm, flakeCount: 0)
            check?(s, t)
        }
    }

    func testDeerWalksOnGroundBesideDockAndLeaves() throws {
        var s = WinterStage.scene(minutes: 30)
        XCTAssertTrue(s.summonGlow(.deer, time: 0))
        XCTAssertFalse(s.summonGlow(.owl, time: 0), "не больше одного зверя на экран")
        let dock = WinterStage.dock
        var modes = Set<GlowPose.Mode>(), maxSparks = 0, prints = 0
        run(&s, from: 0, to: 17) { sc, _ in
            maxSparks = max(maxSparks, sc.glow.sparks.count)
            prints = max(prints, sc.glow.prints.count)
            guard let b = sc.glow.beast else { return }
            modes.insert(b.pose.mode)
            XCTAssertEqual(b.groundY, sc.ground!.top(atX: b.pose.x) + 0.6, accuracy: 1e-6, "идёт по сугробу")
            if b.pose.a > 0.5 { XCTAssertTrue(b.pose.x < dock.minX - 20 || b.pose.x > dock.maxX + 20, "в стороне от Дока") }
        }
        XCTAssertTrue(modes.isSuperset(of: [.stand, .walk]))
        XCTAssertNil(s.glow.beast, "ушёл и растаял")
        XCTAssertGreaterThan(maxSparks, 40, "вспышка и искры с края")
        XCTAssertLessThanOrEqual(maxSparks, WinterConstants.glowMaxSparks)
        XCTAssertGreaterThan(prints, 1, "следы-искры")
        run(&s, from: 17, to: 21)
        XCTAssertTrue(s.glow.isEmpty, "искры и следы погасли")
        XCTAssertTrue(s.summonGlow(.fox, time: 21), "экран свободен — можно звать снова")
    }

    /// Ни хвост, ни морда не заходят на Док: опора идёт с отступом на вылет тела.
    func testGroundBeastsBodyStaysOffDock() {
        let dock = WinterStage.dock
        for kind in [GlowKind.fox, .deer] {
            var s = WinterStage.scene(minutes: 30)
            for visit in 0..<4 {
                // Подряд несколько выходов: направление каждый раз выбирается заново.
                let t0 = Double(visit) * 30
                XCTAssertTrue(s.summonGlow(kind, time: t0))
                let pad = (kind == .deer ? 26.0 : 44.0) * kind.scale
                run(&s, from: t0, to: t0 + kind.duration + 4) { sc, _ in
                    guard let b = sc.glow.beast, b.pose.a > 0.05 else { return }
                    XCTAssertTrue(b.pose.x + pad <= dock.minX || b.pose.x - pad >= dock.maxX, "\(kind): тело на Доке, x \(b.pose.x)")
                }
            }
        }
    }

    func testDeerGrazesThenLooksUp() {
        var s = WinterStage.scene(minutes: 30)
        s.summonGlow(.deer, time: 0)
        run(&s, from: 0, to: 10.5)
        XCTAssertEqual(s.glow.beast?.pose.neck ?? 0, 1.5, accuracy: 0.1, "щиплет снег")
        run(&s, from: 10.5, to: 12.4)
        XCTAssertEqual(s.glow.beast?.pose.neck ?? 1, 0, accuracy: 0.05, "поднял голову")
    }

    func testOwlPerchesOnWindowEdgeAndRidesWithIt() throws {
        var s = WinterStage.scene(minutes: 30)
        XCTAssertTrue(s.summonGlow(.owl, time: 0))
        let b = try XCTUnwrap(s.glow.beast)
        guard case let .window(id) = b.perch else { return XCTFail("сова садится на окно") }
        let frame = WinterStage.windows.first { $0.id == id }!.frame
        if id == s.frontWindowID { XCTAssertGreaterThanOrEqual(b.perchPoint.x, frame.minX + WinterConstants.titleButtonsZone, "не на кнопки заголовка") }
        run(&s, from: 0, to: 6)
        let p = try XCTUnwrap(s.glow.beast?.pose)
        XCTAssertEqual(p.mode, .perch)
        XCTAssertEqual(p.y, s.windowDrifts[id]!.top(atX: p.x) + 0.5, accuracy: 1e-6)
        // Окно сдвинули — сова едет с кромкой.
        let moved = WinterStage.windows.map { $0.id == id ? WinterWindow(id: id, pid: $0.pid, frame: $0.frame.offsetBy(dx: 40, dy: 30)) : $0 }
        s.updateSurfaces(windows: moved, dock: WinterDockInfo(frame: WinterStage.dock), settings: WinterSettings(), rules: WinterSurfaceRules(ownPID: 1), ownWindowIDs: [], now: 6)
        run(&s, from: 6, to: 6.2)
        XCTAssertEqual(s.glow.beast!.pose.x, p.x + 40, accuracy: 0.5)
        XCTAssertEqual(s.glow.beast!.pose.y, s.windowDrifts[id]!.top(atX: s.glow.beast!.pose.x) + 0.5, accuracy: 1e-6)
        run(&s, from: 6.2, to: 13.5)
        XCTAssertNil(s.glow.beast, "улетела за край")
    }

    func testCalmMeansNoSparksAndRemoveDismisses() {
        var s = WinterStage.scene(minutes: 30)
        s.summonGlow(.fox, time: 0)
        run(&s, from: 0, to: 4, calm: true)
        XCTAssertTrue(s.glow.sparks.isEmpty && s.glow.prints.isEmpty, "«Уменьшить движение» — без искр")
        XCTAssertNotNil(s.glow.beast)
        s.removeAllDecor(time: 4)
        XCTAssertNil(s.glow.beast)
    }

    func testPoseFormulasMatchMockup() {
        var b = GlowBeast(kind: .fox, start: 0)
        b.x0 = 100; b.x1 = 250; b.x2 = 500
        XCTAssertEqual(b.poseAt(0.4).a, 0.5, accuracy: 1e-9)
        XCTAssertEqual(b.poseAt(2.9).x, 175, accuracy: 1e-9)
        XCTAssertEqual(b.poseAt(2.9).mode, .trot)
        XCTAssertEqual(b.poseAt(6).look, 1, accuracy: 1e-9)
        XCTAssertEqual(b.poseAt(12.2).a, 0.5, accuracy: 1e-9)
        XCTAssertEqual(b.poseAt(12.7).mode, .gone)
        let f = glowGaitFoot(0.25, 0, duty: 0.5, amp: 6.6, lift: 3)
        XCTAssertTrue(f.down)
        XCTAssertEqual(f.dx, 0, accuracy: 1e-9)
    }

    func testGlowSettings() throws {
        let d = WinterSettings()
        XCTAssertEqual(d.glowKinds, [.deer, .fox, .owl])
        XCTAssertTrue(d.glowAuto)
        XCTAssertEqual(d.glowInterval, 30)
        XCTAssertEqual(d.glowAlpha, 1, accuracy: 1e-9)
        let old = try JSONDecoder().decode(WinterSettings.self, from: Data(#"{"glowKinds":["owl","unicorn"],"glowInterval":5,"glowBrightness":9}"#.utf8))
        XCTAssertEqual(old.glowKinds, [.owl])
        XCTAssertEqual(old.glowInterval, 30)
        XCTAssertEqual(old.glowBrightness, 5)
    }

    /// Крупные кропы: каждый зверь в нескольких позах, светлая и тёмная темы (из полного кадра, ×2).
    func testGlowCrops() {
        let plan: [(GlowKind, [Double])] = [(.deer, [1.0, 4.0, 10.5, 14.4]), (.fox, [0.6, 3.0, 6.5, 11.6]), (.owl, [3.0, 6.0, 7.5, 11.0])]
        let cell = CGSize(width: 260, height: 200), scale = 2.0, zoom = 2.0
        for (kind, times) in plan {
            for dark in [false, true] {
                let W = Int(cell.width * Double(times.count) * scale * zoom), H = Int(cell.height * scale * zoom)
                let out = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                out.interpolationQuality = .high
                var s = WinterStage.scene(minutes: 30)
                XCTAssertTrue(s.summonGlow(kind, time: 0))
                var t = 0.0
                for (i, u) in times.enumerated() {
                    run(&s, from: t, to: u)
                    t = u
                    guard let b = s.glow.beast else { XCTFail("\(kind) на месте в \(u)"); continue }
                    let img = WinterStage.render(scene: s, dark: dark, time: u, scale: scale)
                    let c = b.center
                    let r = CGRect(x: (c.x - cell.width / 2) * scale, y: (c.y - cell.height * 0.55) * scale, width: cell.width * scale, height: cell.height * scale)
                    if let piece = img.cropping(to: r) {
                        out.draw(piece, in: CGRect(x: Double(i) * cell.width * scale * zoom, y: 0, width: cell.width * scale * zoom, height: Double(H)))
                    }
                    // Зверь виден: в кропе есть светлые голубые пиксели света.
                    var lit = 0
                    for dx in stride(from: -20.0, through: 20, by: 4) {
                        for dy in stride(from: -12.0, through: 12, by: 4) {
                            let p = WinterStage.pixel(img, x: c.x + dx, y: c.y + dy, scale: scale)
                            if dark ? (p.b > 170 && p.b >= p.r) : (p.b > p.r + 25) { lit += 1 }
                        }
                    }
                    XCTAssertGreaterThan(lit, 3, "\(kind) в \(u) виден (\(dark ? "тёмная" : "светлая"))")
                }
                WinterStage.write(out.makeImage()!, name: "winter-mac-glow-\(kind.rawValue)-\(dark ? "dark" : "light")")
            }
        }
    }

    /// Кадр сцены в прямоугольнике экрана (pt, y вниз) с любым увеличением — без растра на весь экран.
    static func renderCrop(scene: WinterScene, dark: Bool, time: Double, rect: CGRect, scale: Double) -> CGImage {
        let renderer = WinterLayerRenderer(dark: dark, scale: scale)
        renderer.render(scene: scene, garland: nil, time: time, gust: 0.3, calm: false, drawSnow: false)
        let w = Int(rect.width * scale), h = Int(rect.height * scale)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: scale, y: -scale); ctx.translateBy(x: -rect.minX, y: -rect.minY)
        WinterStage.drawDesktop(ctx, dark: dark)
        ctx.restoreGState()
        ctx.scaleBy(x: scale, y: scale); ctx.translateBy(x: -rect.minX, y: -(WinterStage.size.height - rect.maxY))
        renderer.renderSnapshot(in: ctx, scene: scene, time: time, calm: false)
        return ctx.makeImage()!
    }

    /// Коллаж «макет v6 | застосунок»: те же позы в том же масштабе, светлая и тёмная темы.
    /// Кадры макета — из каталога `MU_WINTER_V6` (.audit/winter-design/shots-v6), без него тест пропускается.
    func testGlowVsMockupCollage() throws {
        guard let dir = ProcessInfo.processInfo.environment["MU_WINTER_V6"] else { throw XCTSkip("нет MU_WINTER_V6") }
        // (кадр макета, зверь, u, пикселей макета на единицу, сдвиг центра кадра в единицах)
        let plan: [(String, GlowKind, Double, Double, CGPoint)] = [
            ("fox-trot", .fox, 3.0, 7.5, CGPoint(x: -6, y: -4)), ("fox-look", .fox, 6.5, 7.5, CGPoint(x: -6, y: -4)),
            ("deer-walk", .deer, 4.0, 5.8, CGPoint(x: 0, y: -16)), ("deer-graze", .deer, 10.5, 5.8, CGPoint(x: 0, y: -6)),
            ("owl-perch", .owl, 6.0, 7.4, CGPoint(x: 0, y: -4)), ("owl-fly", .owl, 2.0, 7.0, CGPoint(x: 0, y: 0)),
        ]
        var rows: [(CGImage, CGImage, GlowKind)] = []
        for (name, kind, u, k, off) in plan {
            for dark in [false, true] {
                let url = URL(fileURLWithPath: dir).appendingPathComponent("v6-crop-\(name)-\(dark ? "dark" : "light").png")
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let mock = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                    XCTFail("нет \(url.lastPathComponent)"); continue
                }
                var s = WinterStage.scene(minutes: 30)
                XCTAssertTrue(s.summonGlow(kind, time: 0))
                run(&s, from: 0, to: u)
                guard let b = s.glow.beast else { XCTFail("\(kind) в \(u)"); continue }
                let scale = k / kind.scale
                let w = Double(mock.width) / scale, h = Double(mock.height) / scale
                let c = CGPoint(x: b.center.x + off.x * kind.scale * b.pose.dir, y: b.center.y + off.y * kind.scale)
                var app = Self.renderCrop(scene: s, dark: dark, time: u, rect: CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h), scale: scale)
                // В макете звери смотрят вправо — для сравнения отражаем кадр, если наш идёт влево.
                if b.pose.dir < 0 {
                    let m = CGContext(data: nil, width: app.width, height: app.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    m.translateBy(x: CGFloat(app.width), y: 0); m.scaleBy(x: -1, y: 1)
                    m.draw(app, in: CGRect(x: 0, y: 0, width: app.width, height: app.height))
                    app = m.makeImage()!
                }
                rows.append((mock, app, kind))
            }
        }
        func collage(_ rows: [(CGImage, CGImage, GlowKind)]) -> CGImage {
            let gap = 8, W = rows.map { $0.0.width * 2 + gap }.max() ?? 1, H = rows.reduce(0) { $0 + $1.0.height + gap }
            let out = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            out.setFillColor(gray: 0.5, alpha: 1); out.fill(CGRect(x: 0, y: 0, width: W, height: H))
            var y = H
            for (mock, app, _) in rows {
                y -= mock.height
                out.draw(mock, in: CGRect(x: 0, y: y, width: mock.width, height: mock.height))
                out.draw(app, in: CGRect(x: mock.width + gap, y: y, width: mock.width, height: mock.height))
                y -= gap
            }
            return out.makeImage()!
        }
        for kind in GlowKind.allCases { WinterStage.write(collage(rows.filter { $0.2 == kind }), name: "winter-mac-glow-vs-v6-\(kind.rawValue)") }
        WinterStage.write(collage(rows), name: "winter-mac-glow-vs-v6")
    }
}
