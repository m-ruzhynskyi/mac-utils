import CoreGraphics
import Foundation

// Ноги зверей: шаг и два сустава (из макета v6). Общие для гостей и сияющих зверей.

/// Шаг ноги (перенос `gaitFoot`): смещение стопы от нейтрали; опора — назад по земле, перенос — дугой вперёд.
package func glowGaitFoot(_ g: Double, _ ph: Double, duty: Double, amp A: Double, lift: Double) -> (dx: Double, dy: Double, down: Bool, v: Double) {
    let v = ((g + ph).truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1)
    if v < duty { return (A - 2 * A * (v / duty), 0, true, v) }
    let w = (v - duty) / (1 - duty)
    return (-A + 2 * A * WinterMath.ease(w), -lift * sin(.pi * w), false, v)
}

/// Два звена (бедро → сустав → стопа), `k` — в какую сторону гнётся сустав (перенос `ik2`).
package func glowIK(_ hx: Double, _ hy: Double, _ fx: Double, _ fy: Double, _ L1: Double, _ L2: Double, _ k: Double) -> CGPoint {
    let dx = fx - hx, dy = fy - hy, d = (dx * dx + dy * dy).squareRoot()
    let dd = WinterMath.clamp(d, abs(L1 - L2) + 0.01, L1 + L2 - 0.01)
    let a = acos(WinterMath.clamp((L1 * L1 + dd * dd - L2 * L2) / (2 * L1 * dd), -1, 1)), t = atan2(dy, dx) + k * a
    return CGPoint(x: hx + cos(t) * L1, y: hy + sin(t) * L1)
}
