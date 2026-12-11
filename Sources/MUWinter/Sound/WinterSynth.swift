import Foundation

/// Откуда звук. Записей нет: всё синтезируется на лету кодом ниже. Это наша работа, лицензия — CC0 1.0
/// (общественное достояние). Новый звук добавляется только с лицензией CC0 и записанным источником (тест это проверяет).
package struct WinterSoundSource: Sendable, Equatable {
    package let id: String
    package let title: String
    package let license: String
    package let source: String
}

package enum WinterSoundCatalog {
    package static let cc0 = "CC0-1.0"
    package static let all: [WinterSoundSource] = [
        WinterSoundSource(id: "wind", title: "Ветер", license: cc0,  // l10n: data — справочные данные об источниках звука, в интерфейсе не показываются
                          source: "Синтез: шум через полосовой фильтр, частота и громкость — от порывов ветра сцены (Sources/MUWinter/Sound/WinterSynth.swift)"),  // l10n: data — справочные данные об источниках звука
        WinterSoundSource(id: "crunch", title: "Хруст снега", license: cc0,  // l10n: data — справочные данные об источниках звука, в интерфейсе не показываются
                          source: "Синтез: пачки коротких щелчков из шума, когда катят ком и когда снег срывается с окна (Sources/MUWinter/Sound/WinterSynth.swift)"),  // l10n: data — справочные данные об источниках звука
        WinterSoundSource(id: "fire", title: "Камин", license: cc0,  // l10n: data — справочные данные об источниках звука, в интерфейсе не показываются
                          source: "Синтез: низкий гул из сглаженного шума, треск и редкие хлопки поленьев (Sources/MUWinter/Sound/WinterSynth.swift)"),  // l10n: data — справочные данные об источниках звука
    ]
}

/// Что должно звучать сейчас. Громкости 0…1; синтезатор плавно тянется к ним, поэтому включение и выключение без щелчков.
package struct WinterSoundMix: Equatable, Sendable {
    package var master = 0.0
    package var wind = 0.0
    package var crunch = 0.0
    package var fire = 0.0
    /// Порыв ветра 0…1.
    package var gust = 0.0
    /// Зёрен хруста в секунду (катят ком, падает снег).
    package var crunchRate = 0.0

    package init(master: Double = 0, wind: Double = 0, crunch: Double = 0, fire: Double = 0, gust: Double = 0, crunchRate: Double = 0) {
        self.master = master; self.wind = wind; self.crunch = crunch; self.fire = fire; self.gust = gust; self.crunchRate = crunchRate
    }

    /// Громкости из настроек (ползунки 0…5).
    package static func levels(_ s: WinterSettings) -> WinterSoundMix {
        WinterSoundMix(master: 1, wind: Double(s.soundWind) / 5, crunch: Double(s.soundCrunch) / 5, fire: Double(s.soundFire) / 5)
    }
}

/// Синтезатор зимних звуков, моно. Работает на звуковом потоке; в кадре не выделяет память.
/// Детерминирован по `seed`, поэтому проверяется офлайн: тесты считают выборки, ничего не воспроизводя.
package final class WinterSynth: @unchecked Sendable {
    package let sampleRate: Double
    private var state: UInt32
    private var cur = WinterSoundMix()
    // Ветер.
    private var rumble1 = 0.0, rumble2 = 0.0, svfLow = 0.0, svfBand = 0.0, lfo = 0.0
    // Камин.
    private var fireLow1 = 0.0, fireLow2 = 0.0
    // Щелчки (треск камина и хруст снега) — пул фиксированного размера.
    private struct Click {
        var delay = 0
        var left = 0
        var amp = 0.0
        var decay = 0.0
        var tone = 0.0
        var low = false
        var z = 0.0
    }
    private static let capacity = 96
    private let clicks = UnsafeMutablePointer<Click>.allocate(capacity: WinterSynth.capacity)
    /// Активные щелчки лежат подряд в начале буфера.
    package private(set) var activeClicks = 0

    package init(sampleRate: Double, seed: UInt32 = 0x9E37_79B9) {
        self.sampleRate = max(8000, sampleRate)
        state = seed == 0 ? 1 : seed
        clicks.initialize(repeating: Click(), count: Self.capacity)
    }

    deinit { clicks.deallocate() }

    @inline(__always) private func noise() -> Double {
        state ^= state << 13; state ^= state >> 17; state ^= state << 5
        return Double(Int32(bitPattern: state)) / 2_147_483_648
    }

    @inline(__always) private func chance(_ perSecond: Double) -> Bool {
        perSecond > 0 && (noise() * 0.5 + 0.5) < perSecond / sampleRate
    }

    @inline(__always) private func uniform(_ a: Double, _ b: Double) -> Double { a + (b - a) * (noise() * 0.5 + 0.5) }

    private func spawn(delay: Double, amp: Double, decayMs: Double, tone: Double, low: Bool) {
        guard activeClicks < Self.capacity else { return }
        let len = Int(decayMs * 0.001 * sampleRate * 5)
        clicks[activeClicks] = Click(delay: Int(delay * sampleRate), left: max(1, len), amp: amp, decay: exp(-1 / (decayMs * 0.001 * sampleRate)), tone: tone, low: low, z: 0)
        activeClicks += 1
    }

    /// Пишет `frames` выборок в `out`, плавно подтягиваясь к `target`.
    package func render(_ out: UnsafeMutablePointer<Float>, frames: Int, target: WinterSoundMix) {
        let sr = sampleRate
        let smooth = 1 - exp(-1 / (sr * 0.35)), gustSmooth = 1 - exp(-1 / (sr * 0.8))
        for i in 0..<frames {
            cur.master += (target.master - cur.master) * smooth
            cur.wind += (target.wind - cur.wind) * smooth
            cur.fire += (target.fire - cur.fire) * smooth
            cur.crunch += (target.crunch - cur.crunch) * smooth
            cur.gust += (min(1, max(0, target.gust)) - cur.gust) * gustSmooth
            let n = noise()

            // Ветер: низкий гул + свист полосового фильтра, частота растёт с порывом.
            var wind = 0.0
            if cur.wind > 1e-4 {
                rumble1 += 0.02 * (n - rumble1); rumble2 += 0.02 * (rumble1 - rumble2)
                lfo += 2 * .pi * 0.07 / sr
                if lfo > 2 * .pi { lfo -= 2 * .pi }
                let f = 220 + 520 * cur.gust + 90 * sin(lfo)
                let F = 2 * sin(.pi * f / sr), q = 0.35
                svfLow += F * svfBand
                let high = n - svfLow - q * svfBand
                svfBand += F * high
                wind = (svfBand * 0.35 + rumble2 * 3) * cur.wind * (0.3 + 0.7 * cur.gust)
            }

            // Камин: мягкий гул, треск и редкие хлопки.
            var fire = 0.0
            if cur.fire > 1e-4 {
                fireLow1 += 0.004 * (n - fireLow1); fireLow2 += 0.01 * (fireLow1 - fireLow2)
                fire = fireLow2 * 5 * cur.fire
                if chance(9 * cur.fire) {
                    if noise() > 0.76 {
                        spawn(delay: 0, amp: uniform(0.35, 0.8) * cur.fire, decayMs: uniform(12, 28), tone: 0.08, low: true)
                    } else {
                        spawn(delay: 0, amp: uniform(0.12, 0.5) * cur.fire, decayMs: uniform(1.5, 6), tone: 0.5, low: false)
                    }
                }
            }

            // Хруст: зерно — 3–6 щелчков за ~60 мс.
            if cur.crunch > 1e-4, chance(target.crunchRate) {
                let count = 3 + Int((noise() * 0.5 + 0.5) * 4)
                for _ in 0..<count {
                    spawn(delay: uniform(0, 0.06), amp: uniform(0.08, 0.32) * cur.crunch, decayMs: uniform(2.5, 7), tone: 0.3, low: false)
                }
            }

            var click = 0.0
            var k = 0
            while k < activeClicks {
                let c = clicks + k
                if c.pointee.delay > 0 { c.pointee.delay -= 1; k += 1; continue }
                let m = noise()
                c.pointee.z += c.pointee.tone * (m - c.pointee.z)
                click += (c.pointee.low ? c.pointee.z * 3 : m - c.pointee.z) * c.pointee.amp
                c.pointee.amp *= c.pointee.decay
                c.pointee.left -= 1
                if c.pointee.left <= 0 {
                    activeClicks -= 1
                    c.pointee = clicks[activeClicks]
                } else {
                    k += 1
                }
            }

            let mix = wind * 0.55 + fire * 0.5 + click * 0.6
            out[i] = Float(tanh(mix * 1.2) * cur.master * 0.5)
        }
    }
}
