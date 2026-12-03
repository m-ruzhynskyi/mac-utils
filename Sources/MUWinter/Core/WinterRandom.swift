import Foundation

/// Генератор Парка–Миллера (minstd), как `prng` в макете и в Windows-версии: одинаковое зерно — одинаковые сугробы
/// и одинаковый снег на обеих платформах (docs/winter-behavior.md, «Случайность»).
package struct WinterRandom {
    private var state: Int64

    package init(seed: Double) {
        let s = Int64(Swift.abs(seed.rounded(.down))) % 2_147_483_646 + 1
        state = s
    }

    /// Следующее число в (0, 1).
    package mutating func next() -> Double {
        state = state * 16807 % 2_147_483_647
        return Double(state) / 2_147_483_647
    }

    /// Число в [a, b).
    package mutating func next(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
}

package enum WinterMath {
    package static func clamp(_ v: Double, _ a: Double, _ b: Double) -> Double { v < a ? a : (v > b ? b : v) }
    package static func lerp(_ a: Double, _ b: Double, _ u: Double) -> Double { a + (b - a) * u }
    package static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let u = clamp((x - a) / (b - a), 0, 1)
        return u * u * (3 - 2 * u)
    }
    package static func ease(_ u: Double) -> Double { u < 0.5 ? 2 * u * u : 1 - pow(-2 * u + 2, 2) / 2 }
}
