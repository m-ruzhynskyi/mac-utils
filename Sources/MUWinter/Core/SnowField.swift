import Foundation

/// Снежинка. Слой 0 — дальний (мелкий, размытый), 1 — средний, 2 — ближний (крупный: хлопья и кристаллы).
package struct Flake: Equatable, Sendable {
    package var x: Double
    package var y: Double
    package var layer: Int
    package var radius: Double
    package var fallSpeed: Double
    package var alpha: Double
    package var swayAmp: Double
    package var swayFreq: Double
    package var phase: Double
    package var windFactor: Double
    package var crystal: Bool
    package var rotation: Double
    package var spin: Double

    /// Где снежинка видна с учётом покачивания.
    package func drawX(time: Double, sway: Double) -> Double { x + swayAmp * sway * sin(time * swayFreq + phase) }
}

/// Ветер в момент времени: скорость по x (pt/с) и сила порыва 0…1 (для гирлянды и вращения кристаллов).
package struct WinterWindState: Equatable, Sendable {
    package var speed: Double
    package var gust: Double

    package static func at(time t: Double, settings: WinterSettings, calm: Bool) -> WinterWindState {
        if calm { return WinterWindState(speed: WinterConstants.calmWind * (settings.wind == .left ? -1 : 1), gust: 0) }
        let k = WinterConstants.windStrength[min(4, max(0, settings.windStrength - 1))]
        // Порывы — как в макете: медленная волна в кубе, вторая волна задаёт их силу.
        let ga = 0.5 + 0.5 * sin(t * 0.42), gb = 0.5 + 0.5 * sin(t * 0.19 + 1.3)
        let g = pow(ga, 3) * (0.4 + 0.6 * gb)
        switch settings.wind {
        case .gusts:
            return WinterWindState(speed: (WinterConstants.windBase + g * WinterConstants.windGust) * k, gust: g * min(1.8, k))
        case .left, .right:
            // Ровный ветер в одну сторону, порывы вдвое слабее.
            let sign: Double = settings.wind == .left ? -1 : 1
            let s = (WinterConstants.windBase * 2.5 + g * WinterConstants.windGust * 0.5) * k
            return WinterWindState(speed: sign * s, gust: g * 0.5 * min(1.8, k))
        }
    }
}

/// Падающий снег одного экрана. Ширина и высота — в pt, y вниз.
package struct SnowField: Sendable {
    package private(set) var flakes: [Flake] = []
    package private(set) var width: Double
    package private(set) var height: Double
    private var rng: WinterRandom
    private var created = 0

    package init(width: Double, height: Double, seed: Int) {
        self.width = width
        self.height = height
        rng = WinterRandom(seed: Double(seed * 101))
    }

    /// Сколько снежинок нужно экрану такой площади при данных настройках (без общего предела).
    package static func target(width: Double, height: Double, settings: WinterSettings) -> Int {
        guard settings.snowOn else { return 0 }
        let per = WinterConstants.flakesPerMegapoint[min(4, max(0, settings.density - 1))]
        return Int((width * height / 1_000_000 * per * settings.performance.flakeShare).rounded())
    }

    /// Делит общий предел `maxFlakes` между экранами пропорционально их потребности.
    package static func budget(targets: [Int]) -> [Int] {
        let total = targets.reduce(0, +)
        guard total > WinterConstants.maxFlakes else { return targets }
        let k = Double(WinterConstants.maxFlakes) / Double(total)
        return targets.map { Int((Double($0) * k).rounded(.down)) }
    }

    package mutating func resize(width: Double, height: Double) {
        self.width = width
        self.height = height
        flakes.removeAll { $0.x > width + 60 || $0.y > height + 20 }
    }

    /// Довести число снежинок до `count`: новые рассыпаются по всему экрану (не ждать, пока долетят сверху).
    /// `depth == false` — только средний слой (без дальнего размытого и ближних хлопьев).
    package mutating func setCount(_ count: Int, settings: WinterSettings) {
        if flakes.count > count { flakes.removeLast(flakes.count - count) }
        while flakes.count < count {
            flakes.append(spawn(initial: true, settings: settings))
        }
    }

    /// Пауза: падающий снег убирается целиком (лежащий остаётся в сугробах).
    package mutating func clear() { flakes.removeAll() }

    private func layerFor(_ i: Int, depth: Bool) -> Int {
        guard depth else { return 1 }
        let m = i % 20
        return m < 11 ? 0 : (m < 18 ? 1 : 2)
    }

    private mutating func spawn(initial: Bool, settings: WinterSettings, layer forced: Int? = nil) -> Flake {
        let z = forced ?? layerFor(created, depth: settings.depth)
        created += 1
        let size = WinterConstants.sizeScale[min(4, max(0, settings.flakeSize - 1))]
        var f = Flake(x: -40 + rng.next() * (width + 80), y: initial ? rng.next() * height : -14 - rng.next() * 30,
                      layer: z, radius: 0, fallSpeed: 0, alpha: 0, swayAmp: 0, swayFreq: 0, phase: rng.next() * 2 * .pi,
                      windFactor: 0, crystal: false, rotation: 0, spin: 0)
        switch z {
        case 0:
            f.radius = 0.9 + rng.next() * 1.3; f.fallSpeed = 11 + rng.next() * 8; f.alpha = 0.4 + rng.next() * 0.3
            f.swayAmp = 3 + rng.next() * 6; f.swayFreq = 0.5 + rng.next() * 0.7; f.windFactor = 0.45
        case 1:
            f.radius = 1.9 + rng.next() * 1.8; f.fallSpeed = 24 + rng.next() * 14; f.alpha = 0.8 + rng.next() * 0.2
            f.swayAmp = 6 + rng.next() * 12; f.swayFreq = 0.6 + rng.next() * 0.9; f.windFactor = 0.8
        default:
            f.crystal = rng.next() < 0.45
            f.radius = f.crystal ? 4 + rng.next() * 2.6 : 6 + rng.next() * 8
            f.fallSpeed = f.crystal ? 38 + rng.next() * 14 : 52 + rng.next() * 24
            f.alpha = f.crystal ? 0.55 + rng.next() * 0.25 : 0.22 + rng.next() * 0.22
            f.swayAmp = 10 + rng.next() * 16; f.swayFreq = 0.4 + rng.next() * 0.5; f.windFactor = 1.3
            f.rotation = rng.next() * 2 * .pi; f.spin = (rng.next() - 0.5) * 1.8
        }
        f.radius *= size
        return f
    }

    /// Шаг симуляции. Снежинка, упавшая за низ экрана, появляется сверху; ушедшая вбок — с другой стороны.
    package mutating func step(dt: Double, time: Double, wind: WinterWindState, settings: WinterSettings, calm: Bool) {
        guard dt > 0 else { return }
        let speedK = WinterConstants.speedScale[min(4, max(0, settings.speed - 1))] * (calm ? WinterConstants.calmSpeed : 1)
        let sway = calm ? WinterConstants.calmSway : 1
        for i in flakes.indices {
            flakes[i].y += flakes[i].fallSpeed * speedK * dt * (1 - 0.15 * wind.gust)
            flakes[i].x += wind.speed * flakes[i].windFactor * dt
            if flakes[i].spin != 0 { flakes[i].rotation += flakes[i].spin * dt * (calm ? 0.3 : 1 + wind.gust * 2) }
            if flakes[i].y > height + 16 {
                let z = flakes[i].layer
                flakes[i] = spawn(initial: false, settings: settings, layer: z)
            }
            let xd = flakes[i].drawX(time: time, sway: sway)
            if xd > width + 30 { flakes[i].x -= width + 60 } else if xd < -30 { flakes[i].x += width + 60 }
        }
    }
}

/// Осыпающийся снег: комья (падают с ускорением, крутятся) и снежная пыль (тает).
package struct ShedParticle: Equatable, Sendable {
    package enum Kind: Sendable { case clump, powder, landed }
    package var kind: Kind
    package var x: Double
    package var y: Double
    package var vx: Double
    package var vy: Double
    package var radius: Double
    package var stretch: Double
    package var rotation: Double
    package var spin: Double
    package var life: Double
    package var life0: Double
    package var seed: Int
}

/// Ком упал на сугроб или на низ экрана.
package struct ShedLanding: Equatable, Sendable {
    package var x: Double
    package var amount: Double
}

package struct ShedField: Sendable {
    package private(set) var parts: [ShedParticle] = []
    private var rng: WinterRandom

    package init(seed: Int) { rng = WinterRandom(seed: Double(seed * 31 + 5)) }

    /// Снег срывается с сугроба: `share` — доля, которая падает (1 — весь, при закрытии окна).
    package mutating func burst(from drift: Drift, share: Double) {
        let big = share > 0.6
        if big {
            // Пласты шапки — крупные куски (как в макете).
            for span in drift.visible {
                var x = span.a + 10
                while x < span.b - 20 {
                    add(ShedParticle(kind: .clump, x: x, y: drift.top(atX: x) + 4, vx: (rng.next() - 0.5) * 30, vy: -rng.next() * 25,
                                     radius: 4 + rng.next() * 3, stretch: 1.9 + rng.next() * 0.9, rotation: (rng.next() - 0.5) * 0.4,
                                     spin: (rng.next() - 0.5) * 3, life: 4, life0: 4, seed: 1 + Int(rng.next() * 90)))
                    x += 34 + rng.next() * 40
                }
            }
        }
        for span in drift.visible {
            var x = span.a + 3
            while x < span.b - 3 {
                let top = drift.top(atX: x)
                if rng.next() < 0.7 {
                    add(ShedParticle(kind: .clump, x: x, y: top + 2, vx: (rng.next() - 0.5) * 55, vy: -rng.next() * 45,
                                     radius: (0.9 + rng.next() * 2.4) * (big ? 1.4 : 0.8), stretch: 1 + rng.next() * 0.7,
                                     rotation: rng.next() * 2 * .pi, spin: (rng.next() - 0.5) * 9,
                                     life: 4, life0: 4, seed: 1 + Int(rng.next() * 90)))
                }
                for _ in 0..<3 {
                    add(ShedParticle(kind: .powder, x: x + (rng.next() - 0.5) * 8, y: top + rng.next() * 6,
                                     vx: (rng.next() - 0.5) * 80, vy: -rng.next() * 45, radius: 0.6 + rng.next() * 1.3,
                                     stretch: 1, rotation: 0, spin: 0, life: 1.2 + rng.next() * 1.6, life0: 2.8, seed: 0))
                }
                x += (big ? 9 : 16) * (0.6 + rng.next() * 0.8)
            }
        }
    }

    /// Случайное число поля осыпания (для частиц из других мест сцены).
    package mutating func next() -> Double { rng.next() }

    package mutating func append(_ p: ShedParticle) { add(p) }

    private mutating func add(_ p: ShedParticle) {
        parts.append(p)
        if parts.count > WinterConstants.maxShedParticles { parts.removeFirst(parts.count - WinterConstants.maxShedParticles) }
    }

    /// Шаг: комья падают до `floor(x)` (верх сугроба под ними или низ экрана), рассыпаются в пыль и ненадолго
    /// остаются лежать. Возвращает, куда и сколько упало (сцена насыпает горки на сугробы).
    @discardableResult
    package mutating func step(dt: Double, wind: Double, floor: (Double) -> Double) -> [ShedLanding] {
        guard dt > 0, !parts.isEmpty else { return [] }
        var landings: [ShedLanding] = []
        var add: [ShedParticle] = []
        for i in parts.indices {
            var p = parts[i]
            switch p.kind {
            case .powder:
                p.vx += (wind * 0.6 - p.vx) * dt * 1.4
                p.vy += (30 - p.vy) * dt * 1.3
                p.x += p.vx * dt; p.y += p.vy * dt
                p.life -= dt
            case .landed:
                p.life -= dt
            case .clump:
                p.vy += 330 * dt; p.vx *= 1 - dt * 0.6
                p.x += p.vx * dt; p.y += p.vy * dt; p.rotation += p.spin * dt
                p.life -= dt
                let ground = floor(p.x)
                if p.y + p.radius * 0.4 >= ground {
                    landings.append(ShedLanding(x: p.x, amount: p.radius * 0.45 * p.stretch))
                    for _ in 0..<Int(4 + p.radius * 1.5) {
                        add.append(ShedParticle(kind: .powder, x: p.x + (rng.next() - 0.5) * p.radius * 2, y: p.y - 1,
                                                vx: (rng.next() - 0.5) * 55, vy: -12 - rng.next() * 34, radius: 0.6 + rng.next() * 1.2,
                                                stretch: 1, rotation: 0, spin: 0, life: 0.6 + rng.next() * 0.7, life0: 1.3, seed: 0))
                    }
                    if p.radius > 3.2 {
                        // Крупный кусок раскалывается на три.
                        for j in 0..<3 {
                            add.append(ShedParticle(kind: .clump, x: p.x + Double(j - 1) * p.radius, y: ground - p.radius, vx: Double(j - 1) * 30 + (rng.next() - 0.5) * 20,
                                                    vy: -50 - rng.next() * 40, radius: p.radius * 0.4, stretch: 1.2, rotation: rng.next() * 2 * .pi,
                                                    spin: (rng.next() - 0.5) * 10, life: 3, life0: 3, seed: p.seed + j + 1))
                        }
                    }
                    p.kind = .landed
                    p.y = ground - p.radius * 0.3
                    p.life = WinterConstants.landedSeconds
                    p.life0 = WinterConstants.landedSeconds
                }
            }
            parts[i] = p
        }
        parts.removeAll { $0.life <= 0 }
        for p in add { self.add(p) }
        return landings
    }

    package mutating func clear() { parts.removeAll() }
}
