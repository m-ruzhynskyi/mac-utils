/// Те, що показує панель.
public struct StreamStats: Codable, Equatable, Sendable {
    public var fps = 0.0
    /// Затримка мережі туди й назад, мс; nil — ще невідома.
    public var rttMs: Int?
    /// Частка кадрів, що не дійшли або не розкодувалися, %.
    public var lossPercent = 0.0
    /// Середній час декодування, мс.
    public var decodeMs = 0.0
    public var mbps = 0.0
    /// Просили 4:4:4, а ПК дав 4:2:0.
    public var no444 = false
    public init() {}

    public var line: String {
        var parts = ["\(Int(fps.rounded())) к/с"]
        if let rttMs { parts.append("\(rttMs) мс") }
        parts.append("втрати " + (lossPercent > 0 && lossPercent < 1 ? "<1" : "\(Int(lossPercent.rounded()))") + " %")
        if no444 { parts.append("без 4:4:4") }
        return parts.joined(separator: " · ")
    }
}

/// Лічильники між двома знімками статистики. Сам час не питає.
public struct StatsMeter: Sendable {
    private var shown = 0, lost = 0, decodeTotal = 0.0, lastFrame: Int32?
    private var since: Double, lastBytes: UInt32?

    public init(now: Double) { since = now }

    /// Кадр прийшов від ПК; пропуск у номерах — втрачені кадри. Номер задає ПК: він може бути будь-яким і переходити через межу Int32.
    public mutating func received(frame: Int32) {
        guard let last = lastFrame else { lastFrame = frame; return }
        let step = frame &- last
        guard step > 0 else { return }
        lost += min(Int(step) - 1, 1000)
        lastFrame = frame
    }

    public mutating func decoded(seconds: Double) { shown += 1; decodeTotal += seconds }
    public mutating func dropped() { lost += 1 }

    /// `bytes` — лічильник бібліотеки, може перейти через нуль.
    public mutating func snapshot(now: Double, rttMs: Int?, bytes: UInt32) -> StreamStats {
        var stats = StreamStats()
        let span = now - since
        if span > 0 {
            stats.fps = Double(shown) / span
            if let lastBytes { stats.mbps = Double(bytes &- lastBytes) * 8 / span / 1_000_000 }
        }
        if shown + lost > 0 { stats.lossPercent = Double(lost) / Double(shown + lost) * 100 }
        if shown > 0 { stats.decodeMs = decodeTotal / Double(shown) * 1000 }
        stats.rttMs = rttMs
        (shown, lost, decodeTotal, since, lastBytes) = (0, 0, 0, now, bytes)
        return stats
    }
}
