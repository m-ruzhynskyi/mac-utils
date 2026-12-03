import Foundation

/// Лампочка гирлянды: где висит, какая и какого цвета.
package struct GarlandBulb: Equatable, Sendable {
    package enum Kind: String, Sendable { case bulb, star, tree }
    package var index: Int
    package var x: Double
    package var y: Double
    package var kind: Kind
    package var color: UInt32
    /// Фаза для дыхания и мерцания.
    package var phase: Double
}

/// Гирлянда вдоль нижнего края строки меню: провисающие дуги, на каждой три огонька (как в макете).
/// Геометрия — от ширины экрана; яркость лампочки — функция времени, режима и настроек.
package struct Garland: Sendable {
    package let width: Double
    package let y0: Double
    package let spans: Int
    package let mode: GarlandMode
    package let palette: GarlandPalette
    package let brightness: Double
    package let starsAndTrees: Bool
    package let calm: Bool

    package init(width: Double, y0: Double, settings: WinterSettings, calm: Bool) {
        self.width = width
        self.y0 = y0
        spans = max(4, Int((width / WinterConstants.garlandSpan).rounded()))
        mode = calm ? settings.garlandMode.calm() : settings.garlandMode
        palette = settings.palette
        brightness = settings.garlandBrightness.value
        starsAndTrees = settings.starsAndTrees
        self.calm = calm
    }

    package var spanWidth: Double { width / Double(spans) }

    /// Контрольная точка дуги i (квадратичная Безье от (ax, y0) до (bx, y0)).
    /// `sway` — покачивание от ветра (0 в спокойном режиме).
    package func arc(_ i: Int, time: Double = 0, gust: Double = 0) -> (ax: Double, bx: Double, cx: Double, cy: Double) {
        let sp = spanWidth, ax = Double(i) * sp, bx = ax + sp
        let sag = WinterConstants.garlandSag + (calm ? 0 : 2.2 * sin(time * 0.9 + Double(i) * 1.7) + gust * 3)
        let sw = calm ? 0 : sin(time * 0.7 + Double(i)) * 2 + gust * 5
        return (ax, bx, ax + sp / 2 + sw, y0 + 2 * sag)
    }

    package func bulbs(time: Double = 0, gust: Double = 0) -> [GarlandBulb] {
        var out: [GarlandBulb] = []
        let colors = palette.colors
        var k = 0
        for i in 0..<spans {
            let a = arc(i, time: time, gust: gust)
            for t in WinterConstants.garlandBulbT {
                let x = (1 - t) * (1 - t) * a.ax + 2 * (1 - t) * t * a.cx + t * t * a.bx
                let y = (1 - t) * (1 - t) * y0 + 2 * (1 - t) * t * a.cy + t * t * y0
                var kind: GarlandBulb.Kind = .bulb
                if starsAndTrees { kind = k % 5 == 3 ? .star : (k % 5 == 4 ? .tree : .bulb) }
                out.append(GarlandBulb(index: k, x: x, y: y, kind: kind, color: colors[k % colors.count], phase: Double(k) * 0.9))
                k += 1
            }
        }
        return out
    }

    /// Яркость огонька 0…1 в момент времени (с учётом настройки яркости).
    package func level(of bulb: GarlandBulb, time t: Double, count: Int) -> Double {
        let raw: Double
        switch mode {
        case .steady:
            raw = 0.9
        case .breath:
            let period = WinterConstants.breathPeriod * (calm ? 2 : 1)
            raw = calm ? 0.8 + 0.1 * sin(t * 2 * .pi / period + bulb.phase)
                       : 0.5 + 0.5 * (0.5 + 0.5 * sin(t * 2 * .pi / period + bulb.phase))
        case .chase:
            // Бегущий огонь: волна идёт вдоль гирлянды, один из трёх огоньков ярче.
            let u = Double(bulb.index) / 3 - t * 1.2
            let w = 0.5 + 0.5 * cos(2 * .pi * u)
            raw = 0.3 + 0.7 * pow(w, 3)
        case .twinkle:
            // Мерцание: у каждого огонька своя частота и фаза, редкие вспышки поверх ровного свечения.
            var r = WinterRandom(seed: Double(bulb.index * 131 + 7))
            let f = 0.6 + r.next() * 1.6, p = r.next() * 2 * .pi
            raw = 0.55 + 0.45 * pow(max(0, sin(t * f + p)), 6)
        }
        return WinterMath.clamp(raw, 0, 1) * brightness
    }

    /// Нижняя граница гирлянды с огоньками, pt от верха экрана (что закрывает строка меню + гирлянда).
    package var bottom: Double { y0 + WinterConstants.garlandSag + 2.2 + 3 + 11 * WinterConstants.garlandBulbScale }
}
