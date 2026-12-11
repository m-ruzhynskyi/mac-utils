import CoreGraphics
import Foundation

// Этап 5: сияющие звери — олень, лиса, сова из света (перенос `deerAt` / `foxAt` / `owlAt`, искр и следов из макета v6).
// Здесь только поведение: где зверь, что делает, искры и следы-искры. Рисует `GlowPainter`.

/// Кто приходит. Порядок — как в меню.
package enum GlowKind: String, Codable, CaseIterable, Sendable {
    case deer, fox, owl
    package var title: String {
        switch self {
        case .deer: return L("Олень")
        case .fox: return L("Лиса")
        case .owl: return L("Сова")
        }
    }

    /// Масштаб зверя (единица макета → pt): размер в сцене макета × `decorScale`.
    package var scale: Double {
        switch self {
        case .deer: return 1.15 * WinterConstants.decorScale
        case .fox: return 1.5 * WinterConstants.decorScale
        case .owl: return 1.45 * WinterConstants.decorScale
        }
    }

    /// Сколько длится выход (с, по макету).
    package var duration: Double {
        switch self {
        case .deer: return 16.6
        case .fox: return 12.6
        case .owl: return 13
        }
    }
}

/// Поза в момент `u` выхода (поля как у `st` в макете).
package struct GlowPose: Equatable, Sendable {
    package enum Mode: String, Sendable { case stand, walk, trot, fly, perch, gone }
    package var mode: Mode = .stand
    package var x = 0.0, y = 0.0
    /// Непрозрачность: появление и таяние.
    package var a = 0.0
    /// Фаза шага в долях цикла (по пройденному пути).
    package var g = 0.0
    package var neck = 0.0, ear = 0.0, look = 0.0
    package var flap = 0.0, land = 0.0, turn = 0.0
    package var blink = false
    package var dir = 1.0
    package var u = 0.0
}

/// Один выход зверя.
package struct GlowBeast: Equatable, Sendable {
    package let kind: GlowKind
    package let start: Double
    /// Земля: появился в x0, встал в x1, ушёл к x2 (у лисы — xa, xm, xb).
    package var x0 = 0.0, x1 = 0.0, x2 = 0.0
    /// Сова: откуда, через какую точку, куда садится и куда улетает.
    package var from = CGPoint.zero, via = CGPoint.zero, to = CGPoint.zero
    package var perch: DecorAnchor = .ground
    package var perchOffset = 0.0
    package var perchPoint = CGPoint.zero
    package var pose = GlowPose()
    /// Верх сугроба под зверем (для зверей на земле).
    package var groundY = 0.0
    package var started = false

    package var s: Double { kind.scale }

    /// Середина тела (оттуда вспышка искр и отсвет).
    package var center: CGPoint {
        switch kind {
        case .owl: return CGPoint(x: pose.x, y: pose.y - (pose.mode == .perch ? 14 * s : 4))
        case .deer: return CGPoint(x: pose.x, y: groundY - 24 * s)
        case .fox: return CGPoint(x: pose.x, y: groundY - 15 * s)
        }
    }

    /// Поза в момент `u` (перенос функций макета; `quiet` — неподвижный кадр).
    package func poseAt(_ u: Double, quiet: Bool = false) -> GlowPose {
        switch kind {
        case .deer: var p = deerAt(u, quiet); p.dir = x1 >= x0 ? 1 : -1; return p
        case .fox: var p = foxAt(u, quiet); p.dir = x1 >= x0 ? 1 : -1; return p
        case .owl: return owlAt(u, quiet)
        }
    }

    private func deerAt(_ u: Double, _ quiet: Bool) -> GlowPose {
        var p = GlowPose(u: u)
        if quiet { p.mode = .stand; p.x = x1; p.a = 1; p.u = 8; return p }
        let S = 17 * s
        func gait(_ x: Double) -> Double { abs(x - x0) / S }
        if u < 1.3 { p.x = x0; p.a = WinterMath.ease(u / 1.3); p.neck = -0.1; return p }
        if u < 6.3 { p.mode = .walk; p.x = WinterMath.lerp(x0, x1, (u - 1.3) / 5); p.a = 1; p.g = gait(p.x); return p }
        if u < 12.6 {
            let k = u - 6.3, e = WinterMath.ease
            p.neck = k < 0.6 ? -0.2 * e(k / 0.6) : k < 2.4 ? -0.2 : k < 3.4 ? WinterMath.lerp(-0.2, 1.5, e((k - 2.4) / 1))
                : k < 4.8 ? 1.5 + sin((k - 3.4) * 9) * 0.04 : k < 5.8 ? WinterMath.lerp(1.5, 0, e((k - 4.8) / 1)) : 0
            p.ear = k > 0.5 && k < 1.5 ? sin((k - 0.5) * 2 * .pi * 2) : 0
            p.x = x1; p.a = 1
            return p
        }
        if u < 16.6 {
            let v = (u - 12.6) / 4
            p.mode = .walk; p.x = WinterMath.lerp(x1, x2, v); p.a = v > 0.7 ? 1 - (v - 0.7) / 0.3 : 1; p.g = gait(p.x) + 0.31
            return p
        }
        p.mode = .gone
        return p
    }

    private func foxAt(_ u: Double, _ quiet: Bool) -> GlowPose {
        var p = GlowPose(u: u)
        if quiet { p.x = x1; p.a = 1; p.u = 6; return p }
        let S = 14 * s
        func gait(_ x: Double) -> Double { abs(x - x0) / S }
        if u < 0.8 { p.x = x0; p.a = u / 0.8; return p }
        if u < 5 { p.mode = .trot; p.x = WinterMath.lerp(x0, x1, (u - 0.8) / 4.2); p.a = 1; p.g = gait(p.x); return p }
        if u < 8.6 {
            let k = u - 5, e = WinterMath.ease
            p.x = x1; p.a = 1
            p.look = k < 0.6 ? e(k / 0.6) : k < 2.4 ? 1 : k < 3 ? 1 - e((k - 2.4) / 0.6) : 0
            return p
        }
        if u < 12.6 {
            let v = (u - 8.6) / 4
            p.mode = .trot; p.x = WinterMath.lerp(x1, x2, v); p.a = v > 0.8 ? 1 - (v - 0.8) / 0.2 : 1; p.g = gait(p.x) + 0.37
            return p
        }
        p.mode = .gone
        return p
    }

    private func owlAt(_ u0: Double, _ quiet: Bool) -> GlowPose {
        let u = quiet ? 7 : u0
        var p = GlowPose(u: u)
        let P0 = from, P1 = perchPoint, P2 = to
        let dirIn: Double = P1.x >= P0.x ? 1 : -1, dirOut: Double = P2.x >= P1.x ? 1 : -1
        if u < 0.8 { p.mode = .fly; p.x = P0.x; p.y = P0.y; p.a = u / 0.8; p.flap = sin(u * 9); p.dir = dirIn; return p }
        if u < 5 {
            let v = (u - 0.8) / 4.2, e = WinterMath.ease(v)
            let bx = (1 - e) * (1 - e) * P0.x + 2 * (1 - e) * e * via.x + e * e * P1.x
            let by = (1 - e) * (1 - e) * P0.y + 2 * (1 - e) * e * via.y + e * e * P1.y
            let k = (v * 2.6).truncatingRemainder(dividingBy: 1)
            p.mode = .fly; p.x = bx; p.y = by + sin(v * 2 * .pi * 2) * 3; p.a = 1
            p.flap = k < 0.55 ? cos(k / 0.55 * 2 * .pi * 2) : 0.55 + 0.1 * sin(u * 3)
            p.dir = dirIn
            return p
        }
        if u < 10.4 {
            let k = u - 5, e = WinterMath.ease
            p.mode = .perch; p.x = P1.x; p.y = P1.y; p.a = 1; p.dir = dirIn
            p.land = k < 0.5 ? 1 - k / 0.5 : 0
            p.turn = k < 1.2 ? 0 : k < 2 ? -sin((k - 1.2) / 0.8 * .pi / 2) : k < 3.2 ? -1 : k < 4 ? -1 + 2 * e((k - 3.2) / 0.8)
                : k < 4.8 ? 1 : 1 - e(WinterMath.clamp((k - 4.8) / 0.6, 0, 1))
            p.blink = (k * 1.3).truncatingRemainder(dividingBy: 2.6) < 0.13
            return p
        }
        if u < 13 {
            let v = (u - 10.4) / 2.6, e = v * v
            p.mode = .fly; p.x = WinterMath.lerp(P1.x, P2.x, e); p.y = WinterMath.lerp(P1.y, P2.y, e) - sin(v * .pi) * 14
            p.a = v > 0.72 ? 1 - (v - 0.72) / 0.28 : 1; p.flap = cos(u * 8.5); p.dir = dirOut
            return p
        }
        p.mode = .gone
        return p
    }

    /// Ближние стопы, что сейчас встают на снег (для следов-искр), в координатах экрана.
    package var feetDown: [Double] {
        let st = pose
        switch kind {
        case .owl: return []
        case .deer:
            guard st.mode == .walk else { return [] }
            return [(-14.0, 0.0, false), (13.4, 0.25, true)].compactMap { h, ph, front in
                let f = glowGaitFoot(st.g, ph, duty: 0.62, amp: 8.4, lift: front ? 3.6 : 3)
                guard f.down, f.v < 0.08 else { return nil }
                return st.x + (h + (front ? 0.4 : -0.8) + f.dx) * s * st.dir
            }
        case .fox:
            guard st.mode == .trot else { return [] }
            return [(-11.4, 0.5, false), (12.6, 0.0, true)].compactMap { h, ph, front in
                let f = glowGaitFoot(st.g, ph, duty: 0.5, amp: 6.6, lift: front ? 3 : 2.6)
                guard f.down, f.v < 0.1 else { return nil }
                return st.x + (h + (front ? 0.6 : -0.4) + f.dx) * s * st.dir
            }
        }
    }

    /// Сколько искр в секунду срывается с края (сумма по частям в макете; на ходу — вдвое).
    package var emitRate: Double {
        let moving = pose.mode == .walk || pose.mode == .trot || pose.mode == .fly
        let base: Double
        switch (kind, moving) {
        case (.deer, true): base = 20.5
        case (.deer, false): base = 9
        case (.fox, true): base = 36
        case (.fox, false): base = 10
        case (.owl, true): base = 15
        case (.owl, false): base = 8.5
        }
        return base * (moving ? 2 : 1)
    }

    /// Где по телу срываются искры: полуоси эллипса вокруг середины.
    package var bodyRadii: CGSize {
        switch kind {
        case .deer: return CGSize(width: 22 * s, height: 16 * s)
        case .fox: return CGSize(width: 22 * s, height: 9 * s)
        case .owl: return pose.mode == .fly ? CGSize(width: 26 * s, height: 12 * s) : CGSize(width: 10 * s, height: 14 * s)
        }
    }
}

/// Искра (перенос `sparkBurst` / `stepSparks`).
package struct GlowSpark: Equatable, Sendable {
    package var x, y, vx, vy, life, l0, r: Double
}

/// След-искра на сугробе.
package struct GlowPrint: Equatable, Sendable {
    package var x, y, t0: Double
}

package struct GlowField: Sendable {
    package fileprivate(set) var beast: GlowBeast?
    package fileprivate(set) var sparks: [GlowSpark] = []
    package fileprivate(set) var prints: [GlowPrint] = []
    fileprivate var rng: WinterRandom
    package init(seed: Int) { rng = WinterRandom(seed: Double(seed * 821 + 13)) }
    package var isEmpty: Bool { beast == nil && sparks.isEmpty && prints.isEmpty }
}

extension WinterScene {
    // MARK: Вызов

    /// Позвать зверя на этот экран. Не больше одного зверя на экран: занято — false.
    @discardableResult
    package mutating func summonGlow(_ kind: GlowKind, time: Double) -> Bool {
        guard glow.beast == nil else { return false }
        var b = GlowBeast(kind: kind, start: time)
        let W = Double(size.width), s = kind.scale
        switch kind {
        case .deer, .fox:
            // Идёт по земле в стороне от Дока — там, где свободнее.
            var regions = [Span(40, W - 40)]
            if let d = dock { regions = [Span(40, d.left - 30), Span(d.right + 30, W - 40)] }
            // Тело выступает от опорной точки: у лисы хвост на 44 ед. назад и нос на 31 вперёд, у оленя — 26 в обе стороны.
            // Полоса сужается на этот вылет, чтобы ни хвост, ни морда не заходили на Док.
            let pad = (kind == .deer ? 26.0 : 44.0) * s
            let widest = regions.max { $0.width < $1.width } ?? Span(40, W - 40)
            let r = widest.width > 2 * pad + 20 ? Span(widest.a + pad, widest.b - pad) : widest
            let (first, second) = kind == .deer ? (126.0, 104.0) : (110.0, 185.0)
            let need = (first + second) * s
            let k = min(1, max(0.3, r.width / need))
            let leftToRight = r.width >= need ? glow.rng.next() < 0.5 : r.a > W / 2
            let dir: Double = leftToRight ? 1 : -1
            let x0 = leftToRight ? r.a + 10 : r.b - 10
            b.x0 = x0
            b.x1 = x0 + dir * first * s * k
            b.x2 = b.x1 + dir * second * s * k
            b.pose.x = x0
            b.groundY = (ground?.top(atX: x0) ?? Double(size.height)) + 0.6
        case .owl:
            // Садится на кромку окна (не на кнопки заголовка), Док или сугроб; прилетает из-за ближнего края.
            let all = perchCandidates()
            let windows = all.filter { if case .window = $0.anchor { return true } else { return false } }
            let pool = windows.isEmpty ? all : windows
            guard !pool.isEmpty else { return false }
            let c = pool[min(pool.count - 1, Int(glow.rng.next() * Double(pool.count)))]
            let top = surfaceTop(c.anchor, x: c.x) ?? Double(size.height)
            b.perch = c.anchor
            b.perchOffset = c.x - (surfaceSpan(c.anchor)?.a ?? 0)
            b.perchPoint = CGPoint(x: c.x, y: top + 0.5)
            let fromLeft = c.x < W / 2
            let edgeIn = fromLeft ? -20.0 : W + 20, edgeOut = fromLeft ? W + 40 : -40.0
            let hy = max(30, top - 140)
            b.from = CGPoint(x: edgeIn, y: hy)
            b.via = CGPoint(x: (edgeIn + c.x) / 2, y: max(24, hy - 20))
            b.to = CGPoint(x: edgeOut, y: max(24, top - 220))
            b.pose.x = edgeIn
            b.pose.y = hy
        }
        b.pose = b.poseAt(0)
        glow.beast = b
        return true
    }

    /// Зверь тает сразу (выключили, «Убрать декорации»): вспышка искр на месте.
    package mutating func dismissGlow() {
        guard let b = glow.beast else { return }
        if b.pose.mode != .gone { burst(at: b.center, n: 30, spread: 20) }
        glow.beast = nil
    }

    private mutating func burst(at p: CGPoint, n: Int, spread: Double) {
        for _ in 0..<n {
            let a = glow.rng.next() * 2 * .pi, v = 8 + glow.rng.next() * 26
            glow.sparks.append(GlowSpark(x: p.x + (glow.rng.next() - 0.5) * spread, y: p.y + (glow.rng.next() - 0.5) * spread,
                                         vx: cos(a) * v, vy: sin(a) * v - 8, life: 0.9 + glow.rng.next() * 1.2, l0: 2, r: 0.6 + glow.rng.next() * 1.3))
        }
    }

    // MARK: Кадр

    package mutating func stepGlow(dt: Double, time: Double, calm: Bool) {
        if var b = glow.beast {
            let u = time - b.start
            b.pose = b.poseAt(u)
            if b.pose.mode == .gone {
                glow.beast = nil
            } else {
                if b.kind == .owl {
                    // Окно могло сдвинуться: насест едет с кромкой.
                    if let span = surfaceSpan(b.perch), let top = surfaceTop(b.perch, x: span.a + b.perchOffset) {
                        b.perchPoint = CGPoint(x: span.a + b.perchOffset, y: top + 0.5)
                        b.pose = b.poseAt(u)
                    }
                } else {
                    b.groundY = (ground?.top(atX: b.pose.x) ?? Double(size.height)) + 0.6
                }
                let c = b.center
                if !b.started {
                    b.started = true
                    if !calm { burst(at: c, n: WinterConstants.glowBurst, spread: b.kind == .deer ? 26 : 16) }
                }
                if !calm {
                    // С края срываются искры; на ходу их сносит назад.
                    let moving = b.pose.mode == .walk || b.pose.mode == .trot || b.pose.mode == .fly
                    let dir = moving ? b.pose.dir : 0
                    let want = b.emitRate * dt * b.pose.a
                    var n = Int(want)
                    if glow.rng.next() < want - Double(n) { n += 1 }
                    let R = b.bodyRadii
                    for _ in 0..<n {
                        let ang = glow.rng.next() * 2 * .pi, rr = 0.75 + 0.25 * glow.rng.next()
                        glow.sparks.append(GlowSpark(x: c.x + cos(ang) * R.width * rr, y: c.y + sin(ang) * R.height * rr,
                                                     vx: (glow.rng.next() - 0.5) * 5 - dir * (3 + glow.rng.next() * 5), vy: -2 - glow.rng.next() * 5,
                                                     life: 1 + glow.rng.next() * 1.6, l0: 2.6, r: 0.45 + glow.rng.next() * 0.75))
                    }
                    // Тает — рассыпается искрами.
                    if b.pose.a < 1, u > 1 { burst(at: c, n: Int((120 * dt).rounded(.up)), spread: b.kind == .deer ? 30 : 18) }
                    for fx in b.feetDown {
                        if let last = glow.prints.last, abs(last.x - fx) <= 3 { continue }
                        glow.prints.append(GlowPrint(x: fx, y: (ground?.top(atX: fx) ?? Double(size.height)) + 0.4, t0: time))
                    }
                }
                glow.beast = b
            }
        }
        if !glow.sparks.isEmpty {
            glow.sparks = glow.sparks.compactMap { p in
                var p = p
                p.vx *= 1 - dt * 1.2
                p.vy = p.vy * (1 - dt * 1.2) - 4 * dt
                p.x += p.vx * dt
                p.y += p.vy * dt
                p.life -= dt
                return p.life > 0 ? p : nil
            }
            if glow.sparks.count > WinterConstants.glowMaxSparks { glow.sparks.removeFirst(glow.sparks.count - WinterConstants.glowMaxSparks) }
        }
        glow.prints.removeAll { time - $0.t0 > WinterConstants.glowPrintSeconds }
        if glow.prints.count > WinterConstants.glowMaxPrints { glow.prints.removeFirst(glow.prints.count - WinterConstants.glowMaxPrints) }
    }
}
