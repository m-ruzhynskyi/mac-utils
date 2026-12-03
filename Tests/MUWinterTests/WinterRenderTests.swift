import CoreGraphics
import XCTest
@testable import MUWinter

/// Офскрин-снимки сцены (настоящие слои оверлея, без окна на экране). PNG — в `MU_WINTER_SHOTS` или во временную папку.
final class WinterRenderTests: XCTestCase {
    func testSceneRendersInLightAndDark() {
        for dark in [false, true] {
            let scene = WinterStage.scene()
            let image = WinterStage.render(scene: scene, dark: dark)
            WinterStage.write(image, name: "winter-mac-\(dark ? "dark" : "light")")
            XCTAssertEqual(image.width, Int(WinterStage.size.width * WinterStage.shotScale))
            // На кромке «Заметок» (видимый кусок левее «Отчёта») лежит снег: пиксель над кромкой светлый.
            let x = WinterStage.notes.minX + 200
            let top = scene.windowDrifts[101]!.top(atX: x)
            let p = WinterStage.pixel(image, x: x, y: (top + WinterStage.notes.minY) / 2 + 1)
            XCTAssertGreaterThan(p.r + p.g + p.b, 3 * 150, "сугроб на окне виден (\(dark ? "тёмная" : "светлая"))")
        }
    }

    func testOverlayAloneIsTransparentAwayFromSnow() {
        var s = WinterSettings()
        s.snowOn = false
        let scene = WinterStage.scene(settings: s, minutes: 0)
        let image = WinterStage.render(scene: scene, settings: s, dark: true, background: false)
        // Середина экрана: ни снега, ни сугробов — оверлей полностью прозрачен.
        XCTAssertEqual(WinterStage.pixel(image, x: 720, y: 500).a, 0)
        // Под строкой меню висит гирлянда.
        let bulbs = Garland(width: WinterStage.size.width, y0: WinterStage.menuBar, settings: s, calm: false).bulbs(time: 3, gust: 0.3)
        let b = bulbs[1]
        XCTAssertGreaterThan(WinterStage.pixel(image, x: b.x, y: b.y + 7).a, 100)
    }

    /// Этап 2: середина встряски «Отчёта» — пласты и пыль летят вниз, на кромке тонкий слой.
    func testShakeRendersFallingSlabs() {
        var scene = WinterStage.scene(minutes: 30)
        var w = WinterStage.windows
        var t = 0.0
        for dx in [9.0, 9, 9, -9, -9, -9, 9, 9, 9] {
            t += 1.0 / 60
            w[0].frame.origin.x += dx
            scene.updateSurfaces(windows: w, dock: WinterDockInfo(frame: WinterStage.dock), settings: WinterSettings(),
                                 rules: WinterSurfaceRules(ownPID: 1), ownWindowIDs: [], now: 100 + t)
        }
        XCTAssertLessThan(scene.windowDrifts[202]!.fill, 0.2)
        for i in 0..<14 { scene.step(dt: 1.0 / 60, time: 3 + Double(i) / 60, settings: WinterSettings(), running: true, calm: false, flakeCount: 0) }
        let clumps = scene.shed.parts.filter { $0.kind == .clump }
        XCTAssertFalse(clumps.isEmpty)
        let image = WinterStage.render(scene: scene, dark: true, background: true)
        WinterStage.write(image, name: "winter-mac-shake")
        // Под кромкой «Отчёта» летит ком: пиксель в его центре светлый.
        let c = clumps.max { $0.radius < $1.radius }!
        let p = WinterStage.pixel(image, x: c.x, y: c.y)
        XCTAssertGreaterThan(p.r + p.g + p.b, 3 * 120)
    }

    /// Этап 3: снеговик из трёх ярусов, снеговик на кромке окна, ком со следом, ёлка — светлая и тёмная тема.
    func testDecorRenders() throws {
        var scene = WinterStage.scene(minutes: 30)
        func rollBall(from x0: Double, to x1: Double) -> Int {
            let id = scene.addBall(atX: x0)!
            let b = scene.decor.item(id)!
            scene.beginDrag(id, at: CGPoint(x: b.x, y: b.y - 4))
            var x = x0
            while x < x1 { x += 3; scene.dragDecor(to: CGPoint(x: x, y: scene.decor.item(id)!.y - 4), time: 2) }
            scene.endDrag(time: 2)
            return id
        }
        func stack(_ id: Int, on target: Int) {
            let t = scene.decor.item(target)!
            scene.beginDrag(id, at: CGPoint(x: scene.decor.item(id)!.x, y: scene.decor.item(id)!.y))
            scene.dragDecor(to: CGPoint(x: t.x, y: t.y + t.tierCenters.last! - t.tiers.last! - 2), time: 2)
            scene.endDrag(time: 2)
        }
        let base = rollBall(from: 1080, to: 1230)
        stack(rollBall(from: 30, to: 110), on: base)
        stack(rollBall(from: 130, to: 175), on: base)
        // Снеговик поменьше — на кромке «Заметок».
        let small = rollBall(from: 200, to: 280)
        stack(rollBall(from: 300, to: 340), on: small)
        let sm = scene.decor.item(small)!
        scene.beginDrag(small, at: CGPoint(x: sm.x, y: sm.y))
        scene.dragDecor(to: CGPoint(x: 330, y: WinterStage.notes.minY - 30), time: 2)
        scene.endDrag(time: 2)
        _ = rollBall(from: 60, to: 150) // ком со следом
        _ = scene.addTree(atX: 1340)
        for i in 0..<60 { scene.step(dt: 1.0 / 60, time: 2 + Double(i) / 60, settings: WinterSettings(), running: true, calm: false, flakeCount: 0) }
        XCTAssertEqual(scene.decor.items.first { $0.id == base }?.tiers.count, 3)
        XCTAssertEqual(scene.decor.item(small)?.anchor, .window(101))
        for dark in [false, true] {
            let image = WinterStage.render(scene: scene, dark: dark, time: 3)
            WinterStage.write(image, name: "winter-mac-decor-\(dark ? "dark" : "light")")
            let b = scene.decor.item(base)!
            let p = WinterStage.pixel(image, x: b.x - b.tiers[0] * 0.4, y: b.y + b.tierCenters[0])
            XCTAssertGreaterThan(p.r + p.g + p.b, 3 * 150, "снеговик виден")
        }
    }

    /// Этап 4: пингвинёнок, снегири на окне и Доке, заяц, лиса — процедурный мех.
    func testGuestsRender() throws {
        var scene = WinterStage.scene(minutes: 30)
        scene.spawnGuest(.penguin, time: 0)
        scene.spawnGuest(.bullfinches, time: 0)
        var t = 0.0
        for _ in 0..<(14 * 30) {
            t += 1.0 / 30
            scene.step(dt: 1.0 / 30, time: t, settings: WinterSettings(), running: true, calm: false, flakeCount: 0)
        }
        var second = WinterStage.scene(minutes: 30)
        second.spawnGuest(.hare, time: 0)
        second.spawnGuest(.fox, time: 0)
        for _ in 0..<(9 * 30) {
            t += 1.0 / 30
            second.step(dt: 1.0 / 30, time: t, settings: WinterSettings(), running: true, calm: false, flakeCount: 0)
        }
        XCTAssertEqual(scene.guests.items.count, 3)
        for (name, sc) in [("a", scene), ("b", second)] {
            for dark in [false, true] {
                let image = WinterStage.render(scene: sc, dark: dark, time: t)
                WinterStage.write(image, name: "winter-mac-guests-\(name)-\(dark ? "dark" : "light")")
                for g in sc.guests.items where !g.hidden && g.pose.x > 20 && g.pose.x < 1420 {
                    let r = g.hitRect
                    var lit = 0
                    for dx in stride(from: r.minX + 2, to: r.maxX - 2, by: 3) {
                        for dy in stride(from: r.minY + 2, to: r.maxY - 2, by: 3) {
                            let p = WinterStage.pixel(image, x: dx, y: dy)
                            if abs(p.r - p.b) > 40 || p.r + p.g + p.b > 600 { lit += 1 }
                        }
                    }
                    XCTAssertGreaterThan(lit, 3, "\(g.species) виден")
                }
            }
        }
    }
}
