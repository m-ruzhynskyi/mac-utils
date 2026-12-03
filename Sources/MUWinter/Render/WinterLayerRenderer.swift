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
    private let decorLayer = CALayer()
    private let trailLayer = CAShapeLayer()
    private let guestLayer = CALayer()
    private let glowLayer = CALayer()
    private var glowPool: [CAShapeLayer] = []
    /// Сияющие звери: яркость 0…1 и отсвет на снег (из настроек; задаёт контроллер).
    package var glowBrightness = 1.0
    package var glowLight = true
    /// Сколько слоёв занято сияющим зверем в последнем кадре (тесты и замер).
    package private(set) var glowLayersInUse = 0
    private var guestLayers: [Int: CALayer] = [:]
    private var guestDrawn: [Int: Double] = [:]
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
    private var decorLayers: [Int: DecorLayers] = [:]
    private var trailKey = ""

    /// Слои одной декорации: тело-битмап, у кома — вращающееся зерно, у ёлки — свечение огоньков и звезды.
    private final class DecorLayers {
        let body = CALayer()
        let grain = CALayer()
        var glows: [(layer: CALayer, i: Int)] = []
        let star = CALayer()
        var key = ""
        var bounds = CGRect.zero
    }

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
        for l in [root, farLayer, driftLayer, decorLayer, trailLayer, shedLayer, garlandLayer, nearLayer] {
            l.actions = Self.noActions
            l.masksToBounds = false
        }
        root.addSublayer(farLayer)
        root.addSublayer(driftLayer)
        root.addSublayer(decorLayer)
        decorLayer.addSublayer(trailLayer)
        guestLayer.actions = Self.noActions
        root.addSublayer(guestLayer)
        glowLayer.actions = Self.noActions
        // Координаты зверя — экранные, y вниз: так проще переносить преобразования из рисования.
        glowLayer.isGeometryFlipped = true
        root.addSublayer(glowLayer)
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
        trailKey = ""
        for d in decorLayers.values { d.key = "" }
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
            for l in [root, farLayer, driftLayer, decorLayer, trailLayer, shedLayer, garlandLayer, nearLayer, wire, wireHighlight, glowLayer] {
                l.frame = CGRect(origin: .zero, size: size)
            }
        }
        root.contentsScale = scale
        renderFlakes(scene: scene, time: time, calm: calm, visible: drawSnow)
        renderDrifts(scene: scene)
        renderDecor(scene: scene, time: time, calm: calm)
        renderGuests(scene: scene, time: time, gust: gust, calm: calm)
        renderGlow(scene: scene, time: time, calm: calm)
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

    // MARK: Снеговики и ёлки

    /// Сколько раз перерисовывалась декорация (тесты: катание кома не перерисовывает всё подряд).
    package private(set) var decorRedraws = 0

    private func renderDecor(scene: WinterScene, time: Double, calm: Bool) {
        let H = Double(size.height)
        renderTrail(scene: scene)
        var used = Set<Int>()
        for d in scene.decor.items {
            used.insert(d.id)
            let L = decorLayers[d.id] ?? {
                let l = DecorLayers()
                for x in [l.body, l.grain, l.star] { x.actions = Self.noActions }
                l.body.addSublayer(l.grain)
                l.body.addSublayer(l.star)
                decorLayer.addSublayer(l.body)
                decorLayers[d.id] = l
                return l
            }()
            let pal = palette, sc = scale
            // Ком катится — радиус меняется плавно; битмап переделывается шагами по 0.25 pt.
            let shapeKey: String
            switch d.kind {
            case .snowman: shapeKey = "s:" + d.tiers.map { String(Int(($0 * 4).rounded())) }.joined(separator: ",")
            case .tree: shapeKey = "t:\(Int(d.scale * 100))"
            }
            let key = "\(shapeKey):\(d.seed):\(pal.dark):\(sc)"
            if key != L.key {
                L.key = key
                decorRedraws += 1
                var still = d
                still.roll = 0
                let b = d.kind == .tree ? DecorPainter.treeBounds(d) : DecorPainter.snowmanBounds(d)
                L.bounds = b
                L.body.contents = WinterBitmap.make(width: b.width, height: b.height, scale: sc) { c in
                    c.translateBy(x: -b.minX, y: -b.minY)
                    if d.isBall {
                        DecorPainter.contact(c, 2 * d.tiers[0] / 17, 0, rx: d.tiers[0] * 27 / 17, ry: d.tiers[0] * 6 / 17, pal, a: 0.42)
                        DecorPainter.snowBall(c, 0, still.tierCenters[0], d.tiers[0], seed: d.seed + 1, pal, grain: false)
                    } else if d.kind == .tree {
                        DecorPainter.drawTree(c, still, pal)
                    } else {
                        DecorPainter.drawSnowman(c, still, pal)
                    }
                }
                L.body.bounds = CGRect(origin: .zero, size: b.size)
                L.body.anchorPoint = CGPoint(x: -b.minX / b.width, y: b.maxY / b.height)
                // Зерно кома — отдельный слой, крутится при катании.
                if d.isBall {
                    let r = d.tiers[0]
                    L.grain.contents = WinterBitmap.make(width: 2 * r, height: 2 * r, scale: sc) { c in
                        DecorPainter.snowBall(c, r, r, r, seed: d.seed + 1, pal, shading: false)
                    }
                    L.grain.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
                    L.grain.position = CGPoint(x: -b.minX, y: b.maxY - still.tierCenters[0])
                    L.grain.isHidden = false
                } else {
                    L.grain.isHidden = true
                    L.grain.contents = nil
                }
                for g in L.glows { g.layer.removeFromSuperlayer() }
                L.glows = []
                L.star.isHidden = d.kind != .tree
                if d.kind == .tree {
                    let k = DecorPainter.treeUnit(d)
                    for p in DecorPainter.treeLightPoints(scale: k) {
                        let g = CALayer()
                        g.actions = Self.noActions
                        g.contents = sprites.glow(p.color)
                        let rr = (pal.dark ? 10.0 : 7.0) * k
                        g.bounds = CGRect(x: 0, y: 0, width: 2 * rr, height: 2 * rr)
                        g.position = CGPoint(x: -b.minX + p.x, y: b.maxY - p.y)
                        if pal.dark { g.compositingFilter = "screenBlendMode" }
                        L.body.insertSublayer(g, below: L.star)
                        L.glows.append((g, p.i))
                    }
                    let s = DecorPainter.treeStar(scale: k)
                    L.star.contents = sprites.glow(0xFFD66B)
                    L.star.bounds = CGRect(x: 0, y: 0, width: 32 * k, height: 32 * k)
                    L.star.position = CGPoint(x: -b.minX + Double(s.x), y: b.maxY - Double(s.y))
                    if pal.dark { L.star.compositingFilter = "screenBlendMode" }
                }
            }
            L.body.isHidden = d.hidden
            L.body.position = CGPoint(x: d.x, y: H - d.y)
            if d.isBall { L.grain.setAffineTransform(CGAffineTransform(rotationAngle: -d.roll)) }
            var melt = 0.0
            if let m = d.melt { melt = WinterMath.ease(WinterMath.clamp((time - m) / WinterConstants.decorMeltSeconds, 0, 1)) }
            L.body.opacity = Float(1 - melt)
            L.body.setAffineTransform(melt > 0 ? CGAffineTransform(scaleX: 1 + 0.15 * melt, y: 1 - 0.85 * melt) : .identity)
            if d.kind == .tree {
                for g in L.glows {
                    let b = calm ? 0.85 : 0.55 + 0.45 * (0.5 + 0.5 * sin(time * 2.1 + Double(g.i) * 1.9))
                    g.layer.opacity = Float((palette.dark ? 0.95 : 0.6) * b)
                    g.layer.setAffineTransform(CGAffineTransform(scaleX: 0.75 + 0.35 * b, y: 0.75 + 0.35 * b))
                }
                L.star.opacity = Float((palette.dark ? 1 : 0.7) * (calm ? 1 : 0.8 + 0.2 * sin(time * 2.6)))
            }
        }
        for (id, l) in decorLayers where !used.contains(id) {
            l.body.removeFromSuperlayer()
            decorLayers[id] = nil
        }
    }

    // MARK: Гости

    /// Сколько кадров гостей нарисовано (тесты и замер).
    package private(set) var guestRedraws = 0

    /// Гость — один слой; кадр рисуется не чаще 30 раз в секунду (мех — готовые спрайты, сверху поворот и масштаб).
    private func renderGuests(scene: WinterScene, time: Double, gust: Double, calm: Bool) {
        let H = Double(size.height)
        var used = Set<Int>()
        for g in scene.guests.items {
            used.insert(g.id)
            let l = guestLayers[g.id] ?? {
                let l = CALayer()
                l.actions = Self.noActions
                guestLayer.addSublayer(l)
                guestLayers[g.id] = l
                return l
            }()
            l.isHidden = g.hidden
            guard !g.hidden else { continue }
            let box = GuestPainter.frameBox(g.species), k = g.unit
            if time - (guestDrawn[g.id] ?? -1) >= 1.0 / 30 || l.contents == nil {
                guestDrawn[g.id] = time
                guestRedraws += 1
                let pal = palette
                let flip = g.species != .penguin && g.pose.dir < 0
                l.contents = WinterBitmap.make(width: box.width * k, height: box.height * k, scale: scale) { c in
                    c.translateBy(x: -box.minX * k, y: -box.minY * k)
                    c.scaleBy(x: flip ? -k : k, y: k)
                    GuestPainter.draw(c, g, time: time, pal: pal, gust: gust, calm: calm)
                }
                l.bounds = CGRect(x: 0, y: 0, width: box.width * k, height: box.height * k)
                l.anchorPoint = CGPoint(x: -box.minX / box.width, y: box.maxY / box.height)
            }
            l.position = CGPoint(x: g.pose.x, y: H - g.pose.y)
        }
        for (id, l) in guestLayers where !used.contains(id) {
            l.removeFromSuperlayer()
            guestLayers[id] = nil
            guestDrawn[id] = nil
        }
    }

    // MARK: Сияющие звери

    /// Снимок для проверок: `render(in:)` не применяет `compositingFilter`, поэтому свет зверя на тёмной теме
    /// дорисовывается поверх тем же сложением, что даёт `plusL` на экране. Контекст — как у `root.render(in:)`.
    package func renderSnapshot(in ctx: CGContext, scene: WinterScene, time: Double, calm: Bool) {
        let overlay = palette.dark && !scene.glow.isEmpty
        glowLayer.isHidden = overlay
        root.render(in: ctx)
        glowLayer.isHidden = false
        guard overlay else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: root.bounds.height); ctx.scaleBy(x: 1, y: -1)
        GlowPainter.draw(ctx, scene.glow, time: time, dark: true, brightness: glowBrightness, light: glowLight, quiet: calm)
        ctx.restoreGState()
    }

    /// Зверь, его искры, следы и отсвет — слои Core Animation: части из света готовы заранее,
    /// в кадре у слоёв меняются только преобразование и прозорость, картинку собирает GPU (без растра на процессоре).
    private func renderGlow(scene: WinterScene, time: Double, calm: Bool) {
        let rec = GlowRecorder()
        if !scene.glow.isEmpty {
            GlowPainter.draw(rec, scene.glow, time: time, dark: palette.dark, brightness: glowBrightness, light: glowLight, quiet: calm)
        }
        var n = 0
        for item in rec.items {
            let l: CAShapeLayer
            if n < glowPool.count { l = glowPool[n] } else {
                l = CAShapeLayer()
                l.actions = Self.noActions
                l.anchorPoint = .zero
                l.position = .zero
                l.lineCap = .round
                l.lineJoin = .round
                l.fillColor = nil
                l.contentsScale = scale
                glowLayer.addSublayer(l)
                glowPool.append(l)
            }
            n += 1
            l.isHidden = false
            // На тёмной теме свет складывается (plusL — как plusLighter в макете), на светлой — обычное наложение.
            let blend: String? = palette.dark ? "plusL" : nil
            if (l.compositingFilter as? String) != blend { l.compositingFilter = blend }
            switch item {
            case let .image(img, r, t, alpha):
                l.path = nil
                if l.contents.map({ ($0 as AnyObject) !== img }) ?? true { l.contents = img }
                l.bounds = CGRect(origin: .zero, size: r.size)
                l.setAffineTransform(CGAffineTransform(translationX: r.minX, y: r.minY).concatenating(t))
                l.opacity = Float(alpha)
            case let .stroke(path, width, color):
                l.contents = nil
                l.bounds = .zero
                l.setAffineTransform(.identity)
                l.path = path
                l.lineWidth = width
                l.strokeColor = color
                l.opacity = 1
            }
        }
        for k in n..<glowPool.count where !glowPool[k].isHidden {
            glowPool[k].isHidden = true
            glowPool[k].contents = nil
            glowPool[k].path = nil
        }
        glowLayersInUse = n
    }

    /// След кома: полоса примятого снега по верху земли или Дока.
    private func renderTrail(scene: WinterScene) {
        let trail = scene.decor.trail
        let H = Double(size.height)
        let key = "\(scene.decor.trailVersion):\(Int((scene.ground?.fill ?? 0) * 200)):\(Int((scene.dock?.fill ?? 0) * 200)):\(palette.dark)"
        guard key != trailKey else { return }
        trailKey = key
        trailLayer.fillColor = palette.shadow(0.13)
        trailLayer.strokeColor = nil
        guard !trail.isEmpty else { trailLayer.path = nil; return }
        let path = CGMutablePath()
        var run: [DecorTrailPoint] = []
        func flush() {
            defer { run.removeAll() }
            guard run.count >= 2 else { return }
            let pts = run.sorted { $0.x < $1.x }
            func top(_ p: DecorTrailPoint) -> Double {
                (p.onDock ? scene.dock?.top(atX: p.x) : scene.ground?.top(atX: p.x)) ?? H
            }
            path.move(to: CGPoint(x: pts[0].x, y: H - (top(pts[0]) + 0.6)))
            for p in pts.dropFirst() { path.addLine(to: CGPoint(x: p.x, y: H - (top(p) + 0.6))) }
            for p in pts.reversed() { path.addLine(to: CGPoint(x: p.x, y: H - (top(p) + 1 + p.width * 0.75))) }
            path.closeSubpath()
        }
        for p in trail {
            if let last = run.last, abs(last.x - p.x) > 8 || last.onDock != p.onDock { flush() }
            run.append(p)
        }
        flush()
        trailLayer.path = path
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
