import Foundation
import CoreGraphics

package enum DriftKind: String, Codable, Sendable {
    case window, dock, ground
}

/// Отрезок по горизонтали (абсолютные координаты экрана, pt).
package struct Span: Equatable, Codable, Sendable {
    package var a: Double
    package var b: Double
    package init(_ a: Double, _ b: Double) { self.a = a; self.b = b }
    package var width: Double { b - a }
}

/// Сугроб на одной кромке: карта высот с шагом `driftStep`. Система координат — экранная, y вниз от верха экрана.
/// Форма (`base`) — от зерна и ширины, рост — `fill` 0…1 по времени. Высота в точке = base × fill × предел.
/// Сугроб хранит x относительно левого края кромки: окно двигается — сугроб едет с ним без пересчёта.
package struct Drift: Equatable, Sendable {
    package let kind: DriftKind
    package let seed: Int
    /// Кромка: левый край, ширина, y верхней кромки (низ сугроба).
    package private(set) var left: Double
    package private(set) var width: Double
    package private(set) var edgeY: Double
    package let maxHeight: Double
    package let roughness: Double
    /// Нормированная форма в точках `left + i × step`, обычно 0…1.3.
    package private(set) var base: [Double]
    /// Наросло, 0…1.
    package var fill: Double
    /// Видимые куски кромки (абсолютные x). Пусто — сугроб не рисуется.
    package var visible: [Span]
    /// Свисающие «капли» шапки: центр (отн. x), полуширина, длина.
    package private(set) var drips: [(Double, Double, Double)]
    /// Сосульки (только Док): отн. x, длина, полуширина.
    package private(set) var icicles: [(Double, Double, Double)]
    /// Провал формы под Доком у земли: абсолютный отрезок, где сугроб низкий.
    package private(set) var dip: Span?
    /// Упавшие сверху комья: прибавка высоты в точках формы, pt (не зависит от `fill`).
    package private(set) var extra: [Double] = []
    /// Меняется при каждом изменении `extra` (ключ перерисовки).
    package private(set) var extraVersion = 0

    package static func == (l: Drift, r: Drift) -> Bool {
        l.kind == r.kind && l.seed == r.seed && l.left == r.left && l.width == r.width && l.edgeY == r.edgeY
            && l.fill == r.fill && l.visible == r.visible && l.base == r.base && l.extra == r.extra
    }

    package init(kind: DriftKind, seed: Int, left: Double, width: Double, edgeY: Double, fill: Double = 0, dip: Span? = nil) {
        self.kind = kind
        self.seed = seed
        self.left = left
        self.width = max(0, width)
        self.edgeY = edgeY
        self.fill = WinterMath.clamp(fill, 0, 1)
        self.dip = dip
        switch kind {
        case .window: maxHeight = WinterConstants.windowMaxHeight; roughness = 1
        case .dock: maxHeight = WinterConstants.dockMaxHeight; roughness = 1
        case .ground: maxHeight = WinterConstants.groundMaxHeight; roughness = 0.45
        }
        visible = [Span(left, left + self.width)]
        base = []
        drips = []
        icicles = []
        rebuild()
    }

    package var step: Double { WinterConstants.driftStep }
    package var right: Double { left + width }
    package var overhang: Double {
        switch kind {
        case .window: return WinterConstants.windowOverhang
        case .dock: return WinterConstants.dockOverhang
        case .ground: return 0
        }
    }

    /// Форма сугроба: огибающая × шум из четырёх синусов, фазы — из зерна (как `buildDrift` в макете).
    private mutating func rebuild() {
        var r = WinterRandom(seed: Double(seed * 7919))
        let n = max(2, Int((width / step).rounded(.up)) + 1)
        let ph = (0..<4).map { _ in r.next() * 2 * .pi }
        base = (0..<n).map { i in
            let x = Double(i) * step
            let u = width > 0 ? x / width : 0
            let env = envelope(u: u, absX: left + x)
            let nz = 1 + roughness * (0.2 * sin(x * 0.043 + ph[0]) + 0.14 * sin(x * 0.12 + ph[1])
                + 0.07 * sin(x * 0.29 + ph[2]) + 0.035 * sin(x * 0.71 + ph[3]))
            return env * nz
        }
        extra = Array(repeating: 0, count: n)
        extraVersion += 1
        _ = r.next() // фаза нижней кромки (зарезервирована в спецификации)
        drips = []
        icicles = []
        if kind != .ground {
            let k = max(2, Int((width / 45).rounded()))
            for _ in 0..<k {
                drips.append((12 + r.next() * max(0, width - 24), 2.5 + r.next() * 5, 1.2 + r.next() * 3.6))
            }
            drips.append((-1.5, 4, 3 + r.next() * 3))
            drips.append((width + 1.5, 4, 3 + r.next() * 3))
        }
        if kind == .dock {
            for _ in 0..<Int((width / 22).rounded()) {
                icicles.append((8 + r.next() * max(0, width - 16), 3 + r.next() * 8, 1 + r.next() * 1.4))
            }
        }
    }

    private func envelope(u: Double, absX: Double) -> Double {
        switch kind {
        case .window, .dock:
            return 0.3 + 0.7 * pow(sin(Double.pi * WinterMath.clamp(u, 0, 1)), 0.45)
        case .ground:
            // Высокие наносы по краям экрана, низко под Доком (как земля в макете).
            guard let dip else { return 0.82 + 0.18 * sin(absX * 0.03) }
            let soft = max(40, dip.width * 0.2)
            let l = 1 - WinterMath.smoothstep(dip.a - soft, dip.a + soft * 0.4, absX)
            let rr = WinterMath.smoothstep(dip.b - soft * 0.4, dip.b + soft, absX)
            return 0.13 + 0.87 * max(l * (0.78 + 0.22 * sin(absX * 0.03)), rr * (0.82 + 0.18 * sin(absX * 0.028 + 1)))
        }
    }

    /// Высота сугроба (pt) в абсолютной точке x; вне кромки — 0.
    package func height(atX x: Double) -> Double {
        let rel = x - left
        guard rel >= 0, rel <= width, !base.isEmpty else { return 0 }
        let i = WinterMath.clamp(rel / step, 0, Double(base.count - 1))
        let i0 = Int(i), i1 = min(base.count - 1, i0 + 1), f = i - Double(i0)
        let bump = extra.count == base.count ? WinterMath.lerp(extra[i0], extra[i1], f) : 0
        return WinterMath.lerp(base[i0], base[i1], f) * fill * maxHeight + bump
    }

    /// Предел прибавки от упавших комьев, pt.
    package var landCap: Double {
        switch kind {
        case .window: return WinterConstants.landCap[0]
        case .dock: return WinterConstants.landCap[1]
        case .ground: return WinterConstants.landCap[2]
        }
    }

    /// Ком упал в точку x: горка шириной ~3 × amount точек формы (как `bump` в макете).
    package mutating func bump(atX x: Double, amount: Double) {
        guard amount > 0, !extra.isEmpty else { return }
        let i = Int(((x - left) / step).rounded())
        let w = max(3, Int((amount * 3).rounded()))
        var changed = false
        for j in -w...w {
            let k = i + j
            guard k >= 0, k < extra.count else { continue }
            let v = min(landCap, extra[k] + amount * 0.55 * (1 - Double(abs(j)) / Double(w + 1)))
            if v != extra[k] { extra[k] = v; changed = true }
        }
        if changed { extraVersion += 1 }
    }

    /// Снег стряхнули: остаётся доля `keep` наросшего, горки от комьев почти пропадают.
    package mutating func shed(keep: Double) {
        fill *= keep
        clearExtra(keep: 0.2)
    }

    package mutating func clearExtra(keep: Double = 0) {
        guard extra.contains(where: { $0 > 0 }) else { return }
        extra = extra.map { $0 * keep }
        extraVersion += 1
    }

    /// Верх сугроба в точке x (экранный y).
    package func top(atX x: Double) -> Double { edgeY - height(atX: x) }

    /// Низ шапки (свисает за кромку): экранный y в точке x.
    package func bottom(atX x: Double) -> Double {
        let rel = x - left
        var y = edgeY + 1.5 + 0.7 * sin(rel * 0.37 + Double(seed))
        for (cx, w, l) in drips {
            let q = (rel - cx) / w
            y += l * exp(-q * q) * (0.4 + 0.6 * fill)
        }
        return y
    }

    /// Самая высокая точка сугроба, pt.
    package var peak: Double { (base.max() ?? 0) * fill * maxHeight + (extra.max() ?? 0) }

    /// Окно сдвинулось: сугроб едет следом, форма та же.
    package mutating func move(dx: Double, dy: Double) {
        left += dx
        edgeY += dy
        visible = visible.map { Span($0.a + dx, $0.b + dx) }
    }

    /// Кромка изменилась (размер окна): форма пересчитывается от того же зерна, наросшее сохраняется.
    /// Сдвиг без смены ширины — просто `move`.
    package mutating func reshape(left: Double, width: Double, edgeY: Double) {
        if abs(width - self.width) < 0.5 {
            move(dx: left - self.left, dy: edgeY - self.edgeY)
            return
        }
        self.left = left
        self.width = max(0, width)
        self.edgeY = edgeY
        rebuild()
    }

    package mutating func setDip(_ dip: Span?) {
        guard dip != self.dip else { return }
        self.dip = dip
        rebuild()
    }

    /// Рост за `dt` секунд при плотности 1…5.
    package mutating func grow(dt: Double, density: Int) {
        let full: Double
        switch kind {
        case .window: full = WinterConstants.windowFullSeconds
        case .dock: full = WinterConstants.dockFullSeconds
        case .ground: full = WinterConstants.groundFullSeconds
        }
        let k = WinterConstants.densityGrowth[min(4, max(0, density - 1))]
        fill = min(1, fill + dt / full * k)
    }
}

/// Видимая часть верхней кромки окна: всё, что не закрыто окнами впереди, не уходит за экран и не короче минимума.
package enum DriftVisibility {
    /// - Parameters:
    ///   - edge: отрезок кромки (абсолютные x) на высоте `y`.
    ///   - occluders: рамки окон, лежащих впереди (экранные координаты, y вниз).
    ///   - clip: допустимый диапазон x (экран).
    ///   - capHeight: на сколько вверх от кромки может подняться сугроб — окно, закрывающее эту полосу, тоже прячет снег.
    package static func visibleSpans(edge: Span, y: Double, occluders: [CGRect], clip: Span, capHeight: Double) -> [Span] {
        var spans = [Span(max(edge.a, clip.a), min(edge.b, clip.b))].filter { $0.width > 0 }
        for o in occluders {
            // Окно закрывает кромку, если по вертикали задевает полосу [y − capHeight, y + 1].
            guard o.minY <= y + 1, o.maxY >= y - capHeight else { continue }
            spans = spans.flatMap { s -> [Span] in
                if o.maxX <= s.a || o.minX >= s.b { return [s] }
                var out: [Span] = []
                if o.minX > s.a { out.append(Span(s.a, o.minX)) }
                if o.maxX < s.b { out.append(Span(o.maxX, s.b)) }
                return out
            }
            if spans.isEmpty { break }
        }
        return spans.filter { $0.width >= WinterConstants.minVisibleSegment }
    }
}
