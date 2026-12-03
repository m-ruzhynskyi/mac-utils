import Foundation
import CoreGraphics

func r6(_ x: Double) -> Double { (x * 1e6).rounded() / 1e6 }
var out: [String: Any] = [:]

// ГПСЧ
var pr = WinterRandom(seed: 42)
out["prng42"] = (0..<8).map { _ in pr.next() }
var p0 = WinterRandom(seed: 0)
out["prng0"] = (0..<3).map { _ in p0.next() }

// Сугробы
var drifts: [[String: Any]] = []
for (kind, seed, left, width, fill) in [(DriftKind.window, 3, 100.0, 300.0, 1.0), (.window, 11, 0, 400, 0.6), (.dock, 19, 180, 280, 1), (.ground, 29, -6, 1452, 1)] {
    let d = Drift(kind: kind, seed: seed, left: left, width: width, edgeY: 500, fill: fill)
    let xs = stride(from: left - 2, through: left + width + 2, by: 7.3).map { $0 }
    drifts.append(["kind": kind.rawValue, "seed": seed, "left": left, "width": width, "edgeY": 500, "fill": fill,
                   "xs": xs, "height": xs.map { r6(d.height(atX: $0)) }, "bottom": xs.map { r6(d.bottom(atX: $0)) }, "peak": r6(d.peak)])
}
let gd = Drift(kind: .ground, seed: 29, left: -6, width: 1452, edgeY: 900, fill: 1, dip: Span(500, 940))
let gxs = stride(from: -6.0, through: 1446, by: 31).map { $0 }
drifts.append(["kind": "ground", "seed": 29, "left": -6, "width": 1452, "edgeY": 900, "fill": 1, "dip": [500, 940],
               "xs": gxs, "height": gxs.map { r6(gd.height(atX: $0)) }, "bottom": gxs.map { r6(gd.bottom(atX: $0)) }, "peak": r6(gd.peak)])
out["drifts"] = drifts

// Видимые куски
let vis = DriftVisibility.visibleSpans(edge: Span(100, 700), y: 300,
    occluders: [CGRect(x: 200, y: 250, width: 100, height: 200), CGRect(x: 650, y: 100, width: 300, height: 150), CGRect(x: 400, y: 280, width: 10, height: 10), CGRect(x: 500, y: 400, width: 100, height: 100)],
    clip: Span(0, 690), capHeight: 12)
out["visible"] = vis.map { [$0.a, $0.b] }

// Ветер
var s = WinterSettings()
var winds: [[Double]] = []
for (w, k) in [(WinterWind.gusts, 3), (.left, 5), (.right, 1)] {
    s.wind = w; s.windStrength = k
    for t in [0.0, 1.7, 13.2, 40.5] { let ws = WinterWindState.at(time: t, settings: s, calm: false); winds.append([r6(ws.speed), r6(ws.gust)]) }
}
s = WinterSettings()
out["wind"] = winds
out["windCalmLeft"] = { var c = WinterSettings(); c.wind = .left; let w = WinterWindState.at(time: 3, settings: c, calm: true); return [w.speed, w.gust] }()

// Снег: цели и бюджет
out["snowTarget"] = [1, 3, 5].map { d -> Int in var c = WinterSettings(); c.density = d; return SnowField.target(width: 1920, height: 1080, settings: c) }
out["snowTargetEco"] = { var c = WinterSettings(); c.performance = .eco; return SnowField.target(width: 1920, height: 1080, settings: c) }()
out["budget"] = SnowField.budget(targets: [995, 700, 300])
var sf = SnowField(width: 800, height: 600, seed: 5)
sf.setCount(40, settings: s)
for i in 0..<120 { sf.step(dt: 1.0 / 60, time: Double(i) / 60, wind: WinterWindState.at(time: Double(i) / 60, settings: s, calm: false), settings: s, calm: false) }
out["snowAfter2s"] = sf.flakes.prefix(12).map { [r6($0.x), r6($0.y), Double($0.layer), r6($0.radius)] }

// Гирлянда
var gs = WinterSettings()
let g = Garland(width: 1440, y0: 24, settings: gs, calm: false)
let bulbs = g.bulbs(time: 2.5, gust: 0.3)
out["garlandSpans"] = g.spans
out["garlandBulbs"] = bulbs.prefix(9).map { [r6($0.x), r6($0.y), Double($0.color), $0.kind == .bulb ? 0 : ($0.kind == .star ? 1 : 2)] }
var levels: [[Double]] = []
for m in GarlandMode.allCases {
    gs.garlandMode = m
    let gm = Garland(width: 1440, y0: 24, settings: gs, calm: false)
    let b = gm.bulbs()
    levels.append([0, 4, 7].map { r6(gm.level(of: b[$0], time: 3.3, count: b.count)) })
}
out["garlandModes"] = GarlandMode.allCases.map(\.rawValue)
out["garlandLevels"] = levels
gs.garlandMode = .chase
let gc = Garland(width: 1440, y0: 24, settings: gs, calm: true)
out["garlandCalm"] = [gc.mode.rawValue, gc.bulbs(time: 3, gust: 1)[2].y == Garland(width: 1440, y0: 24, settings: gs, calm: true).bulbs()[2].y ? "still" : "moves"]
out["garlandBottom"] = Garland(width: 1440, y0: 24, settings: WinterSettings(), calm: false).bottom

// Осыпание
var sh = ShedField(seed: 5)
sh.burst(from: Drift(kind: .window, seed: 3, left: 100, width: 300, edgeY: 200, fill: 1), share: 0.4)
let n0 = sh.parts.count
for _ in 0..<30 { sh.step(dt: 1.0 / 30, wind: 20) { _ in 260 } }
out["shed"] = [Double(n0), Double(sh.parts.count), r6(sh.parts.first?.x ?? 0), r6(sh.parts.first?.y ?? 0)]

// Пресеты
var ps = WinterSettings()
WinterAtmosphere.blizzard.apply(to: &ps)
out["blizzard"] = [ps.density, ps.speed, ps.windStrength]
out["matchingAfterBlizzard"] = WinterAtmosphere.matching(ps)?.rawValue ?? "none"

// Константы
out["constants"] = [
  "windowMaxHeight": WinterConstants.windowMaxHeight, "dockMaxHeight": WinterConstants.dockMaxHeight, "groundMaxHeight": WinterConstants.groundMaxHeight,
  "driftStep": WinterConstants.driftStep, "windowOverhang": WinterConstants.windowOverhang, "dockOverhang": WinterConstants.dockOverhang,
  "windowFullSeconds": WinterConstants.windowFullSeconds, "dockFullSeconds": WinterConstants.dockFullSeconds, "groundFullSeconds": WinterConstants.groundFullSeconds,
  "densityGrowth": WinterConstants.densityGrowth, "minWindowWidth": WinterConstants.minWindowWidth, "minVisibleSegment": WinterConstants.minVisibleSegment,
  "menuBarGap": WinterConstants.menuBarGap, "jerkSpeed": WinterConstants.jerkSpeed, "jerkKeep": WinterConstants.jerkKeep, "dragSpeed": WinterConstants.dragSpeed,
  "dragLossPerSecond": WinterConstants.dragLossPerSecond, "clearSeconds": WinterConstants.clearSeconds, "maxShedParticles": WinterConstants.maxShedParticles,
  "flakesPerMegapoint": WinterConstants.flakesPerMegapoint, "maxFlakes": WinterConstants.maxFlakes, "layerShare": WinterConstants.layerShare,
  "speedScale": WinterConstants.speedScale, "sizeScale": WinterConstants.sizeScale, "windBase": WinterConstants.windBase, "windGust": WinterConstants.windGust,
  "windStrength": WinterConstants.windStrength, "calmWind": WinterConstants.calmWind, "calmSpeed": WinterConstants.calmSpeed, "calmSway": WinterConstants.calmSway,
  "garlandSpan": WinterConstants.garlandSpan, "garlandSag": WinterConstants.garlandSag, "garlandBulbT": WinterConstants.garlandBulbT,
  "breathPeriod": WinterConstants.breathPeriod, "brightness": WinterConstants.brightness, "frameRates": WinterConstants.frameRates,
  "idlePollHz": WinterConstants.idlePollHz, "movingPollHz": WinterConstants.movingPollHz, "movingHoldSeconds": WinterConstants.movingHoldSeconds,
] as [String: Any]

let data = try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .prettyPrinted])
FileManager.default.createFile(atPath: CommandLine.arguments[1], contents: data)
print("ok", data.count)
