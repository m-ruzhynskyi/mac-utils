import CoreGraphics
import XCTest
@testable import MUWinter

/// Этап 2: встряска окна, пласты и комья, горки на земле и Доке, «Расчистить снег».
final class WinterShakeTests: XCTestCase {
    private let rules = WinterSurfaceRules(ownPID: 1)
    private let dockFrame = CGRect(x: 400, y: 826, width: 640, height: 68)

    private func scene(_ windows: [WinterWindow]) -> WinterScene {
        var s = WinterScene(geometry: WinterScreenGeometry(key: "t", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), menuBarHeight: 24))
        s.updateSurfaces(windows: windows, dock: WinterDockInfo(frame: dockFrame), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: 0)
        return s
    }

    /// Окно двигают по x: смещения за кадр 60 Гц, начиная с момента `t0`.
    private func drive(_ s: inout WinterScene, _ w: WinterWindow, offsets: [Double], t0: Double) -> WinterWindow {
        var w = w, t = t0
        for dx in offsets {
            t += 1.0 / 60
            w.frame.origin.x += dx
            s.updateSurfaces(windows: [w], dock: WinterDockInfo(frame: dockFrame), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: t)
        }
        return w
    }

    // MARK: Детектор

    func testShakeNeedsTwoQuickReversals() {
        var d = ShakeDetector()
        var bursts: [Int] = []
        var t = 0.0
        // Туда-обратно по 24 pt, ход — 4 кадра по 6 pt.
        for leg in 0..<6 {
            for _ in 0..<4 {
                t += 1.0 / 60
                if let k = d.moved(id: 1, dx: leg % 2 == 0 ? 6 : -6, dy: 0, now: t) { bursts.append(k) }
            }
        }
        XCTAssertEqual(bursts, [0, 1, 2], "второй разворот — стряхнули, третий и четвёртый — остатки, дальше ничего")
    }

    func testDragJitterAndSlowReversalsAreNotShakes() {
        var d = ShakeDetector()
        var t = 0.0
        for _ in 0..<120 { t += 1.0 / 60; XCTAssertNil(d.moved(id: 1, dx: 3, dy: 0.2, now: t), "тащат в одну сторону") }
        for i in 0..<60 { t += 1.0 / 60; XCTAssertNil(d.moved(id: 2, dx: i % 2 == 0 ? 2 : -2, dy: 0, now: t), "дрожь короче плеча") }
        // Медленно: разворот раз в секунду.
        for leg in 0..<6 {
            for _ in 0..<60 { t += 1.0 / 60; XCTAssertNil(d.moved(id: 3, dx: leg % 2 == 0 ? 1 : -1, dy: 0, now: t)) }
        }
    }

    func testVerticalShakeCountsToo() {
        var d = ShakeDetector()
        var got: Int?
        var t = 0.0
        for leg in 0..<3 {
            for _ in 0..<3 { t += 1.0 / 60; got = d.moved(id: 1, dx: 0, dy: leg % 2 == 0 ? 5 : -5, now: t) ?? got }
        }
        XCTAssertEqual(got, 0)
    }

    // MARK: Сцена

    func testShakingWindowShedsInSlabsAndKeepsAThinLayer() {
        let w = WinterWindow(id: 7, pid: 2, frame: CGRect(x: 200, y: 300, width: 500, height: 300))
        var s = scene([w])
        s.advanceGrowth(seconds: 900, density: 3)
        XCTAssertEqual(s.windowDrifts[7]!.fill, 1)
        var offsets: [Double] = []
        for leg in 0..<2 { offsets += Array(repeating: leg % 2 == 0 ? 7.0 : -7.0, count: 4) }
        offsets += [7]
        _ = drive(&s, w, offsets: offsets, t0: 0)
        let d = s.windowDrifts[7]!
        XCTAssertEqual(d.fill, WinterConstants.shakeKeepFirst, accuracy: 1e-9, "после встряски — тонкий слой")
        XCTAssertTrue(s.shed.parts.contains { $0.kind == .clump && $0.radius >= 4 && $0.stretch >= 1.9 }, "пласты шапки — крупные куски")
        XCTAssertGreaterThan(s.shed.parts.filter { $0.kind == .powder }.count, 50, "и снежная пыль")
        // Тонкий слой снова растёт.
        var g = s
        g.advanceGrowth(seconds: 300, density: 3)
        XCTAssertGreaterThan(g.windowDrifts[7]!.fill, d.fill)
    }

    func testSlowDragCarriesSnowWithoutShedding() {
        let w = WinterWindow(id: 7, pid: 2, frame: CGRect(x: 200, y: 300, width: 500, height: 300))
        var s = scene([w])
        s.advanceGrowth(seconds: 600, density: 3)
        let fill = s.windowDrifts[7]!.fill
        _ = drive(&s, w, offsets: Array(repeating: 2, count: 90), t0: 0) // 120 pt/с
        XCTAssertEqual(s.windowDrifts[7]!.fill, fill, accuracy: 1e-9)
        XCTAssertEqual(s.windowDrifts[7]!.left, 380, accuracy: 1e-9, "сугроб приехал вместе с окном")
        XCTAssertTrue(s.shed.parts.isEmpty)
    }

    func testFallenClumpsPileOnGroundAndDockWithinCap() {
        let w = WinterWindow(id: 7, pid: 2, frame: CGRect(x: 200, y: 300, width: 1000, height: 300))
        var s = scene([w])
        s.advanceGrowth(seconds: 1500, density: 3)
        let groundBefore = s.ground!.height(atX: 300), dockBefore = s.dock!.peak
        s.updateSurfaces(windows: [], dock: WinterDockInfo(frame: dockFrame), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: 1)
        XCTAssertNil(s.windowDrifts[7], "окно закрыли")
        var t = 1.0
        var sawLanded = false
        for _ in 0..<240 {
            t += 1.0 / 60
            s.step(dt: 1.0 / 60, time: t, settings: WinterSettings(), running: true, calm: false, flakeCount: 0)
            sawLanded = sawLanded || s.shed.parts.contains { $0.kind == .landed }
        }
        XCTAssertTrue(sawLanded, "ком ненадолго лежит на сугробе")
        let gExtra = s.ground!.extra.max() ?? 0, dExtra = s.dock!.extra.max() ?? 0
        XCTAssertGreaterThan(gExtra + dExtra, 0.5, "комья насыпали горки")
        XCTAssertLessThanOrEqual(gExtra, WinterConstants.landCap[2] + 1e-9)
        XCTAssertLessThanOrEqual(dExtra, WinterConstants.landCap[1] + 1e-9)
        XCTAssertGreaterThanOrEqual(s.ground!.height(atX: 300), groundBefore)
        XCTAssertGreaterThanOrEqual(s.dock!.peak, dockBefore)
    }

    func testBumpShapeAndCap() {
        var d = Drift(kind: .window, seed: 3, left: 0, width: 200, edgeY: 300, fill: 0)
        let v = d.extraVersion
        d.bump(atX: 100, amount: 2)
        XCTAssertGreaterThan(d.height(atX: 100), d.height(atX: 92))
        XCTAssertEqual(d.height(atX: 30), 0, "вдали от кома ничего")
        XCTAssertNotEqual(d.extraVersion, v)
        for _ in 0..<50 { d.bump(atX: 100, amount: 3) }
        XCTAssertEqual(d.height(atX: 100), WinterConstants.landCap[0], accuracy: 1e-9)
        d.shed(keep: 0.5)
        XCTAssertEqual(d.height(atX: 100), WinterConstants.landCap[0] * 0.2, accuracy: 1e-9)
    }

    func testClearSnowAlsoRemovesPiles() {
        var s = scene([])
        s.advanceGrowth(seconds: 1500, density: 3)
        var g = s.ground!
        g.bump(atX: 300, amount: 4)
        s.clearSnow(time: 0)
        s.step(dt: 0.7, time: 0.7, settings: WinterSettings(), running: true, calm: false, flakeCount: 0)
        s.step(dt: 0.7, time: 1.4, settings: WinterSettings(), running: true, calm: false, flakeCount: 0)
        XCTAssertFalse(s.isClearing)
        XCTAssertEqual(s.ground!.peak, 0, accuracy: 1e-9)
        XCTAssertEqual(s.dock!.peak, 0, accuracy: 1e-9)
    }

    func testShedParticlesStayBounded() {
        var f = ShedField(seed: 1)
        var d = Drift(kind: .window, seed: 1, left: 0, width: 1400, edgeY: 300, fill: 1)
        d.visible = [Span(0, 1400)]
        for _ in 0..<5 { f.burst(from: d, share: 1) }
        XCTAssertLessThanOrEqual(f.parts.count, WinterConstants.maxShedParticles)
    }
}
