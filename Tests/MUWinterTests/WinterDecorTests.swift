import CoreGraphics
import XCTest
@testable import MUWinter

/// Этап 3: ком катают — растёт и оставляет след; ком на ком — снеговик; перенос, падение с окна, двойной клик,
/// лимиты, «Убрать декорации», сохранение.
final class WinterDecorTests: XCTestCase {
    private let rules = WinterSurfaceRules(ownPID: 1)
    private let dockFrame = CGRect(x: 400, y: 826, width: 640, height: 68)

    private func scene(_ windows: [WinterWindow] = [], minutes: Double = 20) -> WinterScene {
        var s = WinterScene(geometry: WinterScreenGeometry(key: "t", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), menuBarHeight: 24))
        s.updateSurfaces(windows: windows, dock: WinterDockInfo(frame: dockFrame), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: 0)
        s.advanceGrowth(seconds: minutes * 60, density: 3)
        return s
    }

    private func step(_ s: inout WinterScene, seconds: Double, from t0: Double = 0) {
        var t = t0
        while t < t0 + seconds {
            t += 1.0 / 60
            s.step(dt: 1.0 / 60, time: t, settings: WinterSettings(), running: true, calm: false, flakeCount: 0)
        }
    }

    /// Катить ком по земле от x0 до x1 (низ кома держим у снега).
    private func roll(_ s: inout WinterScene, _ id: Int, to x1: Double, time: Double = 1) {
        let it = s.decor.item(id)!
        s.beginDrag(id, at: CGPoint(x: it.x, y: it.y - it.tiers[0]))
        var x = it.x
        let dir: Double = x1 > x ? 1 : -1
        while (x1 - x) * dir > 0 {
            x += 3 * dir
            let cur = s.decor.item(id)!
            s.dragDecor(to: CGPoint(x: x, y: cur.y - it.tiers[0]), time: time)
        }
        s.endDrag(time: time)
    }

    func testAltClickMakesBallOnGround() throws {
        var s = scene()
        let id = try XCTUnwrap(s.addBall(atX: 200))
        let b = s.decor.item(id)!
        XCTAssertTrue(b.isBall)
        XCTAssertEqual(b.tiers[0], WinterConstants.ballStartRadius)
        XCTAssertEqual(b.anchor, .ground)
        XCTAssertEqual(b.y, s.ground!.top(atX: 200) + b.tiers[0] * WinterConstants.ballSink, accuracy: 1e-9, "стоит на сугробе, чуть утоплен")
    }

    func testRollingGrowsAndLeavesTrail() throws {
        var s = scene()
        let id = try XCTUnwrap(s.addBall(atX: 100))
        roll(&s, id, to: 220)
        let b = s.decor.item(id)!
        // r² = r0² + k·путь ≈ 36 + 2.07·120 → ≈ 16.9
        XCTAssertEqual(b.tiers[0], (36 + WinterConstants.rollGrowth * 120).squareRoot(), accuracy: 0.3)
        XCTAssertNotEqual(b.roll, 0, "ком крутится")
        XCTAssertGreaterThan(s.decor.trail.count, 30, "след по снегу")
        XCTAssertEqual(b.anchor, .ground)
        // Далеко катить — не больше предела.
        roll(&s, id, to: 1300)
        XCTAssertEqual(s.decor.item(id)!.tiers[0], WinterConstants.ballMaxRadius)
        // След гаснет.
        step(&s, seconds: WinterConstants.trailSeconds + 1, from: 1)
        XCTAssertTrue(s.decor.trail.isEmpty)
    }

    func testCarriedHighDoesNotGrow() throws {
        var s = scene()
        let id = try XCTUnwrap(s.addBall(atX: 300))
        let b = s.decor.item(id)!
        s.beginDrag(id, at: CGPoint(x: b.x, y: b.y - 6))
        for i in 1...40 { s.dragDecor(to: CGPoint(x: b.x - Double(i) * 4, y: 300), time: 1) }
        XCTAssertEqual(s.decor.item(id)!.tiers[0], WinterConstants.ballStartRadius, "в воздухе ком не растёт")
        XCTAssertNil(s.decor.item(id)!.anchor)
        s.endDrag(time: 1)
        step(&s, seconds: 1.5, from: 1)
        let landed = s.decor.item(id)!
        XCTAssertEqual(landed.anchor, .ground, "отпустили — упал на землю")
        XCTAssertEqual(landed.y, s.ground!.top(atX: landed.x) + landed.tiers[0] * WinterConstants.ballSink, accuracy: 1e-6)
    }

    func testBallOnBallMakesSnowmanUpToThreeTiers() throws {
        var s = scene()
        let base = try XCTUnwrap(s.addBall(atX: 150))
        roll(&s, base, to: 330) // большой
        let mid = try XCTUnwrap(s.addBall(atX: 900))
        roll(&s, mid, to: 1000)
        let head = try XCTUnwrap(s.addBall(atX: 1100))
        roll(&s, head, to: 1150)
        XCTAssertEqual(s.decor.snowmanCount, 3)

        func drop(_ id: Int, onto target: Int) {
            let b = s.decor.item(id)!, t = s.decor.item(target)!
            let topY = t.y + t.tierCenters.last! - t.tiers.last!
            s.beginDrag(id, at: CGPoint(x: b.x, y: b.y))
            s.dragDecor(to: CGPoint(x: t.x + 2, y: topY - 2), time: 2)
            s.endDrag(time: 2)
        }
        drop(mid, onto: base)
        var sm = s.decor.item(base)!
        XCTAssertEqual(sm.tiers.count, 2)
        XCTAssertNil(s.decor.item(mid), "ком стал ярусом")
        XCTAssertLessThanOrEqual(sm.tiers[1], sm.tiers[0] * WinterConstants.tierShrink + 1e-9)
        drop(head, onto: base)
        sm = s.decor.item(base)!
        XCTAssertEqual(sm.tiers.count, 3)
        XCTAssertEqual(s.decor.snowmanCount, 1)
        // Четвёртый ярус не ставится — ком падает рядом.
        let extra = try XCTUnwrap(s.addBall(atX: 700))
        drop(extra, onto: base)
        XCTAssertEqual(s.decor.item(base)!.tiers.count, 3)
        XCTAssertNotNil(s.decor.item(extra))
        // Ярусы друг на друге: каждый следующий выше.
        let c = sm.tierCenters
        XCTAssertTrue(zip(c, c.dropFirst()).allSatisfy { $0 > $1 })
    }

    func testLimits() {
        var s = scene()
        for i in 0..<WinterConstants.maxSnowmen { XCTAssertNotNil(s.addBall(atX: 60 + Double(i) * 120)) }
        XCTAssertNil(s.addBall(atX: 100), "не больше 10")
        XCTAssertNil(s.altClickStrip, "⌥-клику негде лепить")
        for _ in 0..<WinterConstants.maxTrees { XCTAssertNotNil(s.addTree()) }
        XCTAssertNil(s.addTree(), "не больше 3 ёлок")
    }

    func testRidesWithWindowAndFallsWhenClosed() throws {
        let w = WinterWindow(id: 5, pid: 2, frame: CGRect(x: 300, y: 400, width: 500, height: 300))
        var s = scene([w])
        let id = try XCTUnwrap(s.addBall(atX: 100))
        // Переносим ком на кромку окна.
        let b = s.decor.item(id)!
        s.beginDrag(id, at: CGPoint(x: b.x, y: b.y))
        s.dragDecor(to: CGPoint(x: 500, y: 380), time: 1)
        s.endDrag(time: 1)
        step(&s, seconds: 0.5, from: 1)
        XCTAssertEqual(s.decor.item(id)!.anchor, .window(5))
        let onWindow = s.decor.item(id)!
        // Окно уехало вправо на 100 — ком с ним.
        var m = w
        m.frame.origin.x += 100
        s.updateSurfaces(windows: [m], dock: WinterDockInfo(frame: dockFrame), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: 2)
        step(&s, seconds: 0.1, from: 2)
        XCTAssertEqual(s.decor.item(id)!.x, onWindow.x + 100, accuracy: 1e-6)
        // Окно закрыли — ком падает на то, что ниже (земля).
        s.updateSurfaces(windows: [], dock: WinterDockInfo(frame: dockFrame), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: 3)
        step(&s, seconds: 2, from: 3)
        let fell = s.decor.item(id)!
        XCTAssertEqual(fell.anchor, fell.x >= dockFrame.minX && fell.x <= dockFrame.maxX ? .dock : .ground)
    }

    func testHiddenWhenWindowEdgeCoveredHere() throws {
        let back = WinterWindow(id: 5, pid: 2, frame: CGRect(x: 300, y: 400, width: 500, height: 300))
        var s = scene([back])
        let id = try XCTUnwrap(s.addBall(atX: 100))
        let b = s.decor.item(id)!
        s.beginDrag(id, at: CGPoint(x: b.x, y: b.y))
        s.dragDecor(to: CGPoint(x: 400, y: 380), time: 1)
        s.endDrag(time: 1)
        step(&s, seconds: 0.5, from: 1)
        XCTAssertFalse(s.decor.item(id)!.hidden)
        // Спереди появилось окно, закрывшее это место кромки.
        let front = WinterWindow(id: 9, pid: 3, frame: CGRect(x: 350, y: 300, width: 200, height: 300))
        s.updateSurfaces(windows: [front, back], dock: WinterDockInfo(frame: dockFrame), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: 2)
        step(&s, seconds: 0.1, from: 2)
        XCTAssertTrue(s.decor.item(id)!.hidden, "кромку закрыло — снеговик не рисуется и мышь не ловит")
        XCTAssertFalse(s.decorHitRects.contains { $0.id == id })
    }

    func testDoubleClickDestroysAndRemoveAllMelts() throws {
        var s = scene()
        let a = try XCTUnwrap(s.addBall(atX: 200))
        let t = try XCTUnwrap(s.addTree(atX: 1200))
        _ = s.addBall(atX: 600)
        s.destroyDecor(a, time: 1)
        XCTAssertNil(s.decor.item(a), "снеговик рассыпался")
        XCTAssertFalse(s.shed.parts.isEmpty, "комья и пыль")
        s.removeAllDecor(time: 2)
        XCTAssertNotNil(s.decor.item(t), "тает, а не пропадает мгновенно")
        XCTAssertTrue(s.isClearing, "сугробы расчищаются")
        step(&s, seconds: WinterConstants.decorMeltSeconds + 0.6, from: 2)
        XCTAssertTrue(s.decor.items.isEmpty)
        XCTAssertLessThan(s.ground!.fill, 0.01, "расчищено (и снова чуть подросло)")
    }

    func testHitRectsAndAltStrip() throws {
        var s = scene()
        let id = try XCTUnwrap(s.addBall(atX: 200))
        let hit = try XCTUnwrap(s.decorHitRects.first { $0.id == id })
        XCTAssertGreaterThanOrEqual(hit.rect.width, WinterConstants.minHitSize)
        XCTAssertTrue(hit.rect.contains(CGPoint(x: 200, y: s.decor.item(id)!.y - 3)))
        let strip = try XCTUnwrap(s.altClickStrip)
        XCTAssertEqual(strip.maxY, 900)
        XCTAssertLessThanOrEqual(strip.minY, s.ground!.top(atX: 100))
        XCTAssertLessThan(strip.height, 120, "полоса только над сугробом, не на полэкрана")
    }

    func testSavedDecorRoundTripPutsWindowObjectsOnGround() throws {
        let w = WinterWindow(id: 5, pid: 2, frame: CGRect(x: 300, y: 400, width: 500, height: 300))
        var s = scene([w])
        let ball = try XCTUnwrap(s.addBall(atX: 100))
        roll(&s, ball, to: 160)
        let b = s.decor.item(ball)!
        s.beginDrag(ball, at: CGPoint(x: b.x, y: b.y))
        s.dragDecor(to: CGPoint(x: 500, y: 380), time: 1)
        s.endDrag(time: 1)
        _ = s.addTree(atX: 1250)
        step(&s, seconds: 0.5, from: 1)
        let saved = s.saved
        let data = try JSONEncoder().encode(WinterSavedScene(screens: ["t": saved]))
        let back = try JSONDecoder().decode(WinterSavedScene.self, from: data).screens["t"]!
        XCTAssertEqual(back.decor?.count, 2)

        var fresh = WinterScene(geometry: s.geometry, seed: 5)
        fresh.restore(back)
        fresh.updateSurfaces(windows: [], dock: WinterDockInfo(frame: dockFrame), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: 0)
        fresh.applyPendingRestore()
        XCTAssertEqual(fresh.decor.items.count, 2)
        XCTAssertTrue(fresh.decor.items.allSatisfy { $0.anchor == .ground || $0.anchor == .dock }, "объекты окон — на землю")
        XCTAssertEqual(fresh.decor.items.first { $0.kind == .snowman }!.tiers, s.decor.item(ball)!.tiers)

        // Старый файл без декораций читается.
        let old = try JSONDecoder().decode(WinterSavedScreen.self, from: Data(#"{"ground":0.5,"dock":0.2}"#.utf8))
        XCTAssertNil(old.decor)
    }

    func testLookComesFromSeed() {
        let a = WinterDecor(id: 1, kind: .snowman, tiers: [20, 15, 11], x: 0, y: 0, anchor: .ground, offset: 0, seed: 4)
        XCTAssertEqual(a.hat, SnowmanHat(rawValue: 4 % 3))
        XCTAssertEqual(a.scarf, SnowmanScarf(rawValue: (4 / 3) % 3))
        let looks = Set((1...30).map { WinterDecor(id: 1, kind: .snowman, tiers: [10], x: 0, y: 0, anchor: nil, offset: 0, seed: $0) }.map { "\($0.hat)-\($0.scarf)" })
        XCTAssertEqual(looks.count, 9, "все шапки и шарфы встречаются")
    }
}
