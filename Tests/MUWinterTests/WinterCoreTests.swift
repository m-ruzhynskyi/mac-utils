import CoreGraphics
import XCTest
@testable import MUWinter

final class WinterRandomTests: XCTestCase {
    func testMatchesMockupPrng() {
        // prng(1) из макета: 16807/2147483647, затем 16807²/…
        var r = WinterRandom(seed: 0)
        XCTAssertEqual(r.next(), 16807.0 / 2147483647, accuracy: 1e-15)
        XCTAssertEqual(r.next(), Double(16807 * 16807 % 2147483647) / 2147483647, accuracy: 1e-15)
        var a = WinterRandom(seed: 42), b = WinterRandom(seed: 42)
        for _ in 0..<100 { XCTAssertEqual(a.next(), b.next()) }
    }
}

final class DriftTests: XCTestCase {
    func testGrowsByTimeAndDensityUpToLimit() {
        var d = Drift(kind: .window, seed: 3, left: 100, width: 300, edgeY: 200)
        XCTAssertEqual(d.peak, 0)
        d.grow(dt: WinterConstants.windowFullSeconds / 2, density: 3)
        XCTAssertEqual(d.fill, 0.5, accuracy: 1e-9)
        var dense = Drift(kind: .window, seed: 3, left: 100, width: 300, edgeY: 200)
        dense.grow(dt: WinterConstants.windowFullSeconds / 2, density: 5)
        XCTAssertGreaterThan(dense.fill, d.fill, "метель копит быстрее")
        d.grow(dt: 100_000, density: 3)
        XCTAssertEqual(d.fill, 1)
        // Предел ~12 pt на окнах (неровный край может немного превышать его в отдельных точках).
        XCTAssertLessThanOrEqual(d.peak, WinterConstants.windowMaxHeight * 1.45)
        XCTAssertGreaterThan(d.peak, WinterConstants.windowMaxHeight * 0.8)
        var g = Drift(kind: .ground, seed: 29, left: 0, width: 1440, edgeY: 900, fill: 1)
        XCTAssertLessThanOrEqual(g.peak, WinterConstants.groundMaxHeight * 1.3)
        XCTAssertGreaterThan(g.peak, 30)
        g.fill = 0
        XCTAssertEqual(g.height(atX: 500), 0)
    }

    func testEdgeIsUnevenAndHigherInTheMiddle() {
        let d = Drift(kind: .window, seed: 11, left: 0, width: 400, edgeY: 300, fill: 1)
        let hs = stride(from: 0.0, through: 400, by: 2).map { d.height(atX: $0) }
        XCTAssertGreaterThan(Set(hs.map { Int($0 * 10) }).count, 30, "край неровный")
        XCTAssertGreaterThan(d.height(atX: 200), d.height(atX: 2), "к середине выше")
        XCTAssertEqual(d.height(atX: -1), 0)
        XCTAssertEqual(d.height(atX: 401), 0)
        XCTAssertGreaterThan(d.bottom(atX: 200), d.edgeY, "шапка свисает за кромку")
    }

    func testMoveKeepsShapeAndResizeKeepsFill() {
        var d = Drift(kind: .window, seed: 7, left: 100, width: 300, edgeY: 200, fill: 0.6)
        let h = d.height(atX: 180)
        d.move(dx: 50, dy: -20)
        XCTAssertEqual(d.height(atX: 230), h, accuracy: 1e-9)
        XCTAssertEqual(d.top(atX: 230), 180 - h, accuracy: 1e-9)
        XCTAssertEqual(d.visible, [Span(150, 450)])
        d.reshape(left: 150, width: 200, edgeY: 180)
        XCTAssertEqual(d.width, 200)
        XCTAssertEqual(d.fill, 0.6)
        XCTAssertEqual(d.height(atX: 360), 0, "обрезано по новой ширине")
    }

    func testSameSeedSameShape() {
        let a = Drift(kind: .window, seed: 5, left: 0, width: 300, edgeY: 0, fill: 1)
        let b = Drift(kind: .window, seed: 5, left: 0, width: 300, edgeY: 0, fill: 1)
        let c = Drift(kind: .window, seed: 6, left: 0, width: 300, edgeY: 0, fill: 1)
        XCTAssertEqual(a.base, b.base)
        XCTAssertNotEqual(a.base, c.base)
    }

    func testGroundDipsUnderDock() {
        let g = Drift(kind: .ground, seed: 29, left: 0, width: 1440, edgeY: 900, fill: 1, dip: Span(400, 1040))
        XCTAssertLessThan(g.height(atX: 720), g.height(atX: 100) * 0.4)
        XCTAssertLessThan(g.height(atX: 720), g.height(atX: 1350) * 0.4)
    }
}

final class VisibilityTests: XCTestCase {
    func testOccludedPartHasNoSnow() {
        // Окно 100…500 на y=200; спереди окно 300…700 перекрывает кромку.
        let spans = DriftVisibility.visibleSpans(edge: Span(100, 500), y: 200, occluders: [CGRect(x: 300, y: 150, width: 400, height: 300)],
                                                 clip: Span(0, 1440), capHeight: 12)
        XCTAssertEqual(spans, [Span(100, 300)])
    }

    func testOccluderAboveTheCapAlsoHides() {
        // Нижний край переднего окна на 5 pt выше кромки: сугроб лёг бы поверх него — прячем.
        let near = DriftVisibility.visibleSpans(edge: Span(100, 500), y: 200, occluders: [CGRect(x: 200, y: 50, width: 100, height: 145)],
                                                clip: Span(0, 1440), capHeight: 12)
        XCTAssertEqual(near, [Span(100, 200), Span(300, 500)])
        // Далеко выше — не мешает.
        let far = DriftVisibility.visibleSpans(edge: Span(100, 500), y: 200, occluders: [CGRect(x: 200, y: 50, width: 100, height: 100)],
                                               clip: Span(0, 1440), capHeight: 12)
        XCTAssertEqual(far, [Span(100, 500)])
    }

    func testShortPiecesAndOffscreenAreDropped() {
        let spans = DriftVisibility.visibleSpans(edge: Span(-100, 400), y: 200, occluders: [CGRect(x: 10, y: 100, width: 380, height: 200)],
                                                 clip: Span(0, 1440), capHeight: 12)
        XCTAssertEqual(spans, [], "0…10 и 390…400 короче минимума")
    }

    func testWindowEdgesRules() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let rules = WinterSurfaceRules(ownPID: 1, noDriftApps: ["com.example.nosnow"], showInCapture: false)
        let wins = [
            WinterWindow(id: 1, pid: 10, frame: CGRect(x: 600, y: 300, width: 400, height: 300)),
            WinterWindow(id: 2, pid: 11, frame: CGRect(x: 100, y: 200, width: 700, height: 400)),
            WinterWindow(id: 3, pid: 12, frame: CGRect(x: 100, y: 25, width: 400, height: 300)),           // у строки меню
            WinterWindow(id: 4, pid: 13, bundleID: "com.example.nosnow", frame: CGRect(x: 900, y: 100, width: 300, height: 100)),
            WinterWindow(id: 5, pid: 14, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), layer: 25),  // не обычное окно
            WinterWindow(id: 6, pid: 15, frame: CGRect(x: 50, y: 700, width: 40, height: 40)),              // слишком узкое
        ]
        let edges = WinterSurfaces.windowEdges(windows: wins, screen: screen, menuBarBottom: 24, rules: rules)
        XCTAssertEqual(edges.map(\.windowID), [1, 2])
        XCTAssertEqual(edges[1].visible, [Span(100, 800)], "окно 1 ниже кромки окна 2 и её не заслоняет")
    }

    func testHiddenFromCaptureWindowGetsNoSnowWhenWinterIsCaptured() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let mirror = WinterWindow(id: 9, pid: 1, frame: CGRect(x: 100, y: 200, width: 600, height: 400), hiddenFromCapture: true)
        let shown = WinterSurfaces.windowEdges(windows: [mirror], screen: screen, menuBarBottom: 24,
                                               rules: WinterSurfaceRules(ownPID: 1, showInCapture: true))
        XCTAssertTrue(shown.isEmpty, "ТЗ 3: по снегу нельзя угадать окно, скрытое от захвата")
        let hidden = WinterSurfaces.windowEdges(windows: [mirror], screen: screen, menuBarBottom: 24,
                                                rules: WinterSurfaceRules(ownPID: 1, showInCapture: false))
        XCTAssertEqual(hidden.count, 1, "зима сама не в захвате — сугроб можно")
    }

    func testOverlayWindowsAreIgnored() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let overlay = WinterWindow(id: 77, pid: 1, frame: screen, layer: 0)
        let w = WinterWindow(id: 1, pid: 10, frame: CGRect(x: 100, y: 200, width: 600, height: 400))
        let edges = WinterSurfaces.windowEdges(windows: [overlay, w], screen: screen, menuBarBottom: 24,
                                               rules: WinterSurfaceRules(ownPID: 1), ownWindowIDs: [77])
        XCTAssertEqual(edges.map(\.windowID), [1])
    }

    func testFullscreenDetection() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        XCTAssertTrue(WinterSurfaces.hasFullscreen(windows: [WinterWindow(id: 1, pid: 5, frame: screen)], screen: screen, ownPID: 1))
        XCTAssertFalse(WinterSurfaces.hasFullscreen(windows: [WinterWindow(id: 1, pid: 5, frame: CGRect(x: 0, y: 24, width: 1440, height: 876))],
                                                    screen: screen, ownPID: 1), "развёрнутое окно под строкой меню — не полный экран")
        XCTAssertFalse(WinterSurfaces.hasFullscreen(windows: [WinterWindow(id: 1, pid: 1, frame: screen)], screen: screen, ownPID: 1))
    }
}

final class TrackerTests: XCTestCase {
    func testMovesResizesAndVanishes() {
        var t = WindowTracker()
        let a = WinterWindow(id: 1, pid: 2, frame: CGRect(x: 0, y: 100, width: 300, height: 200))
        XCTAssertEqual(t.update([a], now: 0), [])
        var moved = a
        moved.frame.origin.x = 30
        let ch = t.update([moved], now: 0.1)
        guard case let .moved(id, dx, dy, speed) = ch.first else { return XCTFail("\(ch)") }
        XCTAssertEqual(id, 1); XCTAssertEqual(dx, 30); XCTAssertEqual(dy, 0); XCTAssertEqual(speed, 300, accuracy: 1e-6)
        XCTAssertEqual(t.pollInterval(now: 0.2), 1 / WinterConstants.movingPollHz, accuracy: 1e-9)
        XCTAssertEqual(t.pollInterval(now: 2), 1 / WinterConstants.idlePollHz, accuracy: 1e-9)
        var resized = moved
        resized.frame.size.width = 200
        XCTAssertEqual(t.update([resized], now: 0.2), [.resized(id: 1, frame: resized.frame)])
        XCTAssertEqual(t.update([], now: 0.3), [.vanished(id: 1, lastFrame: resized.frame)])
    }
}

final class SceneTests: XCTestCase {
    let screen = WinterScreenGeometry(key: "s", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), menuBarHeight: 24)

    func makeScene(_ wins: [WinterWindow]) -> WinterScene {
        var s = WinterScene(geometry: screen)
        s.updateSurfaces(windows: wins, dock: WinterDockInfo(frame: CGRect(x: 400, y: 826, width: 640, height: 68)),
                         settings: WinterSettings(), rules: WinterSurfaceRules(ownPID: 1), ownWindowIDs: [], now: 0)
        return s
    }

    func testDriftRidesWithWindow() {
        let w = WinterWindow(id: 1, pid: 2, frame: CGRect(x: 100, y: 300, width: 400, height: 300))
        var s = makeScene([w])
        s.advanceGrowth(seconds: 600, density: 3)
        let h = s.windowDrifts[1]!.height(atX: 250)
        var m = w
        m.frame.origin = CGPoint(x: 140, y: 280)
        s.updateSurfaces(windows: [m], dock: WinterDockInfo(frame: nil), settings: WinterSettings(), rules: WinterSurfaceRules(ownPID: 1),
                         ownWindowIDs: [], now: 0.5)
        let d = s.windowDrifts[1]!
        XCTAssertEqual(d.left, 140)
        XCTAssertEqual(d.edgeY, 280)
        XCTAssertEqual(d.height(atX: 290), h, accuracy: 1e-9, "медленный сдвиг — сугроб едет целиком")
        XCTAssertTrue(s.shed.parts.isEmpty)
    }

    func testJerkShedsAndCloseShedsAll() {
        let w = WinterWindow(id: 1, pid: 2, frame: CGRect(x: 100, y: 300, width: 400, height: 300))
        var s = makeScene([w])
        s.advanceGrowth(seconds: 900, density: 3)
        var m = w
        m.frame.origin.x = 220 // 120 pt за 1/60 с — рывок
        s.updateSurfaces(windows: [m], dock: WinterDockInfo(frame: nil), settings: WinterSettings(), rules: WinterSurfaceRules(ownPID: 1),
                         ownWindowIDs: [], now: 1.0 / 60)
        XCTAssertEqual(s.windowDrifts[1]!.fill, WinterConstants.jerkKeep, accuracy: 1e-6)
        XCTAssertFalse(s.shed.parts.isEmpty, "снег осыпался частицами")
        s.advanceGrowth(seconds: 900, density: 3)
        let before = s.shed.parts.count
        s.updateSurfaces(windows: [], dock: WinterDockInfo(frame: nil), settings: WinterSettings(), rules: WinterSurfaceRules(ownPID: 1),
                         ownWindowIDs: [], now: 1)
        XCTAssertNil(s.windowDrifts[1])
        XCTAssertGreaterThan(s.shed.parts.count, before, "окно закрыли — осыпалось всё")
        // Осыпание доигрывает и заканчивается.
        for i in 0..<400 { s.step(dt: 1.0 / 60, time: Double(i) / 60, settings: WinterSettings(), running: true, calm: false, flakeCount: 0) }
        XCTAssertTrue(s.shed.parts.isEmpty)
    }

    func testPauseRemovesFallingSnowKeepsDrifts() {
        var s = makeScene([WinterWindow(id: 1, pid: 2, frame: CGRect(x: 100, y: 300, width: 400, height: 300))])
        s.advanceGrowth(seconds: 600, density: 3)
        s.step(dt: 1.0 / 60, time: 0, settings: WinterSettings(), running: true, calm: false, flakeCount: 300)
        XCTAssertEqual(s.snow.flakes.count, 300)
        let fill = s.windowDrifts[1]!.fill
        s.step(dt: 1, time: 1, settings: WinterSettings(), running: false, calm: false, flakeCount: 300)
        XCTAssertTrue(s.snow.flakes.isEmpty)
        XCTAssertEqual(s.windowDrifts[1]!.fill, fill, "на паузе не растёт и не тает")
        XCTAssertNotNil(s.ground)
    }

    func testClearSnowAnimatesToZero() {
        var s = makeScene([WinterWindow(id: 1, pid: 2, frame: CGRect(x: 100, y: 300, width: 400, height: 300))])
        s.advanceGrowth(seconds: 1500, density: 3)
        s.clearSnow(time: 10)
        s.step(dt: 0.6, time: 10.6, settings: WinterSettings(), running: true, calm: false, flakeCount: 0)
        let mid = s.ground!.fill
        XCTAssertGreaterThan(mid, 0); XCTAssertLessThan(mid, 1)
        s.step(dt: 0.7, time: 11.3, settings: WinterSettings(), running: true, calm: false, flakeCount: 0)
        XCTAssertEqual(s.ground!.fill, 0)
        XCTAssertEqual(s.dock!.fill, 0)
        XCTAssertEqual(s.windowDrifts[1]!.fill, 0)
        XCTAssertFalse(s.isClearing)
    }

    func testNoDockDriftWhenAutohiddenOrSide() {
        var s = WinterScene(geometry: screen)
        let f = CGRect(x: 400, y: 826, width: 640, height: 68)
        s.updateSurfaces(windows: [], dock: WinterDockInfo(frame: f, autohide: true), settings: WinterSettings(),
                         rules: WinterSurfaceRules(ownPID: 1), ownWindowIDs: [], now: 0)
        XCTAssertNil(s.dock)
        s.updateSurfaces(windows: [], dock: WinterDockInfo(frame: f, edge: .left), settings: WinterSettings(),
                         rules: WinterSurfaceRules(ownPID: 1), ownWindowIDs: [], now: 0.1)
        XCTAssertNil(s.dock)
        s.updateSurfaces(windows: [], dock: WinterDockInfo(frame: CGRect(x: 400, y: 300, width: 640, height: 68)), settings: WinterSettings(),
                         rules: WinterSurfaceRules(ownPID: 1), ownWindowIDs: [], now: 0.2)
        XCTAssertNil(s.dock, "рамка не у низа экрана — сомнительная, сугроба нет")
    }

    func testSecondScreenUsesLocalCoordinates() {
        let right = WinterScreenGeometry(key: "r", frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), menuBarHeight: 24)
        var s = WinterScene(geometry: right)
        s.updateSurfaces(windows: [WinterWindow(id: 1, pid: 2, frame: CGRect(x: 1540, y: 300, width: 400, height: 300))],
                         dock: WinterDockInfo(frame: nil), settings: WinterSettings(), rules: WinterSurfaceRules(ownPID: 1), ownWindowIDs: [], now: 0)
        XCTAssertEqual(s.windowDrifts[1]?.left, 100)
    }

    func testSavedSceneRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("winter-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WinterSceneStore(url: url)
        XCTAssertEqual(store.load(), WinterSavedScene())
        var s = makeScene([])
        s.advanceGrowth(seconds: 750, density: 3)
        store.save(WinterSavedScene(screens: ["s": s.saved]))
        let loaded = store.load()
        XCTAssertEqual(loaded.screens["s"]?.ground ?? 0, 0.5, accuracy: 1e-9)
        var fresh = makeScene([])
        fresh.restore(loaded.screens["s"]!)
        XCTAssertEqual(fresh.ground!.fill, 0.5, accuracy: 1e-9)
    }
}

final class SnowTests: XCTestCase {
    func testDensityLevelsAndGlobalCap() {
        var s = WinterSettings()
        let counts = (1...5).map { d -> Int in s.density = d; return SnowField.target(width: 1440, height: 900, settings: s) }
        XCTAssertEqual(counts, counts.sorted())
        XCTAssertEqual(Set(counts).count, 5)
        s.performance = .eco
        s.density = 3
        XCTAssertLessThan(SnowField.target(width: 1440, height: 900, settings: s), counts[2])
        let budget = SnowField.budget(targets: [1200, 900, 600])
        XCTAssertLessThanOrEqual(budget.reduce(0, +), WinterConstants.maxFlakes)
        XCTAssertEqual(SnowField.budget(targets: [100, 200]), [100, 200])
        s.snowOn = false
        XCTAssertEqual(SnowField.target(width: 1440, height: 900, settings: s), 0)
    }

    func testThreeLayersFallAndWrap() {
        var f = SnowField(width: 800, height: 600, seed: 3)
        let s = WinterSettings()
        f.setCount(400, settings: s)
        let layers = Dictionary(grouping: f.flakes, by: \.layer).mapValues(\.count)
        XCTAssertEqual(layers[0], 220); XCTAssertEqual(layers[1], 140); XCTAssertEqual(layers[2], 40)
        let r = Dictionary(grouping: f.flakes, by: \.layer).mapValues { $0.map(\.radius).reduce(0, +) / Double($0.count) }
        XCTAssertLessThan(r[0]!, r[1]!); XCTAssertLessThan(r[1]!, r[2]!)
        let y0 = f.flakes.map(\.y)
        let wind = WinterWindState(speed: 20, gust: 0)
        f.step(dt: 0.1, time: 0, wind: wind, settings: s, calm: false)
        let fell = zip(y0, f.flakes.map(\.y)).filter { $1 > $0 }.count
        XCTAssertGreaterThan(fell, 380)
        for i in 0..<2000 { f.step(dt: 1.0 / 30, time: Double(i) / 30, wind: wind, settings: s, calm: false) }
        XCTAssertEqual(f.flakes.count, 400, "упавшие появляются сверху, число не меняется")
        XCTAssertTrue(f.flakes.allSatisfy { $0.y <= 616 && $0.y >= -60 })
        var flat = SnowField(width: 800, height: 600, seed: 3)
        var noDepth = s
        noDepth.depth = false
        flat.setCount(100, settings: noDepth)
        XCTAssertTrue(flat.flakes.allSatisfy { $0.layer == 1 }, "без глубины — один слой")
    }

    func testWindModes() {
        var s = WinterSettings()
        let gust = (0..<200).map { WinterWindState.at(time: Double($0) * 0.5, settings: s, calm: false).speed }
        XCTAssertGreaterThan(gust.max()! - gust.min()!, 20, "порывы меняют силу")
        s.wind = .left
        XCTAssertTrue((0..<50).allSatisfy { WinterWindState.at(time: Double($0), settings: s, calm: false).speed < 0 })
        s.wind = .right
        XCTAssertTrue((0..<50).allSatisfy { WinterWindState.at(time: Double($0), settings: s, calm: false).speed > 0 })
        let calm = WinterWindState.at(time: 5, settings: WinterSettings(), calm: true)
        XCTAssertEqual(calm.gust, 0, "уменьшить движение — без порывов")
        XCTAssertEqual(calm.speed, WinterConstants.calmWind)
    }
}

final class GarlandTests: XCTestCase {
    func testLayoutAlongMenuBar() {
        let g = Garland(width: 1440, y0: 24, settings: WinterSettings(), calm: false)
        XCTAssertEqual(g.spans, 12)
        let bulbs = g.bulbs()
        XCTAssertEqual(bulbs.count, 36)
        XCTAssertTrue(bulbs.allSatisfy { $0.y > 24 && $0.y < 24 + 2 * WinterConstants.garlandSag + 1 }, "провисают под строкой меню")
        XCTAssertEqual(bulbs.filter { $0.kind == .star }.count, 7)
        var plain = WinterSettings()
        plain.starsAndTrees = false
        XCTAssertTrue(Garland(width: 1440, y0: 24, settings: plain, calm: false).bulbs().allSatisfy { $0.kind == .bulb })
    }

    func testModesAndBrightness() {
        var s = WinterSettings()
        for mode in GarlandMode.allCases {
            s.garlandMode = mode
            let g = Garland(width: 800, y0: 24, settings: s, calm: false)
            let b = g.bulbs()[4]
            let levels = (0..<100).map { g.level(of: b, time: Double($0) * 0.1, count: 30) }
            XCTAssertTrue(levels.allSatisfy { $0 >= 0 && $0 <= s.garlandBrightness.value + 1e-9 })
            if mode == .steady { XCTAssertEqual(Set(levels).count, 1) } else { XCTAssertGreaterThan(Set(levels.map { Int($0 * 100) }).count, 3, "\(mode)") }
        }
        s.garlandMode = .twinkle
        XCTAssertEqual(Garland(width: 800, y0: 24, settings: s, calm: true).mode, .steady, "уменьшить движение: без мерцания")
        s.garlandMode = .breath
        XCTAssertEqual(Garland(width: 800, y0: 24, settings: s, calm: true).mode, .breath)
        s.garlandBrightness = .dim
        let dim = Garland(width: 800, y0: 24, settings: s, calm: false)
        s.garlandBrightness = .bright
        let bright = Garland(width: 800, y0: 24, settings: s, calm: false)
        let b = dim.bulbs()[0]
        XCTAssertLessThan(dim.level(of: b, time: 1, count: 30), bright.level(of: b, time: 1, count: 30))
    }

    func testCalmGarlandDoesNotSway() {
        let g = Garland(width: 800, y0: 24, settings: WinterSettings(), calm: true)
        XCTAssertEqual(g.bulbs(time: 0, gust: 1), g.bulbs(time: 7, gust: 0))
    }
}

final class SettingsAndPolicyTests: XCTestCase {
    func testDefaults() {
        let s = WinterSettings()
        XCTAssertFalse(s.enabled, "по умолчанию функция выключена")
        XCTAssertFalse(s.showInCapture, "по умолчанию зимы нет на снимках, записи и в трансляции")
        XCTAssertEqual(s.pauseApps, ["com.moonlight-stream.Moonlight"])
        XCTAssertEqual(s.performance, .balance)
        XCTAssertFalse(s.overFullscreen)
    }

    func testStoreRoundTripAndOldData() throws {
        let d = UserDefaults(suiteName: "winter-test-\(UUID().uuidString)")!
        let store = WinterSettingsStore(defaults: d)
        XCTAssertEqual(store.load(), WinterSettings())
        var s = WinterSettings()
        s.enabled = true; s.density = 9; s.palette = .cold
        store.save(s)
        let loaded = store.load()
        XCTAssertTrue(loaded.enabled); XCTAssertEqual(loaded.density, 5); XCTAssertEqual(loaded.palette, .cold)
        // Старая запись без новых полей читается со значениями по умолчанию.
        d.set(Data(#"{"enabled":true,"density":2}"#.utf8), forKey: WinterSettingsStore.key)
        let old = store.load()
        XCTAssertTrue(old.enabled); XCTAssertEqual(old.density, 2); XCTAssertEqual(old.pauseApps, WinterSettings().pauseApps)
    }

    func testPresets() {
        var s = WinterSettings()
        WinterAtmosphere.blizzard.apply(to: &s)
        XCTAssertEqual(WinterAtmosphere.matching(s), .blizzard)
        XCTAssertEqual(s.density, 5)
        WinterAtmosphere.garlandOnly.apply(to: &s)
        XCTAssertFalse(s.snowOn); XCTAssertTrue(s.garlandOn)
        XCTAssertEqual(WinterAtmosphere.matching(s), .garlandOnly)
        s.snowOn = true; s.density = 4; s.speed = 1
        XCTAssertNil(WinterAtmosphere.matching(s))
    }

    func testPolicy() {
        var s = WinterSettings()
        XCTAssertEqual(WinterPolicy.state(settings: s, conditions: WinterConditions()), .off)
        s.enabled = true
        XCTAssertEqual(WinterPolicy.state(settings: s, conditions: WinterConditions()), .running(.balance, calm: false))
        XCTAssertEqual(WinterPolicy.state(settings: s, conditions: WinterConditions(onBattery: true)), .running(.eco, calm: false))
        XCTAssertEqual(WinterPolicy.state(settings: s, conditions: WinterConditions(lowPowerMode: true)), .running(.eco, calm: false))
        XCTAssertEqual(WinterPolicy.state(settings: s, conditions: WinterConditions(reduceMotion: true)), .running(.balance, calm: true))
        XCTAssertEqual(WinterPolicy.state(settings: s, conditions: WinterConditions(screenLocked: true)), .paused(.screenLocked))
        XCTAssertEqual(WinterPolicy.state(settings: s, conditions: WinterConditions(frontmostBundleID: WinterSettings.moonlightBundleID)),
                       .paused(.appInFront))
        XCTAssertEqual(WinterPolicy.state(settings: s, conditions: WinterConditions(broadcasting: true)), .paused(.broadcast))
        s.paused = true
        XCTAssertEqual(WinterPolicy.state(settings: s, conditions: WinterConditions()), .paused(.user))
    }
}
