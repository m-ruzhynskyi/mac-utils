import QuartzCore
import CoreGraphics
import Foundation

/// Слои оверлея одного экрана (Core Animation): дальний снег → сугробы → осыпание → гирлянда → ближний снег.
/// Сугробы — битмапы, перерисовываются только при росте или смене видимых кусков; при сдвиге окна слой просто едет.
/// Снежинки — пул слоёв со спрайтами, в кадре меняются только позиция и прозрачность.
/// Тот же слой рендерится офскрин в PNG (`WinterSnapshot`) — проверка без окна на экране пользователя.
package final class WinterLayerRenderer {
    package let root = CALayer()
    private let farLayer = CALayer()
    private let driftLayer = CALayer()
    private let shedLayer = CALayer()
    private let garlandLayer = CALayer()
    private let wire = CAShapeLayer()
    private let wireHighlight = CAShapeLayer()
    private let nearLayer = CALayer()

    private var farPool: [CALayer] = []
    private var nearPool: [CALayer] = []
    private var shedPool: [CALayer] = []
    private var driftLayers: [String: CALayer] = [:]
    private var driftKeys: [String: String] = [:]
    private var bulbLayers: [(glow: CALayer, body: CALayer)] = []
    private var garlandKey = ""

    private var sprites: WinterSprites
    private var palette: WinterPalette
    package private(set) var scale: Double
    private var size: CGSize = .zero
    /// Сколько раз перерисовывался какой-нибудь сугроб (для тестов и замеров).
    package private(set) var driftRedraws = 0

    package init(dark: Bool, scale: Double) {
        sprites = WinterSprites(dark: dark)
        palette = WinterPalette(dark: dark)
        self.scale = scale
        for l in [root, farLayer, driftLayer, shedLayer, garlandLayer, nearLayer] {
            l.actions = Self.noActions
            l.masksToBounds = false
        }
        root.addSublayer(farLayer)
        root.addSublayer(driftLayer)
        root.addSublayer(shedLayer)
        root.addSublayer(garlandLayer)
        root.addSublayer(nearLayer)
        for s in [wire, wireHighlight] {
            s.actions = Self.noActions
            s.fillColor = nil
            garlandLayer.addSublayer(s)
        }
        wire.lineWidth = 1.5
        wireHighlight.lineWidth = 0.5
        wireHighlight.strokeColor = CGColor(gray: 1, alpha: 0.18)
    }

    static let noActions: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "contents": NSNull(),
                                                 "transform": NSNull(), "hidden": NSNull(), "path": NSNull(), "frame": NSNull(),
                                                 "sublayers": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull()]

    package var isDark: Bool { palette.dark }

    package func setAppearance(dark: Bool, scale: Double) {
        guard dark != palette.dark || scale != self.scale else { return }
        sprites = WinterSprites(dark: dark)
        palette = WinterPalette(dark: dark)
        self.scale = scale
        driftKeys.removeAll()
        garlandKey = ""
        for l in farPool + nearPool + shedPool { l.contents = nil }
    }

    /// Обновить все слои по сцене. `garland` — nil, если гирлянда выключена.
    package func render(scene: WinterScene, garland: Garland?, time: Double, gust: Double, calm: Bool, drawSnow: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let size = scene.size
        if size != self.size {
            self.size = size
            for l in [root, farLayer, driftLayer, shedLayer, garlandLayer, nearLayer, wire, wireHighlight] {
                l.frame = CGRect(origin: .zero, size: size)
            }
        }
        root.contentsScale = scale
        renderFlakes(scene: scene, time: time, calm: calm, visible: drawSnow)
        renderDrifts(scene: scene)
        renderShed(scene: scene)
        renderGarland(garland, time: time, gust: gust)
    }

    // MARK: Снег

    private func renderFlakes(scene: WinterScene, time: Double, calm: Bool, visible: Bool) {
        let flakes = visible ? scene.snow.flakes : []
        let H = Double(size.height)
        let sway = calm ? WinterConstants.calmSway : 1
        var nFar = 0, nNear = 0
        for f in flakes {
            let layer: CALayer
            if f.layer == 0 {
                layer = pooled(&farPool, nFar, in: farLayer); nFar += 1
            } else {
                layer = pooled(&nearPool, nNear, in: nearLayer); nNear += 1
            }
            let img = f.crystal ? sprites.crystal : (f.layer == 0 ? sprites.far : (f.layer == 1 ? sprites.mid : sprites.bokeh))
            if layer.contents == nil || (layer.contents as! CGImage) !== img { layer.contents = img }
            let r = f.radius
            layer.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
            layer.position = CGPoint(x: f.drawX(time: time, sway: sway), y: H - f.y)
            layer.opacity = Float(f.alpha * WinterMath.clamp(1.12 - 0.34 * f.y / H, 0.3, 1))
            layer.setAffineTransform(f.crystal ? CGAffineTransform(rotationAngle: -f.rotation) : .identity)
            layer.isHidden = false
        }
        hideRest(farPool, from: nFar)
        hideRest(nearPool, from: nNear)
    }

    private func pooled(_ pool: inout [CALayer], _ i: Int, in parent: CALayer) -> CALayer {
        if i < pool.count { return pool[i] }
        let l = CALayer()
        l.actions = Self.noActions
        parent.addSublayer(l)
        pool.append(l)
        return l
    }

    private func hideRest(_ pool: [CALayer], from i: Int) {
        guard i < pool.count else { return }
        for l in pool[i...] where !l.isHidden { l.isHidden = true }
    }

    // MARK: Сугробы

    private func renderDrifts(scene: WinterScene) {
        let H = Double(size.height)
        var used = Set<String>()
        var items: [(String, Drift)] = scene.windowDrifts.sorted { $0.key < $1.key }
            .filter { !$0.value.visible.isEmpty && $0.value.fill > 0.001 }.map { ("w\($0.key)", $0.value) }
        if let d = scene.dock, d.fill > 0.001 { items.append(("dock", d)) }
        if let g = scene.ground, g.fill > 0.001 { items.insert(("ground", g), at: 0) }
        for (id, d) in items {
            used.insert(id)
            let layer = driftLayers[id] ?? {
                let l = CALayer()
                l.actions = Self.noActions
                driftLayer.addSublayer(l)
                driftLayers[id] = l
                return l
            }()
            let b = DriftPainter.bounds(of: d, screenHeight: H)
            // Ключ формы — всё, кроме положения: окно двигается — слой едет без перерисовки.
            let spans = DriftPainter.clipSpans(of: d).map { "\(Int(($0.a - d.left) * 2)):\(Int(($0.b - d.left) * 2))" }.joined(separator: ",")
            let key = "\(Int(d.width)):\(Int(d.fill * 200)):\(d.extraVersion):\(spans):\(palette.dark)"
            if driftKeys[id] != key {
                driftKeys[id] = key
                driftRedraws += 1
                let palette = self.palette
                layer.contents = WinterBitmap.make(width: b.width, height: b.height, scale: scale) { c in
                    c.translateBy(x: -b.minX, y: -b.minY)
                    DriftPainter.draw(d, in: c, palette: palette, screenHeight: H)
                }
            }
            layer.frame = CGRect(x: b.minX, y: H - b.maxY, width: b.width, height: b.height)
            layer.isHidden = false
        }
        for (id, l) in driftLayers where !used.contains(id) {
            l.removeFromSuperlayer()
            driftLayers[id] = nil
            driftKeys[id] = nil
        }
    }

    // MARK: Осыпание

    private func renderShed(scene: WinterScene) {
        let H = Double(size.height)
        var n = 0
        for p in scene.shed.parts {
            let l = pooled(&shedPool, n, in: shedLayer); n += 1
            switch p.kind {
            case .powder:
                l.contents = sprites.far
                let r = p.radius * 1.3
                l.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
                l.opacity = Float(WinterMath.clamp(p.life / p.life0, 0, 1) * 0.85)
                l.setAffineTransform(.identity)
            case .clump, .landed:
                l.contents = sprites.clumps[p.seed % sprites.clumps.count]
                let r = p.radius * 1.2
                l.bounds = CGRect(x: 0, y: 0, width: 2 * r * p.stretch, height: 2 * r * (p.kind == .landed ? 0.7 : 1))
                l.opacity = p.kind == .landed ? Float(WinterMath.clamp(p.life / p.life0, 0, 1)) : 1
                l.setAffineTransform(CGAffineTransform(rotationAngle: p.kind == .landed ? 0 : -p.rotation))
            }
            l.position = CGPoint(x: p.x, y: H - p.y)
            l.isHidden = false
        }
        hideRest(shedPool, from: n)
    }

    // MARK: Гирлянда

    private func renderGarland(_ g: Garland?, time: Double, gust: Double) {
        guard let g else {
            garlandLayer.isHidden = true
            return
        }
        garlandLayer.isHidden = false
        let H = Double(size.height)
        let path = CGMutablePath(), hi = CGMutablePath()
        for i in 0..<g.spans {
            let a = g.arc(i, time: time, gust: gust)
            path.move(to: CGPoint(x: a.ax, y: H - g.y0))
            path.addQuadCurve(to: CGPoint(x: a.bx, y: H - g.y0), control: CGPoint(x: a.cx, y: H - a.cy))
            hi.move(to: CGPoint(x: a.ax, y: H - g.y0 + 0.4))
            hi.addQuadCurve(to: CGPoint(x: a.bx, y: H - g.y0 + 0.4), control: CGPoint(x: a.cx, y: H - a.cy + 0.4))
        }
        wire.path = path
        wireHighlight.path = hi
        wire.strokeColor = palette.wire

        let bulbs = g.bulbs(time: time, gust: gust)
        let key = "\(bulbs.count):\(g.palette.rawValue):\(g.starsAndTrees):\(palette.dark):\(scale)"
        if key != garlandKey {
            garlandKey = key
            for b in bulbLayers { b.glow.removeFromSuperlayer(); b.body.removeFromSuperlayer() }
            bulbLayers = bulbs.map { b in
                let glow = CALayer(), body = CALayer()
                glow.actions = Self.noActions
                body.actions = Self.noActions
                glow.contents = sprites.glow(b.color)
                body.contents = sprites.bulb(b.kind, color: b.color, scale: max(2, scale) * WinterConstants.garlandBulbScale)
                let k = WinterConstants.garlandBulbScale
                body.bounds = CGRect(x: 0, y: 0, width: WinterSprites.bulbSize.width * k, height: WinterSprites.bulbSize.height * k)
                body.anchorPoint = CGPoint(x: 0.5, y: 1)
                body.contentsScale = max(2, scale)
                garlandLayer.insertSublayer(glow, below: wire)
                garlandLayer.addSublayer(body)
                return (glow, body)
            }
        }
        let dark = palette.dark
        for (i, b) in bulbs.enumerated() where i < bulbLayers.count {
            let level = g.level(of: b, time: time, count: bulbs.count)
            let (glow, body) = bulbLayers[i]
            let rr = (dark ? 17.0 : 12.0) * WinterConstants.garlandBulbScale * (0.75 + 0.4 * level)
            glow.bounds = CGRect(x: 0, y: 0, width: 2 * rr, height: 2 * rr)
            glow.position = CGPoint(x: b.x, y: H - b.y - 5 * WinterConstants.garlandBulbScale)
            glow.opacity = Float((dark ? 0.95 : 0.55) * level)
            body.position = CGPoint(x: b.x, y: H - b.y)
            body.opacity = Float(0.55 + 0.45 * level / max(0.01, g.brightness))
            let ang = g.calm ? 0 : 0.18 * sin(time * 1.3 + Double(b.index) * 2) + gust * 0.25
            body.setAffineTransform(CGAffineTransform(rotationAngle: -ang))
        }
    }
}
