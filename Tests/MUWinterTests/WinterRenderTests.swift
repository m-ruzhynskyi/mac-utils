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
}
