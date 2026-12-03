import CoreGraphics
import XCTest
@testable import MUWinter

/// Этап 4: гости приходят из-за края, бродят, садятся на окна, обходят курсор и кнопки заголовка, уходят через 1–3 минуты.
final class WinterGuestTests: XCTestCase {
    private let rules = WinterSurfaceRules(ownPID: 1)
    private let dockFrame = CGRect(x: 400, y: 826, width: 640, height: 68)
    private let front = WinterWindow(id: 7, pid: 2, frame: CGRect(x: 200, y: 300, width: 600, height: 300))

    private func scene(_ windows: [WinterWindow]? = nil) -> WinterScene {
        var s = WinterScene(geometry: WinterScreenGeometry(key: "t", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), menuBarHeight: 24))
        s.updateSurfaces(windows: windows ?? [front], dock: WinterDockInfo(frame: dockFrame), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: 0)
        s.advanceGrowth(seconds: 1200, density: 3)
        return s
    }

    private func run(_ s: inout WinterScene, from t0: Double, seconds: Double, dt: Double = 1.0 / 30, check: ((WinterScene, Double) -> Void)? = nil) {
        var t = t0
        while t < t0 + seconds {
            t += dt
            s.step(dt: dt, time: t, settings: WinterSettings(), running: true, calm: false, flakeCount: 0)
            check?(s, t)
        }
    }

    func testPenguinWalksInStaysOnGroundAndLeaves() {
        var s = scene()
        XCTAssertEqual(s.spawnGuest(.penguin, time: 0), 1)
        let g0 = s.guests.items[0]
        XCTAssertTrue(g0.pose.x < 0 || g0.pose.x > 1440, "приходит из-за края")
        run(&s, from: 0, seconds: 20)
        let g = s.guests.items[0]
        XCTAssertTrue(g.pose.x > 0 && g.pose.x < 1440)
        XCTAssertEqual(g.pose.y, s.ground!.top(atX: g.pose.x) + 1.2 * g.unit, accuracy: 1e-6, "стоит на сугробе")
        // Через 1–3 минуты уходит за край и пропадает.
        run(&s, from: 20, seconds: WinterConstants.guestStayMax + 200, dt: 1.0 / 15)
        XCTAssertTrue(s.guests.items.isEmpty)
    }

    func testAtMostThreeGuestsAndBullfinchesComeAsPair() {
        var s = scene()
        XCTAssertEqual(s.spawnGuest(.bullfinches, time: 0), 2)
        XCTAssertEqual(Set(s.guests.items.map(\.species)), [.bullfinchMale, .bullfinchFemale])
        XCTAssertEqual(s.spawnGuest(.bullfinches, time: 0), 0, "для второй пары нет места")
        XCTAssertEqual(s.spawnGuest(.hare, time: 0), 1)
        XCTAssertEqual(s.spawnGuest(.fox, time: 0), 0, "не больше трёх")
        XCTAssertEqual(s.guests.count, 3)
    }

    func testBirdsPerchOnEdgesButNotOnTitleButtons() {
        var s = scene()
        s.spawnGuest(.bullfinches, time: 0)
        var perched = 0
        run(&s, from: 0, seconds: 60) { sc, _ in
            for g in sc.guests.items where g.pose.mode == .perch {
                perched += 1
                if g.anchor == .window(7) {
                    XCTAssertGreaterThanOrEqual(g.pose.x, 200 + WinterConstants.titleButtonsZone, "не на кнопки заголовка переднего окна")
                    XCTAssertEqual(g.pose.y, sc.windowDrifts[7]!.top(atX: g.pose.x) + 0.4, accuracy: 1e-6)
                }
            }
        }
        XCTAssertGreaterThan(perched, 0)
        XCTAssertTrue(s.perchCandidates().allSatisfy { $0.anchor != .window(7) || $0.x >= 200 + WinterConstants.titleButtonsZone })
    }

    func testPerchedBirdFliesFromCursor() throws {
        var s = scene()
        s.spawnGuest(.bullfinches, time: 0)
        var t = 0.0
        var bird: WinterGuest?
        while t < 30 {
            t += 1.0 / 30
            s.step(dt: 1.0 / 30, time: t, settings: WinterSettings(), running: true, calm: false, flakeCount: 0)
            if let b = s.guests.items.first(where: { $0.pose.mode == .perch }) { bird = b; break }
        }
        let b = try XCTUnwrap(bird)
        s.cursor = CGPoint(x: b.pose.x + 10, y: b.pose.y - 8)
        s.step(dt: 1.0 / 30, time: t + 1.0 / 30, settings: WinterSettings(), running: true, calm: false, flakeCount: 0)
        XCTAssertEqual(s.guests.guest(b.id)?.pose.mode, .fly, "курсор рядом — вспорхнула")
    }

    func testWalkerStopsBeforeCursor() {
        var s = scene([])
        s.spawnGuest(.fox, time: 0)
        let g = s.guests.items[0]
        // Курсор у земли прямо по ходу.
        let ahead = g.pose.x < 0 ? 100.0 : 1340.0
        s.cursor = CGPoint(x: ahead, y: s.ground!.top(atX: ahead) - 20)
        var minGap = Double.infinity
        run(&s, from: 0, seconds: 12) { sc, _ in
            if let f = sc.guests.items.first { minGap = min(minGap, abs(f.pose.x - ahead)) }
        }
        XCTAssertGreaterThan(minGap, WinterConstants.guestCursorGap * 0.6, "под курсор не заходит")
    }

    func testLeaveAndPoke() {
        var s = scene()
        s.spawnGuest(.penguin, time: 0)
        s.spawnGuest(.bullfinches, time: 0)
        run(&s, from: 0, seconds: 15)
        let pid = s.guests.items.first { $0.species == .penguin }!.id
        s.pokeGuest(pid, time: 15)
        if case let .stand(_, _, flap) = s.guests.guest(pid)!.segment { XCTAssertTrue(flap, "пингвин хлопает крылышками") } else { XCTFail() }
        XCTAssertFalse(s.guestHitRects.isEmpty)
        s.guestsLeave(time: 16)
        XCTAssertTrue(s.guests.items.allSatisfy(\.leaving))
        XCTAssertTrue(s.guestHitRects.isEmpty, "уходящих не ловим мышью")
        run(&s, from: 16, seconds: 140, dt: 1.0 / 15)
        XCTAssertTrue(s.guests.items.isEmpty)
    }

    func testRemoveDecorationsSendsGuestsAway() {
        var s = scene()
        s.spawnGuest(.hare, time: 0)
        s.removeAllDecor(time: 1)
        XCTAssertTrue(s.guests.items.allSatisfy(\.leaving))
    }

    func testGuestSettingsDefaultsAndOldData() throws {
        let d = WinterSettings()
        XCTAssertEqual(d.guestKinds, [.penguin, .bullfinches, .hare], "лиса по умолчанию выключена, как в макете")
        XCTAssertTrue(d.guestsAuto)
        XCTAssertEqual(d.guestInterval, 20)
        let old = try JSONDecoder().decode(WinterSettings.self, from: Data(#"{"enabled":true,"guestKinds":["fox","nobody"],"guestInterval":7}"#.utf8))
        XCTAssertEqual(old.guestKinds, [.fox])
        XCTAssertEqual(old.guestInterval, 20)
    }
}
