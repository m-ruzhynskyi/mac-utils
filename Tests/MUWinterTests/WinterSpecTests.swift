import CoreGraphics
import XCTest
@testable import MUWinter

/// Общая спецификация с Windows-версией: `docs/winter-constants.json` и `Tests/Fixtures/winter/vectors.json`.
/// Пересоздать векторы после осознанного изменения поведения: `MU_WINTER_WRITE_VECTORS=1 swift test --filter WinterSpecTests`
/// (и строка в `.audit/winter-shared.log` для Windows-версии).
final class WinterSpecTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let constantsURL = root.appendingPathComponent("docs/winter-constants.json")
    static let vectorsURL = root.appendingPathComponent("Tests/Fixtures/winter/vectors.json")

    // MARK: Константы

    static var constants: [String: Any] {
        typealias C = WinterConstants
        return [
            "windowMaxHeight": C.windowMaxHeight, "dockMaxHeight": C.dockMaxHeight, "groundMaxHeight": C.groundMaxHeight,
            "driftStep": C.driftStep, "windowOverhang": C.windowOverhang, "dockOverhang": C.dockOverhang,
            "windowFullSeconds": C.windowFullSeconds, "dockFullSeconds": C.dockFullSeconds, "groundFullSeconds": C.groundFullSeconds,
            "densityGrowth": C.densityGrowth, "minWindowWidth": C.minWindowWidth, "minVisibleSegment": C.minVisibleSegment,
            "menuBarGap": C.menuBarGap, "jerkSpeed": C.jerkSpeed, "jerkKeep": C.jerkKeep, "dragSpeed": C.dragSpeed,
            "dragLossPerSecond": C.dragLossPerSecond, "clearSeconds": C.clearSeconds, "maxShedParticles": C.maxShedParticles,
            "flakesPerMegapoint": C.flakesPerMegapoint, "maxFlakes": C.maxFlakes, "layerShare": C.layerShare,
            "speedScale": C.speedScale, "sizeScale": C.sizeScale, "windBase": C.windBase, "windGust": C.windGust,
            "windStrength": C.windStrength, "calmWind": C.calmWind, "calmSpeed": C.calmSpeed, "calmSway": C.calmSway,
            "garlandSpan": C.garlandSpan, "garlandSag": C.garlandSag, "garlandBulbScale": C.garlandBulbScale, "garlandBulbT": C.garlandBulbT,
            "breathPeriod": C.breathPeriod, "brightness": C.brightness, "frameRates": C.frameRates,
            "idlePollHz": C.idlePollHz, "movingPollHz": C.movingPollHz, "movingHoldSeconds": C.movingHoldSeconds,
            "shakeMinLeg": C.shakeMinLeg, "shakeReversalWindow": C.shakeReversalWindow, "shakeBurstShares": C.shakeBurstShares,
            "shakeKeepFirst": C.shakeKeepFirst, "shakeKeepNext": C.shakeKeepNext, "landCap": C.landCap, "landedSeconds": C.landedSeconds,
            "decorScale": C.decorScale, "ballStartRadius": C.ballStartRadius, "ballMaxRadius": C.ballMaxRadius, "rollGrowth": C.rollGrowth,
            "rollSnap": C.rollSnap, "ballSink": C.ballSink, "tierOverlap": C.tierOverlap, "tierShrink": C.tierShrink, "stackReach": C.stackReach,
            "maxTiers": C.maxTiers, "maxSnowmen": C.maxSnowmen, "maxTrees": C.maxTrees, "treeHalfWidth": C.treeHalfWidth,
            "treeHeight": C.treeHeight, "dropTolerance": C.dropTolerance, "decorGravity": C.decorGravity,
            "decorMeltSeconds": C.decorMeltSeconds, "trailSeconds": C.trailSeconds, "maxTrailPoints": C.maxTrailPoints,
            "minHitSize": C.minHitSize, "altStripMin": C.altStripMin,
            "maxGuests": C.maxGuests, "guestStayMin": C.guestStayMin, "guestStayMax": C.guestStayMax,
            "guestCursorGap": C.guestCursorGap, "titleButtonsZone": C.titleButtonsZone, "perchSeconds": C.perchSeconds,
            "glowMaxSparks": C.glowMaxSparks, "glowBurst": C.glowBurst, "glowPrintSeconds": C.glowPrintSeconds, "glowMaxPrints": C.glowMaxPrints,
        ]
    }

    func testConstantsFileMatchesCode() throws {
        if ProcessInfo.processInfo.environment["MU_WINTER_WRITE_VECTORS"] != nil {
            let data = try JSONSerialization.data(withJSONObject: Self.constants, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: Self.constantsURL)
        }
        let file = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.constantsURL)) as! [String: Any]
        XCTAssertEqual(Set(file.keys), Set(Self.constants.keys))
        for (k, v) in Self.constants {
            XCTAssertTrue(Self.same(file[k] as Any, v), "\(k): в файле \(String(describing: file[k])), в коде \(v)")
        }
    }

    static func same(_ a: Any, _ b: Any) -> Bool {
        if let x = a as? NSNumber, let y = b as? Double { return abs(x.doubleValue - y) < 1e-9 }
        if let x = a as? NSNumber, let y = b as? Int { return x.intValue == y }
        if let x = a as? [Any], let y = b as? [Double] { return x.count == y.count && zip(x, y).allSatisfy { same($0, $1) } }
        if let x = a as? [Any], let y = b as? [Int] { return x.count == y.count && zip(x, y).allSatisfy { same($0, $1) } }
        return false
    }

    // MARK: Векторы

    static func r6(_ v: Double) -> Double { (v * 1e6).rounded() / 1e6 }

    static func makeVectors() -> [String: Any] {
        var out: [String: Any] = ["version": 1]

        // Случайность.
        out["random"] = [0, 7, 3 * 7919, 123_456].map { seed -> [String: Any] in
            var r = WinterRandom(seed: Double(seed))
            return ["seed": seed, "values": (0..<5).map { _ in r6(r.next()) }]
        }

        // Сугробы: высоты в точках при fill = 1 и 0.5.
        var drifts: [[String: Any]] = []
        for (kind, seed, width, dip) in [(DriftKind.window, 3, 290.0, nil as Span?), (.window, 11, 61, nil), (.dock, 19, 640, nil),
                                         (.ground, 29, 1452, Span(400, 1040))] {
            let d = Drift(kind: kind, seed: seed, left: kind == .ground ? -6 : 0, width: width, edgeY: 500, fill: 1, dip: dip)
            var half = d
            half.fill = 0.5
            let xs = stride(from: d.left, through: d.right, by: max(1, width / 12)).map { $0 }
            drifts.append(["kind": kind.rawValue, "seed": seed, "left": d.left, "width": width, "edgeY": 500,
                           "dip": dip.map { [$0.a, $0.b] } as Any,
                           "x": xs.map(r6), "heightFull": xs.map { r6(d.height(atX: $0)) }, "heightHalf": xs.map { r6(half.height(atX: $0)) },
                           "bottom": xs.map { r6(d.bottom(atX: $0)) }])
        }
        out["drifts"] = drifts

        // Рост.
        out["growth"] = [(DriftKind.window, 1, 300.0), (.window, 5, 300), (.ground, 3, 600), (.dock, 2, 1000)].map { kind, density, dt -> [String: Any] in
            var d = Drift(kind: kind, seed: 1, left: 0, width: 100, edgeY: 0)
            d.grow(dt: dt, density: density)
            return ["kind": kind.rawValue, "density": density, "seconds": dt, "fill": r6(d.fill)]
        }

        // Видимые куски кромки.
        let cases: [(Span, Double, [CGRect])] = [
            (Span(100, 500), 200, [CGRect(x: 300, y: 150, width: 400, height: 300)]),
            (Span(100, 500), 200, [CGRect(x: 200, y: 50, width: 100, height: 145)]),
            (Span(100, 500), 200, [CGRect(x: 200, y: 50, width: 100, height: 100)]),
            (Span(-100, 400), 200, [CGRect(x: 10, y: 100, width: 380, height: 200)]),
            (Span(0, 1000), 300, [CGRect(x: 100, y: 0, width: 50, height: 900), CGRect(x: 120, y: 290, width: 300, height: 30),
                                  CGRect(x: 900, y: 299, width: 50, height: 10)]),
        ]
        out["visibility"] = cases.map { edge, y, occ -> [String: Any] in
            let spans = DriftVisibility.visibleSpans(edge: edge, y: y, occluders: occ, clip: Span(0, 1440), capHeight: 12)
            return ["edge": [edge.a, edge.b], "y": y, "occluders": occ.map { [$0.minX, $0.minY, $0.width, $0.height] },
                    "clip": [0, 1440], "capHeight": 12, "visible": spans.map { [$0.a, $0.b] }]
        }

        // Ветер.
        var wind: [[String: Any]] = []
        for mode in WinterWind.allCases {
            for strength in [1, 3, 5] {
                var s = WinterSettings()
                s.wind = mode; s.windStrength = strength
                let ts = [0.0, 1.5, 4, 9.25, 30]
                wind.append(["mode": mode.rawValue, "strength": strength, "t": ts,
                             "speed": ts.map { r6(WinterWindState.at(time: $0, settings: s, calm: false).speed) },
                             "gust": ts.map { r6(WinterWindState.at(time: $0, settings: s, calm: false).gust) }])
            }
        }
        out["wind"] = wind

        // Гирлянда.
        var garland: [[String: Any]] = []
        for mode in GarlandMode.allCases {
            for calm in [false, true] {
                var s = WinterSettings()
                s.garlandMode = mode
                let g = Garland(width: 1000, y0: 24, settings: s, calm: calm)
                let bulbs = g.bulbs(time: 2, gust: 0.4)
                garland.append(["mode": mode.rawValue, "calm": calm, "width": 1000, "y0": 24, "time": 2, "gust": 0.4, "spans": g.spans,
                                "bulbs": bulbs.prefix(7).map { ["x": r6($0.x), "y": r6($0.y), "kind": $0.kind.rawValue, "color": String(format: "#%06X", $0.color)] },
                                "level": [0.0, 0.7, 2.2].map { t in bulbs.prefix(7).map { r6(g.level(of: $0, time: t, count: bulbs.count)) } }])
            }
        }
        out["garland"] = garland

        // Снег: число снежинок по плотности и общий предел.
        out["flakes"] = [
            "targets1440x900": (1...5).map { d -> Int in var s = WinterSettings(); s.density = d; return SnowField.target(width: 1440, height: 900, settings: s) },
            "budget": ["in": [1200, 900, 600], "out": SnowField.budget(targets: [1200, 900, 600])],
        ]

        // Сцена: перетаскивание, рывок, закрытие.
        var scene = WinterScene(geometry: WinterScreenGeometry(key: "s", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), menuBarHeight: 24))
        let rules = WinterSurfaceRules(ownPID: 1)
        let w = WinterWindow(id: 1, pid: 2, frame: CGRect(x: 100, y: 300, width: 400, height: 300))
        scene.updateSurfaces(windows: [w], dock: WinterDockInfo(frame: nil), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: 0)
        scene.advanceGrowth(seconds: 900, density: 3)
        var steps: [[String: Any]] = [["t": 0, "x": 100, "fill": r6(scene.windowDrifts[1]!.fill)]]
        for (t, x) in [(0.25, 130.0), (0.25 + 1.0 / 60, 140), (0.25 + 2.0 / 60, 260)] {
            var m = w
            m.frame.origin.x = x
            scene.updateSurfaces(windows: [m], dock: WinterDockInfo(frame: nil), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: t)
            steps.append(["t": r6(t), "x": x, "fill": r6(scene.windowDrifts[1]!.fill)])
        }
        out["sceneDrag"] = steps

        // Встряска: смещения окна по кадрам 60 Гц → номер стряхивания (или -1) и наполнение после кадра.
        var shakeScene = WinterScene(geometry: WinterScreenGeometry(key: "s", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), menuBarHeight: 24))
        var sw = WinterWindow(id: 1, pid: 2, frame: CGRect(x: 300, y: 300, width: 500, height: 300))
        shakeScene.updateSurfaces(windows: [sw], dock: WinterDockInfo(frame: nil), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: 0)
        shakeScene.advanceGrowth(seconds: 900, density: 3)
        var detector = ShakeDetector()
        var shake: [[String: Any]] = []
        let pattern: [Double] = [8, 8, 8, -8, -8, -8, 8, 8, 8, -8, -8, -8, 8, 8, 8, 2, 2, 2]
        for (i, dx) in pattern.enumerated() {
            let t = Double(i + 1) / 60
            let k = detector.moved(id: 1, dx: dx, dy: 0, now: t) ?? -1
            sw.frame.origin.x += dx
            shakeScene.updateSurfaces(windows: [sw], dock: WinterDockInfo(frame: nil), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: t)
            shake.append(["t": r6(t), "dx": dx, "burst": k, "fill": r6(shakeScene.windowDrifts[1]!.fill)])
        }
        out["shake"] = shake

        // Снеговик: ком катят по земле на 150 pt шагами по 3, ставят на него второй ком; ярусы и центры ярусов.
        var ds = WinterScene(geometry: WinterScreenGeometry(key: "s", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), menuBarHeight: 24))
        ds.updateSurfaces(windows: [], dock: WinterDockInfo(frame: nil), settings: WinterSettings(), rules: rules, ownWindowIDs: [], now: 0)
        ds.advanceGrowth(seconds: 1200, density: 3)
        var rollSteps: [[String: Any]] = []
        let a = ds.addBall(atX: 100)!
        ds.beginDrag(a, at: CGPoint(x: 100, y: ds.decor.item(a)!.y - 3))
        var x = 100.0
        for i in 1...50 {
            x += 3
            ds.dragDecor(to: CGPoint(x: x, y: ds.decor.item(a)!.y - 3), time: 1)
            if i % 10 == 0 { rollSteps.append(["x": x, "r": r6(ds.decor.item(a)!.tiers[0]), "y": r6(ds.decor.item(a)!.y)]) }
        }
        ds.endDrag(time: 1)
        let b = ds.addBall(atX: 600)!
        let t = ds.decor.item(a)!
        ds.beginDrag(b, at: CGPoint(x: 600, y: ds.decor.item(b)!.y))
        ds.dragDecor(to: CGPoint(x: t.x, y: t.y + t.tierCenters[0] - t.tiers[0] - 2), time: 2)
        ds.endDrag(time: 2)
        let sm = ds.decor.item(a)!
        out["snowman"] = ["roll": rollSteps, "tiers": sm.tiers.map(r6), "centers": sm.tierCenters.map(r6), "count": ds.decor.snowmanCount]

        // Сияющие звери: позы по времени выхода (формулы макета) и шаг ноги.
        func pose(_ p: GlowPose) -> [String: Any] {
            ["mode": p.mode.rawValue, "x": r6(p.x), "y": r6(p.y), "a": r6(p.a), "g": r6(p.g), "neck": r6(p.neck), "look": r6(p.look),
             "turn": r6(p.turn), "land": r6(p.land), "dir": p.dir]
        }
        var deer = GlowBeast(kind: .deer, start: 0); deer.x0 = 300; deer.x1 = 155; deer.x2 = 35
        var fox = GlowBeast(kind: .fox, start: 0); fox.x0 = 100; fox.x1 = 250; fox.x2 = 500
        var owl = GlowBeast(kind: .owl, start: 0)
        owl.from = CGPoint(x: -20, y: 160); owl.via = CGPoint(x: 200, y: 140); owl.perchPoint = CGPoint(x: 420, y: 300.5); owl.to = CGPoint(x: 1480, y: 80)
        let us = [0.5, 1.0, 3.0, 5.5, 7.0, 9.0, 10.5, 11.5, 12.2, 14.0, 16.0, 17.0]
        out["glow"] = [
            "scale": GlowKind.allCases.map { ["kind": $0.rawValue, "scale": r6($0.scale), "duration": $0.duration] },
            "deer": us.map { ["u": $0, "pose": pose(deer.poseAt($0))] },
            "fox": us.map { ["u": $0, "pose": pose(fox.poseAt($0))] },
            "owl": us.map { ["u": $0, "pose": pose(owl.poseAt($0))] },
            "gaitFoot": [0.0, 0.2, 0.45, 0.6, 0.85].map { g -> [String: Any] in
                let f = glowGaitFoot(g, 0.25, duty: 0.62, amp: 8.4, lift: 3.6)
                return ["g": g, "dx": r6(f.dx), "dy": r6(f.dy), "down": f.down]
            },
        ]

        // Политика.
        var s = WinterSettings()
        s.enabled = true
        out["policy"] = [
            ["conditions": "none", "state": describe(WinterPolicy.state(settings: s, conditions: WinterConditions()))],
            ["conditions": "battery", "state": describe(WinterPolicy.state(settings: s, conditions: WinterConditions(onBattery: true)))],
            ["conditions": "reduceMotion", "state": describe(WinterPolicy.state(settings: s, conditions: WinterConditions(reduceMotion: true)))],
            ["conditions": "moonlightFront", "state": describe(WinterPolicy.state(settings: s, conditions: WinterConditions(frontmostBundleID: WinterSettings.moonlightBundleID)))],
        ]

        // Пресеты.
        out["presets"] = WinterAtmosphere.allCases.map { p -> [String: Any] in
            var s = WinterSettings()
            p.apply(to: &s)
            return ["id": p.rawValue, "snowOn": s.snowOn, "density": s.density, "speed": s.speed, "wind": s.wind.rawValue,
                    "windStrength": s.windStrength, "garlandOn": s.garlandOn, "garlandMode": s.garlandMode.rawValue, "palette": s.palette.rawValue,
                    "soundOn": s.soundOn, "soundWind": s.soundWind, "soundCrunch": s.soundCrunch, "soundFire": s.soundFire]
        }
        return out
    }

    static func describe(_ s: WinterRunState) -> String {
        switch s {
        case .off: return "off"
        case .paused(let r): return "paused:\(r.rawValue)"
        case let .running(p, calm): return "running:\(p.rawValue)\(calm ? ":calm" : "")"
        }
    }

    func testVectorsMatch() throws {
        let fresh = Self.makeVectors()
        let data = try JSONSerialization.data(withJSONObject: fresh, options: [.prettyPrinted, .sortedKeys])
        if ProcessInfo.processInfo.environment["MU_WINTER_WRITE_VECTORS"] != nil {
            try FileManager.default.createDirectory(at: Self.vectorsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: Self.vectorsURL)
        }
        let saved = try Data(contentsOf: Self.vectorsURL)
        let a = try JSONSerialization.jsonObject(with: saved) as! NSDictionary
        let b = try JSONSerialization.jsonObject(with: data) as! NSDictionary
        for key in b.allKeys as! [String] {
            XCTAssertEqual(a[key] as? NSObject, b[key] as? NSObject, "раздел \(key) разошёлся с Tests/Fixtures/winter/vectors.json")
        }
    }
}
