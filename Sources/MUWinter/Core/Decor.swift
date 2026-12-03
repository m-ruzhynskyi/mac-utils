import Foundation
import CoreGraphics

/// На чём стоит декорация: земля, Док или кромка окна (едет вместе с окном).
package enum DecorAnchor: Equatable, Hashable, Sendable {
    case ground, dock, window(Int)
}

package enum DecorKind: String, Codable, Sendable {
    case snowman, tree
}

/// Шапка снеговика (из зерна).
package enum SnowmanHat: Int, CaseIterable, Sendable { case bucket, beanie, none }
/// Цвет шарфа (из зерна).
package enum SnowmanScarf: Int, CaseIterable, Sendable { case red, blue, green }

/// Снеговик (ком — снеговик из одного яруса) или ёлка. Координаты экранные (y вниз), `y` — точка опоры (низ).
package struct WinterDecor: Equatable, Sendable {
    package let id: Int
    package let kind: DecorKind
    /// Радиусы ярусов снизу вверх, pt. Один ярус — ком.
    package var tiers: [Double]
    /// Масштаб ёлки.
    package var scale: Double
    package var x: Double
    package var y: Double
    /// nil — в руке или падает.
    package var anchor: DecorAnchor?
    /// x минус левый край опоры: окно уехало — декорация едет следом.
    package var offset: Double
    package var vy: Double
    /// Угол поворота кома при катании, рад.
    package var roll: Double
    package let seed: Int
    /// Опора не видна в этой точке (кромку закрыло другое окно): не рисуется и мышь не ловит.
    package var hidden: Bool
    package var dragging: Bool
    /// «Убрать декорации» / двойной клик: момент, когда начала таять.
    package var melt: Double?

    package init(id: Int, kind: DecorKind, tiers: [Double] = [], scale: Double = 1, x: Double, y: Double, anchor: DecorAnchor?, offset: Double, seed: Int) {
        self.id = id; self.kind = kind; self.tiers = tiers; self.scale = scale; self.x = x; self.y = y
        self.anchor = anchor; self.offset = offset; vy = 0; roll = 0; self.seed = seed; hidden = false; dragging = false; melt = nil
    }

    package var isBall: Bool { kind == .snowman && tiers.count == 1 }
    package var hat: SnowmanHat { SnowmanHat(rawValue: seed % 3)! }
    package var scarf: SnowmanScarf { SnowmanScarf(rawValue: (seed / 3) % 3)! }

    /// Центры ярусов относительно точки опоры (y вниз, значения отрицательные). Нижний чуть утоплен в снег,
    /// каждый следующий заходит в нижний на `tierOverlap` своего радиуса (как в макете).
    package var tierCenters: [Double] {
        var out: [Double] = []
        for (i, r) in tiers.enumerated() {
            if i == 0 { out.append(-r * (1 - WinterConstants.ballSink)) } else {
                out.append(out[i - 1] - tiers[i - 1] - r + WinterConstants.tierOverlap * r)
            }
        }
        return out
    }

    /// Рамка для мыши (экранные координаты): тело без веток и хвостов шарфа.
    package var hitRect: CGRect {
        switch kind {
        case .snowman:
            guard let r0 = tiers.first, let top = tierCenters.last, let rt = tiers.last else { return .zero }
            let hatH = tiers.count >= 2 && hat != .none ? rt * 0.9 : 0
            let topY = y + top - rt - hatH
            return CGRect(x: x - r0, y: topY, width: 2 * r0, height: y - topY + 2)
        case .tree:
            let w = WinterConstants.treeHalfWidth * scale, h = WinterConstants.treeHeight * scale
            return CGRect(x: x - w, y: y - h, width: 2 * w, height: h + 2)
        }
    }
}

/// След, который оставляет катящийся ком (примятый снег на земле или Доке).
package struct DecorTrailPoint: Equatable, Sendable {
    package var x: Double
    package var width: Double
    package var onDock: Bool
    package var t0: Double
}

/// Все декорации экрана и что с ними делает мышь. Логика без AppKit — её проходят тесты и векторы.
package struct DecorField: Sendable {
    package fileprivate(set) var items: [WinterDecor] = []
    package fileprivate(set) var trail: [DecorTrailPoint] = []
    /// Меняется при изменении следа (ключ перерисовки).
    package fileprivate(set) var trailVersion = 0
    fileprivate var nextID = 1
    fileprivate var rng: WinterRandom
    fileprivate var grab: (id: Int, dx: Double, dy: Double)?

    package init(seed: Int) { rng = WinterRandom(seed: Double(seed * 977 + 13)) }

    package var snowmanCount: Int { items.filter { $0.kind == .snowman && $0.melt == nil }.count }
    package var treeCount: Int { items.filter { $0.kind == .tree && $0.melt == nil }.count }
    package var draggingID: Int? { grab?.id }
    package func item(_ id: Int) -> WinterDecor? { items.first { $0.id == id } }
}

extension WinterScene {
    // MARK: Опоры

    /// Верх опоры в точке x или nil, если опоры там нет (кромка окна не видна, Дока нет).
    package func surfaceTop(_ anchor: DecorAnchor, x: Double) -> Double? {
        switch anchor {
        case .ground:
            return ground?.top(atX: x) ?? Double(size.height)
        case .dock:
            guard let d = dock, x >= d.left, x <= d.right else { return nil }
            return d.top(atX: x)
        case let .window(id):
            guard let d = windowDrifts[id], d.visible.contains(where: { x >= $0.a && x <= $0.b }) else { return nil }
            return d.top(atX: x)
        }
    }

    /// Левый край опоры (для сдвига вместе с окном) и её ширина.
    package func surfaceSpan(_ anchor: DecorAnchor) -> Span? {
        switch anchor {
        case .ground: return Span(0, Double(size.width))
        case .dock: return dock.map { Span($0.left, $0.right) }
        case let .window(id): return windowDrifts[id].map { Span($0.left, $0.right) }
        }
    }

    /// Первая опора под точкой (x, y): кромка окна, Док или земля — что выше, но не выше точки.
    package func surfaceBelow(x: Double, y: Double) -> (anchor: DecorAnchor, top: Double) {
        var best: (DecorAnchor, Double) = (.ground, surfaceTop(.ground, x: x) ?? Double(size.height))
        var candidates: [DecorAnchor] = windowDrifts.keys.sorted().map { .window($0) }
        candidates.append(.dock)
        for a in candidates {
            guard let top = surfaceTop(a, x: x), top >= y - WinterConstants.dropTolerance, top < best.1 else { continue }
            best = (a, top)
        }
        return best
    }

    // MARK: Появление

    /// ⌥-клик по сугробу или «Слепить снеговика»: ком на земле. nil — уже 10 снеговиков.
    @discardableResult
    package mutating func addBall(atX x: Double? = nil, time: Double = 0) -> Int? {
        guard decor.snowmanCount < WinterConstants.maxSnowmen else { return nil }
        let r = WinterConstants.ballStartRadius
        let px = WinterMath.clamp(x ?? freeGroundX(halfWidth: r * 3), r, Double(size.width) - r)
        let id = decor.nextID
        decor.nextID += 1
        let seed = 1 + Int(decor.rng.next() * 900)
        let top = surfaceTop(.ground, x: px) ?? Double(size.height)
        decor.items.append(WinterDecor(id: id, kind: .snowman, tiers: [r], x: px, y: top + r * WinterConstants.ballSink, anchor: .ground, offset: px, seed: seed))
        return id
    }

    /// «Добавить ёлку». nil — уже 3.
    @discardableResult
    package mutating func addTree(atX x: Double? = nil, time: Double = 0) -> Int? {
        guard decor.treeCount < WinterConstants.maxTrees else { return nil }
        let scale = 0.9 + decor.rng.next() * 0.2
        let half = WinterConstants.treeHalfWidth * scale
        let px = WinterMath.clamp(x ?? freeGroundX(halfWidth: half * 1.3), half, Double(size.width) - half)
        let id = decor.nextID
        decor.nextID += 1
        let top = surfaceTop(.ground, x: px) ?? Double(size.height)
        decor.items.append(WinterDecor(id: id, kind: .tree, scale: scale, x: px, y: top + 1, anchor: .ground, offset: px, seed: 1 + Int(decor.rng.next() * 900)))
        return id
    }

    /// Свободное место на земле: подальше от других декораций и не под Доком.
    package mutating func freeGroundX(halfWidth: Double) -> Double {
        let W = Double(size.width)
        let lo = min(W / 2, 40 + halfWidth), hi = max(W / 2, W - 40 - halfWidth)
        var best = (x: W * 0.8, score: -Double.infinity)
        for _ in 0..<16 {
            let x = lo + decor.rng.next() * (hi - lo)
            var score = decor.items.map { abs($0.x - x) - halfWidth - $0.hitRect.width / 2 }.min() ?? W
            if let d = dock, x > d.left - halfWidth, x < d.right + halfWidth { score -= W }
            if score > best.score { best = (x, score) }
        }
        return best.x
    }

    // MARK: Мышь

    /// Нажали на декорацию: берём в руку (точка — экранная, y вниз).
    package mutating func beginDrag(_ id: Int, at p: CGPoint) {
        guard let i = decor.items.firstIndex(where: { $0.id == id }), decor.items[i].melt == nil else { return }
        decor.grab = (id, Double(p.x) - decor.items[i].x, Double(p.y) - decor.items[i].y)
        decor.items[i].dragging = true
        decor.items[i].vy = 0
    }

    /// Тянут. Ком у самой опоры катится: растёт с пройденным путём и оставляет след. Поднятый выше — просто несут.
    package mutating func dragDecor(to p: CGPoint, time: Double) {
        guard let g = decor.grab, let i = decor.items.firstIndex(where: { $0.id == g.id }) else { return }
        var it = decor.items[i]
        let W = Double(size.width), H = Double(size.height)
        let half = it.hitRect.width / 2
        let nx = WinterMath.clamp(Double(p.x) - g.dx, half, W - half)
        let ny = WinterMath.clamp(Double(p.y) - g.dy, 0, H)
        if it.isBall {
            let r = it.tiers[0]
            let s = surfaceBelow(x: nx, y: ny - r)
            let base = s.top + r * WinterConstants.ballSink
            if abs(ny - base) <= r + WinterConstants.rollSnap {
                let dx = nx - it.x
                let grown = min(WinterConstants.ballMaxRadius, (r * r + WinterConstants.rollGrowth * abs(dx)).squareRoot())
                it.tiers[0] = grown
                it.roll += dx / grown
                it.x = nx
                it.y = s.top + grown * WinterConstants.ballSink
                it.anchor = s.anchor
                if abs(dx) > 0.01, s.anchor == .ground || s.anchor == .dock { addTrail(x: nx, width: grown, onDock: s.anchor == .dock, time: time) }
                decor.items[i] = it
                return
            }
        }
        it.x = nx
        it.y = ny
        it.anchor = nil
        decor.items[i] = it
    }

    /// Отпустили: ком на ком — новый ярус (не больше трёх); иначе декорация падает на опору под собой.
    package mutating func endDrag(time: Double) {
        guard let g = decor.grab, let i = decor.items.firstIndex(where: { $0.id == g.id }) else { decor.grab = nil; return }
        decor.grab = nil
        decor.items[i].dragging = false
        let it = decor.items[i]
        if it.isBall, let t = stackTarget(for: it) {
            let rTop = decor.items[t].tiers.last!
            decor.items[t].tiers.append(min(it.tiers[0], rTop * WinterConstants.tierShrink))
            decor.items.remove(at: i)
            return
        }
        if let a = it.anchor, let span = surfaceSpan(a) {
            decor.items[i].offset = it.x - span.a
        } else {
            decor.items[i].anchor = nil
            decor.items[i].vy = 0
        }
    }

    /// Снеговик, на которого можно поставить ком: ком над его верхним ярусом и не шире его.
    func stackTarget(for ball: WinterDecor) -> Int? {
        let r = ball.tiers[0]
        for (j, s) in decor.items.enumerated() where s.id != ball.id && s.kind == .snowman && s.melt == nil && !s.hidden
            && s.tiers.count < WinterConstants.maxTiers {
            let rTop = s.tiers.last!, cy = s.y + s.tierCenters.last!
            guard abs(ball.x - s.x) < rTop * 0.9 + r * 0.3 else { continue }
            // Низ кома — у макушки верхнего яруса (с запасом сверху, чтобы попадать было легко).
            let topOfTier = cy - rTop
            if ball.y >= topOfTier - r - WinterConstants.stackReach, ball.y <= cy + rTop * 0.5 { return j }
        }
        return nil
    }

    /// Двойной клик: снеговик рассыпается, ёлка тает.
    package mutating func destroyDecor(_ id: Int, time: Double) {
        guard let i = decor.items.firstIndex(where: { $0.id == id }) else { return }
        let it = decor.items[i]
        shed.puff(rect: it.hitRect, big: it.kind == .snowman)
        if decor.grab?.id == id { decor.grab = nil }
        if it.kind == .snowman { decor.items.remove(at: i) } else { decor.items[i].melt = time }
    }

    /// «Убрать декорации»: всё тает за `decorMeltSeconds`, сугробы расчищаются. Снегопад и гирлянда остаются.
    package mutating func removeAllDecor(time: Double) {
        for i in decor.items.indices where decor.items[i].melt == nil {
            decor.items[i].melt = time
            decor.items[i].dragging = false
        }
        decor.grab = nil
        if !decor.trail.isEmpty { decor.trail.removeAll(); decor.trailVersion += 1 }
        guestsLeave(time: time)
        dismissGlow()
        clearSnow(time: time)
    }

    private mutating func addTrail(x: Double, width: Double, onDock: Bool, time: Double) {
        if let last = decor.trail.last, abs(last.x - x) < 1.5, last.onDock == onDock { return }
        decor.trail.append(DecorTrailPoint(x: x, width: width * 0.5, onDock: onDock, t0: time))
        if decor.trail.count > WinterConstants.maxTrailPoints { decor.trail.removeFirst(decor.trail.count - WinterConstants.maxTrailPoints) }
        decor.trailVersion += 1
    }

    // MARK: Время

    /// Декорации следуют за опорой, падают, если её не стало, тают; след гаснет.
    package mutating func stepDecor(dt: Double, time: Double) {
        let H = Double(size.height)
        var removed: [Int] = []
        for i in decor.items.indices {
            var it = decor.items[i]
            if let m = it.melt, time - m >= WinterConstants.decorMeltSeconds { removed.append(it.id); continue }
            if it.dragging { continue }
            let sink = it.kind == .snowman ? (it.tiers.first ?? 0) * WinterConstants.ballSink : 1
            if let a = it.anchor {
                if let span = surfaceSpan(a) {
                    let half = it.hitRect.width / 2
                    it.offset = WinterMath.clamp(it.offset, min(half, span.width / 2), max(span.width - half, span.width / 2))
                    it.x = span.a + it.offset
                    if let top = surfaceTop(a, x: it.x) {
                        it.y = top + sink
                        it.hidden = false
                    } else {
                        it.hidden = true
                    }
                } else {
                    // Окно закрыли или Док пропал — падает на то, что ниже.
                    it.anchor = nil
                    it.hidden = false
                    it.vy = 0
                }
            }
            if it.anchor == nil, dt > 0 {
                let s = surfaceBelow(x: it.x, y: it.y - 1)
                it.vy += WinterConstants.decorGravity * dt
                it.y += it.vy * dt
                if it.y >= s.top + sink || it.y > H + 200 {
                    if it.vy > 120 { shed.puff(rect: CGRect(x: it.x - it.hitRect.width / 2, y: s.top - 4, width: it.hitRect.width, height: 6), big: false) }
                    it.y = min(s.top + sink, H)
                    it.vy = 0
                    it.anchor = s.anchor
                    it.offset = it.x - (surfaceSpan(s.anchor)?.a ?? 0)
                }
            }
            decor.items[i] = it
        }
        if !removed.isEmpty { decor.items.removeAll { removed.contains($0.id) } }
        let before = decor.trail.count
        decor.trail.removeAll { time - $0.t0 > WinterConstants.trailSeconds }
        if decor.trail.count != before { decor.trailVersion += 1 }
    }

    // MARK: Мышь — где что

    /// Рамки декораций, которые сейчас ловят мышь (экранные координаты, y вниз).
    package var decorHitRects: [(id: Int, rect: CGRect)] {
        decor.items.filter { !$0.hidden && $0.melt == nil }.map { it in
            let r = it.hitRect
            let pad = max(0, (WinterConstants.minHitSize - min(r.width, r.height)) / 2)
            return (it.id, r.insetBy(dx: -pad, dy: -pad))
        }
    }

    /// Полоса над сугробом на земле, где ⌥-клик лепит ком (экранные координаты, y вниз).
    package var altClickStrip: CGRect? {
        guard decor.snowmanCount < WinterConstants.maxSnowmen else { return nil }
        let W = Double(size.width), H = Double(size.height)
        let top = ground.map { g in stride(from: 0.0, through: W, by: 16).map { g.top(atX: $0) }.min() ?? H } ?? H
        let y = min(H - WinterConstants.altStripMin, top - 8)
        return CGRect(x: 0, y: y, width: W, height: H - y)
    }

    // MARK: Сохранение

    package var savedDecor: [WinterSavedDecor] {
        decor.items.filter { $0.melt == nil }.map { it in
            WinterSavedDecor(kind: it.kind, tiers: it.tiers, scale: it.scale, x: it.x, onDock: it.anchor == .dock, seed: it.seed)
        }
    }

    /// Восстановить декорации: со снятых окон — на землю (ТЗ 4.1).
    package mutating func restoreDecor(_ saved: [WinterSavedDecor]) {
        guard decor.items.isEmpty else { return }
        for s in saved.prefix(WinterConstants.maxSnowmen + WinterConstants.maxTrees) {
            let anchor: DecorAnchor = s.onDock && dock != nil ? .dock : .ground
            let x = WinterMath.clamp(s.x, 0, Double(size.width))
            let id = decor.nextID
            decor.nextID += 1
            let tiers = Array(s.tiers.prefix(WinterConstants.maxTiers)).map { WinterMath.clamp($0, 1, WinterConstants.ballMaxRadius) }
            if s.kind == .snowman, tiers.isEmpty { continue }
            var it = WinterDecor(id: id, kind: s.kind, tiers: tiers, scale: WinterMath.clamp(s.scale, 0.5, 2), x: x, y: 0, anchor: anchor,
                                 offset: x - (surfaceSpan(anchor)?.a ?? 0), seed: s.seed)
            let sink = s.kind == .snowman ? tiers[0] * WinterConstants.ballSink : 1
            it.y = (surfaceTop(anchor, x: x) ?? Double(size.height)) + sink
            decor.items.append(it)
        }
    }
}

/// Декорация на диске.
package struct WinterSavedDecor: Codable, Equatable, Sendable {
    package var kind: DecorKind
    package var tiers: [Double]
    package var scale: Double
    package var x: Double
    package var onDock: Bool
    package var seed: Int
    package init(kind: DecorKind, tiers: [Double], scale: Double, x: Double, onDock: Bool, seed: Int) {
        self.kind = kind; self.tiers = tiers; self.scale = scale; self.x = x; self.onDock = onDock; self.seed = seed
    }
}

extension ShedField {
    /// Снеговик рассыпался или декорация упала: комья и пыль из рамки.
    package mutating func puff(rect: CGRect, big: Bool) {
        guard rect.width > 0, rect.height > 0 else { return }
        let n = big ? Int(min(40, rect.width * rect.height / 60)) : 10
        for _ in 0..<max(6, n) {
            let x = Double(rect.minX) + next() * Double(rect.width), y = Double(rect.minY) + next() * Double(rect.height)
            if big, next() < 0.45 {
                append(ShedParticle(kind: .clump, x: x, y: y, vx: (next() - 0.5) * 90, vy: -next() * 120, radius: 1.5 + next() * 3.5,
                                    stretch: 1 + next() * 0.6, rotation: next() * 2 * .pi, spin: (next() - 0.5) * 8, life: 4, life0: 4,
                                    seed: 1 + Int(next() * 90)))
            }
            append(ShedParticle(kind: .powder, x: x, y: y, vx: (next() - 0.5) * 70, vy: -next() * 50, radius: 0.6 + next() * 1.4,
                                stretch: 1, rotation: 0, spin: 0, life: 0.8 + next() * 1.2, life0: 2, seed: 0))
        }
    }
}
