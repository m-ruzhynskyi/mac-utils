import Foundation

/// «Беречь стрим» (§7.4): скорость файлов в обе стороны, пока идёт стрим. Протокол не меняется: Mac → ПК Mac сам реже
/// отдаёт куски, ПК → Mac — придерживает `file-ack`. Чистая логика, время — снаружи.
///
/// Сигнал «стриму плохо» — задержка MU Link (`ping`) выше обычной на `rttMargin` или потери в `stats` MU Stream выше
/// `lossLimit`. Плохо — скорость вдвое ниже (не ниже `minRate`); хорошо `growAfter` — на четверть выше; доросла до
/// полуторной скорости без предела (или до `ceiling`) — предела снова нет.
package struct LinkFilePacer: Sendable {
    package static let minRate: Double = 1_048_576
    package static let rttMargin = 30
    package static let lossLimit = 1.0
    package static let growAfter: TimeInterval = 5
    /// Обычная задержка — наименьшая из последних стольких замеров.
    package static let baselineSamples = 12
    /// Высокая задержка без потерь держится столько — это новая норма (Tailscale ушёл на ретранслятор), а не теснота.
    package static let rebaseAfter: TimeInterval = 120
    /// Выше этого предел не нужен.
    package static let ceiling: Double = 1_073_741_824

    /// Стрим идёт и «Беречь стрим» включено.
    package private(set) var guarding = false
    /// Байт в секунду; nil — без предела.
    package private(set) var rate: Double?
    private var rtts: [Int] = []
    private var goodSince: TimeInterval?
    /// С какого времени задержка под стримом высокая без потерь, и её замеры.
    private var highSince: TimeInterval?
    private var highSamples: [Int] = []
    private var tokens: Double = 0
    private var tokensAt: TimeInterval?
    /// Измеренная скорость файлов (байт/с), скользящее среднее.
    package private(set) var measured: Double?
    /// Скорость, когда предела не было, — до неё растём обратно.
    package private(set) var unlimited: Double?
    private var meterBytes = 0
    private var meterStart: TimeInterval?

    package init() {}

    package mutating func setGuarding(_ on: Bool) {
        guard on != guarding else { return }
        guarding = on
        if !on { rate = nil; goodSince = nil; highSince = nil; highSamples = [] }
    }

    /// Замер стрима: задержка MU Link и/или потери MU Stream.
    package mutating func observe(rttMs: Int?, lossPercent: Double? = nil, now: TimeInterval) {
        let baseline = rtts.min()
        var rttBad = rttMs.map { r in baseline.map { r > $0 + Self.rttMargin } ?? false } ?? false
        let lossBad = (lossPercent ?? 0) > Self.lossLimit
        // Окно восстановления: высокая задержка без потерь `rebaseAfter` — новая норма, предел снова растёт.
        if guarding, rttBad, !lossBad, let rttMs {
            if highSince == nil { highSince = now; highSamples = [] }
            highSamples.append(rttMs)
            if highSamples.count > Self.baselineSamples { highSamples.removeFirst(highSamples.count - Self.baselineSamples) }
            if let since = highSince, now - since >= Self.rebaseAfter {
                rtts = highSamples
                highSince = nil
                highSamples = []
                rttBad = false
            }
        } else if lossBad || (rttMs != nil && !rttBad) {
            // Сбрасывают окно потери или нормальная задержка; замер одних потерь без потерь — нет.
            highSince = nil
            highSamples = []
        }
        // Высокая задержка под стримом — признак тесноты, а не новая норма: в обычную её не берём, иначе через
        // `baselineSamples` замеров предел сам снялся бы при той же тесноте.
        if let rttMs, !(guarding && rttBad) {
            rtts.append(rttMs)
            if rtts.count > Self.baselineSamples { rtts.removeFirst(rtts.count - Self.baselineSamples) }
        }
        guard guarding else { return }
        if rttBad || lossBad {
            goodSince = nil
            // Сейчас без предела — от измеренной скорости; не знаем её — с 32 МиБ/с.
            let from = rate ?? measured ?? 32 * Self.minRate
            rate = max(Self.minRate, from / 2)
            tokens = 0
        } else if let r = rate {
            guard let since = goodSince else { goodSince = now; return }
            guard now - since >= Self.growAfter else { return }
            goodSince = now
            let next = r * 1.25
            rate = next >= min(Self.ceiling, (unlimited ?? Self.ceiling) * 1.5) ? nil : next
        }
    }

    /// Сколько ждать перед `bytes` (кусок или подтверждение): ведро на 0,25 с при пределе; без предела — 0.
    package mutating func delay(bytes: Int, now: TimeInterval) -> TimeInterval {
        meter(bytes, now: now)
        guard let rate else { tokensAt = now; return 0 }
        let cap = rate / 4
        tokens = min(cap, tokens + (now - (tokensAt ?? now)) * rate)
        tokensAt = now
        tokens -= Double(bytes)
        return tokens >= 0 ? 0 : -tokens / rate
    }

    private mutating func meter(_ bytes: Int, now: TimeInterval) {
        guard let start = meterStart else { meterStart = now; meterBytes = bytes; return }
        meterBytes += bytes
        let span = now - start
        guard span >= 1 else { return }
        let sample = Double(meterBytes) / span
        measured = measured.map { $0 * 0.7 + sample * 0.3 } ?? sample
        if rate == nil { unlimited = measured }
        meterStart = now
        meterBytes = 0
    }
}
