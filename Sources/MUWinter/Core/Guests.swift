import Foundation
import CoreGraphics

/// Кто конкретно пришёл (снегири приходят парой: самец и самка).
package enum GuestSpecies: String, Codable, Sendable {
    case penguin, bullfinchMale, bullfinchFemale, hare, fox

    package var flies: Bool { self == .bullfinchMale || self == .bullfinchFemale }

    /// Масштаб на экране относительно единиц макета (× `decorScale`).
    package var scale: Double {
        switch self {
        case .penguin: return 0.8
        case .bullfinchMale: return 1
        case .bullfinchFemale: return 0.96
        case .hare: return 0.95
        case .fox: return 1
        }
    }

    /// Скорость шага, pt/с.
    package var speed: Double {
        switch self {
        case .penguin: return 12
        case .hare: return 46
        case .fox: return 38
        case .bullfinchMale, .bullfinchFemale: return 0
        }
    }

    /// Рамка тела относительно точки опоры (единицы макета, y вниз): для мыши и битмапа.
    package var bodyBox: CGRect {
        switch self {
        case .penguin: return CGRect(x: -15, y: -43, width: 30, height: 45)
        case .bullfinchMale, .bullfinchFemale: return CGRect(x: -15, y: -22, width: 26, height: 23)
        case .hare: return CGRect(x: -17, y: -34, width: 32, height: 35)
        case .fox: return CGRect(x: -33, y: -27, width: 58, height: 28)
        }
    }
}

/// Что гость делает сейчас (для отрисовки, как `penguinAt` / `birdAt` в макете).
package struct GuestPose: Equatable, Sendable {
    package enum Mode: String, Sendable { case walk, stand, hop, pounce, fly, perch }
    package var mode: Mode = .stand
    package var x = 0.0, y = 0.0, dir = 1.0
    /// Фаза шага, рад.
    package var ph = 0.0
    package var tilt = 0.0, gaze = 0.0, flap = 0.0
    /// Птица: клевок 0…1, поворот головы (1 — вперёд, −1 — назад), распушилась, присела при посадке.
    package var peck = 0.0, head = 1.0, fluff = 0.0, squash = 0.0
    package var wing = 0.0, folded = true
    /// Высота прыжка (заяц, лиса), pt в единицах макета.
    package var lift = 0.0
    /// Уши/хвост: подёргивание 0…1.
    package var twitch = 0.0
}

package struct WinterGuest: Equatable, Sendable {
    package enum Segment: Equatable, Sendable {
        /// Идёт к x (по земле).
        case walk(to: Double)
        /// Стоит до момента `until`; `flap` — пингвин хлопает крылышками, `pounce` — лиса ныряет в снег.
        case stand(start: Double, until: Double, flap: Bool)
        case pounce(start: Double, from: Double, to: Double)
        /// Летит из точки к насесту (или за край, если `perch == nil`).
        case fly(start: Double, from: CGPoint, perch: DecorAnchor?, offset: Double, exit: CGPoint)
        case perch(start: Double)
    }

    package let id: Int
    package let species: GuestSpecies
    package var pose = GuestPose()
    package var anchor: DecorAnchor?
    package var offset = 0.0
    package var segment: Segment
    package var leaveAt: Double
    package var leaving = false
    package var gone = false
    package var hidden = false

    package var unit: Double { species.scale * WinterConstants.decorScale }

    /// Рамка для мыши (экранные координаты).
    package var hitRect: CGRect {
        let b = species.bodyBox, k = unit
        let x = pose.dir >= 0 ? b.minX : -b.maxX
        return CGRect(x: pose.x + x * k, y: pose.y + (b.minY - pose.lift) * k, width: b.width * k, height: b.height * k)
    }
}

/// Гости одного экрана.
package struct GuestField: Sendable {
    package fileprivate(set) var items: [WinterGuest] = []
    fileprivate var nextID = 1
    fileprivate var rng: WinterRandom
    package init(seed: Int) { rng = WinterRandom(seed: Double(seed * 613 + 29)) }
    package var count: Int { items.filter { !$0.leaving }.count }
    package func guest(_ id: Int) -> WinterGuest? { items.first { $0.id == id } }
}

extension WinterScene {
    // MARK: Приход

    /// Позвать гостя. Снегири приходят парой. Возвращает, сколько пришло (0 — уже трое или некуда).
    @discardableResult
    package mutating func spawnGuest(_ kind: GuestKind, time: Double) -> Int {
        let room = WinterConstants.maxGuests - guests.count
        switch kind {
        case .bullfinches:
            guard room >= 2 else { return 0 }
            let fromRight = guests.rng.next() < 0.5
            addBird(.bullfinchMale, time: time, fromRight: fromRight, delay: 0)
            addBird(.bullfinchFemale, time: time, fromRight: fromRight, delay: 0.8)
            return 2
        case .penguin, .hare, .fox:
            guard room >= 1 else { return 0 }
            let species: GuestSpecies = kind == .penguin ? .penguin : kind == .hare ? .hare : .fox
            let W = Double(size.width)
            let fromRight = guests.rng.next() < 0.5
            let x0 = fromRight ? W + 40 : -40
            let target = fromRight ? W - 120 - guests.rng.next() * W * 0.3 : 120 + guests.rng.next() * W * 0.3
            var g = WinterGuest(id: guests.nextID, species: species, segment: .walk(to: target), leaveAt: time + lifeSpan())
            guests.nextID += 1
            g.anchor = .ground
            g.pose.x = x0
            g.pose.dir = fromRight ? -1 : 1
            g.pose.mode = species == .hare ? .hop : .walk
            g.pose.y = groundY(x0, g)
            guests.items.append(g)
            return 1
        }
    }

    private mutating func lifeSpan() -> Double {
        WinterConstants.guestStayMin + guests.rng.next() * (WinterConstants.guestStayMax - WinterConstants.guestStayMin)
    }

    private mutating func addBird(_ species: GuestSpecies, time: Double, fromRight: Bool, delay: Double) {
        let W = Double(size.width)
        let from = CGPoint(x: fromRight ? W + 30 : -30, y: 60 + guests.rng.next() * 120)
        var g = WinterGuest(id: guests.nextID, species: species, segment: .stand(start: time, until: time + delay, flap: false),
                            leaveAt: time + lifeSpan())
        guests.nextID += 1
        g.pose.x = Double(from.x)
        g.pose.y = Double(from.y)
        g.pose.dir = fromRight ? -1 : 1
        g.pose.mode = .fly
        g.hidden = true
        guests.items.append(g)
    }

    /// Уйти всем (при «Убрать декорации», выключении гостей).
    package mutating func guestsLeave(time: Double) {
        for i in guests.items.indices where !guests.items[i].leaving {
            var g = guests.items[i]
            startLeaving(&g, time: time)
            guests.items[i] = g
        }
    }

    /// Клик по гостю: птица перелетает, пингвин хлопает крылышками, заяц отпрыгивает, лиса ныряет в снег.
    package mutating func pokeGuest(_ id: Int, time: Double) {
        guard let i = guests.items.firstIndex(where: { $0.id == id }), !guests.items[i].leaving else { return }
        var g = guests.items[i]
        switch g.species {
        case .bullfinchMale, .bullfinchFemale:
            flyToNewPerch(&g, time: time, avoid: g.pose.x)
        case .penguin:
            g.segment = .stand(start: time, until: time + 2.2, flap: true)
            g.pose.mode = .stand
        case .hare:
            let W = Double(size.width)
            let away = g.pose.x < W / 2 ? g.pose.x + 160 : g.pose.x - 160
            g.segment = .walk(to: WinterMath.clamp(away, 40, W - 40))
            g.pose.mode = .hop
        case .fox:
            startPounce(&g, time: time)
        }
        guests.items[i] = g
    }

    // MARK: Шаг

    /// `cursor` — курсор в координатах экрана (y вниз) или nil, если он на другом экране.
    package mutating func stepGuests(dt: Double, time: Double, cursor: CGPoint?) {
        guard !guests.items.isEmpty else { return }
        for i in guests.items.indices {
            var g = guests.items[i]
            if g.species.flies { stepBird(&g, dt: dt, time: time, cursor: cursor) } else { stepWalker(&g, dt: dt, time: time, cursor: cursor) }
            guests.items[i] = g
        }
        guests.items.removeAll { $0.gone }
    }

    private func groundY(_ x: Double, _ g: WinterGuest) -> Double {
        (surfaceTop(.ground, x: x) ?? Double(size.height)) + 1.2 * g.unit
    }

    private mutating func startLeaving(_ g: inout WinterGuest, time: Double) {
        g.leaving = true
        let W = Double(size.width)
        if g.species.flies {
            let side: Double = g.pose.x < W / 2 ? -40 : W + 40
            g.segment = .fly(start: time, from: CGPoint(x: g.pose.x, y: g.pose.y), perch: nil, offset: 0,
                             exit: CGPoint(x: side, y: -40))
            g.anchor = nil
            g.hidden = false
        } else {
            g.segment = .walk(to: g.pose.x < W / 2 ? -60 : W + 60)
            g.pose.mode = g.species == .hare ? .hop : .walk
        }
    }

    // MARK: Звери на земле

    private mutating func stepWalker(_ g: inout WinterGuest, dt: Double, time: Double, cursor: CGPoint?) {
        let W = Double(size.width)
        let k = g.unit
        switch g.segment {
        case let .walk(to):
            let speed = g.species.speed * (g.leaving ? 1.6 : 1)
            let d = to - g.pose.x
            g.pose.dir = d >= 0 ? 1 : -1
            // Курсор впереди у земли — остановиться и посмотреть на него, потом уйти в другую сторону.
            if !g.leaving, let c = cursor, (Double(c.x) - g.pose.x) * g.pose.dir > 0, abs(Double(c.x) - g.pose.x) < WinterConstants.guestCursorGap + 20 * k,
               Double(c.y) > g.pose.y - 140, Double(c.y) < g.pose.y + 30 {
                g.segment = .stand(start: time, until: time + 1.4 + guests.rng.next(), flap: false)
                g.pose.mode = .stand
                g.pose.gaze = g.pose.dir
                g.pose.lift = 0
                break
            }
            let stepX = min(abs(d), speed * dt) * g.pose.dir
            g.pose.x += stepX
            g.pose.ph += abs(stepX) / (3.2 * k) * .pi
            g.pose.y = groundY(g.pose.x, g)
            switch g.species {
            case .hare:
                // Прыжки: фаза — путь; подскок по синусу.
                g.pose.mode = .hop
                let hop = (g.pose.ph / .pi).truncatingRemainder(dividingBy: 4) / 4
                g.pose.lift = sin(hop * .pi) * 8
            case .penguin:
                g.pose.mode = .walk
                g.pose.tilt = sin(g.pose.ph) * 0.05
                g.pose.gaze = g.pose.dir * 0.7
            default:
                g.pose.mode = .walk
            }
            if abs(d) < 0.5 {
                if g.leaving || g.pose.x < -50 || g.pose.x > W + 50 { g.gone = true; break }
                g.pose.lift = 0
                if g.species == .fox, guests.rng.next() < 0.45 { startPounce(&g, time: time); break }
                g.segment = .stand(start: time, until: time + 2.6 + guests.rng.next() * 2.6, flap: g.species == .penguin && guests.rng.next() < 0.5)
                g.pose.mode = .stand
            }
        case let .stand(start, until, flap):
            g.pose.mode = .stand
            g.pose.lift = 0
            g.pose.y = groundY(g.pose.x, g)
            let u = time - start
            // Наклоняет голову, смотрит по сторонам (как `penguinAt`), иногда хлопает крылышками.
            g.pose.tilt = u < 1.2 ? WinterMath.ease(u / 1.2) * 0.2 : u < 2.2 ? 0.2 - WinterMath.ease(u - 1.2) * 0.38 : -0.18 + WinterMath.ease(WinterMath.clamp(u - 2.2, 0, 1)) * 0.18
            g.pose.gaze = u < 1.4 ? g.pose.dir : u < 2.4 ? -g.pose.dir : 0
            g.pose.flap = flap && u > 0.6 && u < 1.8 ? abs(sin((u - 0.6) * 2 * .pi * 2.5)) : 0
            g.pose.twitch = max(0, sin(u * 5.3)) * (u.truncatingRemainder(dividingBy: 2.7) < 0.5 ? 1 : 0)
            if time >= until {
                if time >= g.leaveAt { startLeaving(&g, time: time); break }
                var target = WinterMath.clamp(g.pose.x + (guests.rng.next() < 0.5 ? -1 : 1) * (80 + guests.rng.next() * 260), 50, W - 50)
                if let c = cursor, abs(target - Double(c.x)) < WinterConstants.guestCursorGap * 1.5 {
                    target = WinterMath.clamp(Double(c.x) + (target < Double(c.x) ? -1 : 1) * WinterConstants.guestCursorGap * 3, 50, W - 50)
                }
                g.segment = .walk(to: target)
            }
        case let .pounce(start, from, to):
            // Лиса мышкует: прыжок дугой и нырок в снег.
            let v = WinterMath.clamp((time - start) / 0.75, 0, 1)
            g.pose.mode = .pounce
            g.pose.x = WinterMath.lerp(from, to, v)
            g.pose.y = groundY(g.pose.x, g)
            g.pose.lift = sin(v * .pi) * 22
            g.pose.tilt = (v - 0.5) * 1.2
            if v >= 1 {
                shed.puff(rect: CGRect(x: g.pose.x - 10 * k, y: g.pose.y - 6 * k, width: 20 * k, height: 6 * k), big: false)
                g.pose.lift = 0
                g.pose.tilt = 0
                g.segment = .stand(start: time, until: time + 2 + guests.rng.next() * 2, flap: false)
            }
        case .fly, .perch:
            g.segment = .walk(to: g.pose.x)
        }
    }

    private mutating func startPounce(_ g: inout WinterGuest, time: Double) {
        let W = Double(size.width)
        let to = WinterMath.clamp(g.pose.x + g.pose.dir * (40 + guests.rng.next() * 30), 40, W - 40)
        g.pose.dir = to >= g.pose.x ? 1 : -1
        g.segment = .pounce(start: time, from: g.pose.x, to: to)
    }

    // MARK: Птицы

    /// Насесты: видимые кромки окон (кроме зоны заголовка с кнопками у переднего окна), Док, земля.
    package func perchCandidates() -> [(anchor: DecorAnchor, x: Double)] {
        var out: [(DecorAnchor, Double)] = []
        for (id, d) in windowDrifts.sorted(by: { $0.key < $1.key }) {
            for s in d.visible where s.width >= 40 {
                var a = s.a + 12, b = s.b - 12
                if id == frontWindowID { a = max(a, d.left + WinterConstants.titleButtonsZone) }
                guard b - a >= 16 else { continue }
                for k in 0..<3 { out.append((.window(id), a + (b - a) * (0.2 + 0.3 * Double(k)))) }
            }
        }
        if let d = dock { for u in [0.2, 0.5, 0.8] { out.append((.dock, d.left + d.width * u)) } }
        let W = Double(size.width)
        for u in [0.1, 0.3, 0.7, 0.9] { out.append((.ground, W * u)) }
        return out
    }

    private mutating func flyToNewPerch(_ g: inout WinterGuest, time: Double, avoid: Double?) {
        let cands = perchCandidates().filter { c in
            avoid.map { abs(c.x - $0) > 60 } ?? true
                && !guests.items.contains { $0.id != g.id && $0.anchor == c.anchor && abs(($0.pose.x) - c.x) < 30 }
        }
        guard !cands.isEmpty else { startLeaving(&g, time: time); return }
        let c = cands[Int(guests.rng.next() * Double(cands.count)) % cands.count]
        let left = surfaceSpan(c.anchor)?.a ?? 0
        g.segment = .fly(start: time, from: CGPoint(x: g.pose.x, y: g.pose.y), perch: c.anchor, offset: c.x - left, exit: .zero)
        g.anchor = nil
        g.hidden = false
        g.pose.mode = .fly
    }

    private mutating func stepBird(_ g: inout WinterGuest, dt: Double, time: Double, cursor: CGPoint?) {
        switch g.segment {
        case let .stand(_, until, _):
            // Ещё не прилетела (вторая птица пары).
            if time >= until { flyToNewPerch(&g, time: time, avoid: nil) }
        case let .fly(start, from, perch, offset, exit):
            let target: CGPoint
            if let p = perch {
                guard let span = surfaceSpan(p), let top = surfaceTop(p, x: span.a + offset) else {
                    flyToNewPerch(&g, time: time, avoid: nil); return
                }
                target = CGPoint(x: span.a + offset, y: top + 0.4)
            } else {
                target = exit
            }
            let dist = hypot(Double(target.x - from.x), Double(target.y - from.y))
            let dur = max(1.1, min(2.6, dist / 380))
            let v = WinterMath.clamp((time - start) / dur, 0, 1), e = WinterMath.ease(v)
            let beat = (v * 4 * dur / 1.3).truncatingRemainder(dividingBy: 1), flapping = beat < 0.55
            g.pose.mode = .fly
            g.pose.folded = !flapping
            g.pose.wing = flapping ? sin(beat / 0.55 * 2 * .pi * 2) : 0
            g.pose.dir = target.x >= from.x ? 1 : -1
            g.pose.x = WinterMath.lerp(Double(from.x), Double(target.x), e)
            let arc = min(60, 26 + dist * 0.05)
            g.pose.y = WinterMath.lerp(Double(from.y), Double(target.y), e) - sin(.pi * v) * arc
                - (flapping ? sin(beat / 0.55 * .pi) * 1.5 : -(beat - 0.55) * 4)
            if v >= 1 {
                if perch == nil { g.gone = true; return }
                g.pose.x = Double(target.x)
                g.pose.y = Double(target.y)
                g.anchor = perch
                g.offset = offset
                g.segment = .perch(start: time)
                g.pose.mode = .perch
                g.pose.wing = 0
                g.pose.folded = true
            }
        case let .perch(start):
            guard let a = g.anchor, let span = surfaceSpan(a), let top = surfaceTop(a, x: span.a + g.offset) else {
                flyToNewPerch(&g, time: time, avoid: nil); return
            }
            g.pose.x = span.a + g.offset
            g.pose.y = top + 0.4
            if let c = cursor, hypot(Double(c.x) - g.pose.x, Double(c.y) - g.pose.y) < WinterConstants.guestCursorGap {
                flyToNewPerch(&g, time: time, avoid: g.pose.x); return
            }
            let u = time - start
            g.pose.mode = .perch
            g.pose.squash = u < 0.45 ? sin(u / 0.45 * .pi) * (1 - u / 0.45) : 0
            if u > 1.3, u < 2.1 {
                let kk = u < 1.5 ? (u - 1.3) / 0.2 : u < 1.9 ? 1 : 1 - (u - 1.9) / 0.2
                g.pose.head = cos(WinterMath.ease(WinterMath.clamp(kk, 0, 1)) * .pi)
            } else { g.pose.head = 1 }
            g.pose.peck = 0
            for p in [2.7, 3.15, 3.6] where u > p && u < p + 0.3 { g.pose.peck = sin((u - p) / 0.3 * .pi) }
            g.pose.fluff = u > 4.3 && u < 5.3 ? sin((u - 4.3) * .pi) : 0
            g.pose.tilt = u > 5.3 && u < 6.1 ? sin((u - 5.3) / 0.8 * .pi) * 0.35 : 0
            if u >= WinterConstants.perchSeconds {
                if time >= g.leaveAt { startLeaving(&g, time: time) } else { flyToNewPerch(&g, time: time, avoid: g.pose.x) }
            }
        case .walk, .pounce:
            flyToNewPerch(&g, time: time, avoid: nil)
        }
    }

    /// Рамки гостей для мыши: номера со сдвигом `guestHitBase`, чтобы не путать с декорациями.
    /// Перед Доком гость мышь не ловит — иначе закрыл бы значки.
    package var guestHitRects: [(id: Int, rect: CGRect)] {
        let dockZone = dock.map { CGRect(x: $0.left - 8, y: $0.edgeY - 30, width: $0.width + 16, height: Double(size.height)) }
        return guests.items.filter { !$0.hidden && !$0.leaving }.compactMap { g in
            let r = g.hitRect
            let pad = max(0, (WinterConstants.minHitSize - min(r.width, r.height)) / 2)
            let hit = r.insetBy(dx: -pad, dy: -pad)
            if let z = dockZone, z.intersects(hit) { return nil }
            return (WinterConstants.guestHitBase + g.id, hit)
        }
    }
}
