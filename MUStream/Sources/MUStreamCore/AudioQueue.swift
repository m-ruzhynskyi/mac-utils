/// Черга звуку між мережею і навушниками. Накопичилося забагато — старе викидається: краще клац, ніж звук, що відстає.
public struct AudioQueue: Sendable {
    private var buffer: [Float]
    private var head = 0
    public private(set) var count = 0
    private let channels: Int, limit: Int, target: Int, prebuffer: Int
    private var priming = true

    /// `target` — скільки лишати після викидання, `limit` — межа; у кадрах (семпл на кожен канал).
    public init(channels: Int, prebuffer: Int, target: Int, limit: Int) {
        self.channels = channels
        self.prebuffer = prebuffer * channels
        self.target = target * channels
        self.limit = limit * channels
        buffer = [Float](repeating: 0, count: limit * channels * 2)
    }

    public var frames: Int { count / channels }

    public mutating func push(_ samples: UnsafeBufferPointer<Float>) {
        guard samples.count <= buffer.count else { return }
        if count + samples.count > limit { discard(max(0, count + samples.count - target)) }
        var tail = (head + count) % buffer.count
        for s in samples {
            buffer[tail] = s
            tail += 1
            if tail == buffer.count { tail = 0 }
        }
        count += samples.count
    }

    /// Заповнює весь `out`; бракує — тиша, і знову невеликий запас перед відтворенням.
    public mutating func pull(into out: UnsafeMutableBufferPointer<Float>) {
        if priming, count < prebuffer { out.update(repeating: 0); return }
        priming = false
        let n = min(out.count, count)
        for i in 0..<n {
            out[i] = buffer[head]
            head += 1
            if head == buffer.count { head = 0 }
        }
        count -= n
        if n < out.count {
            for i in n..<out.count { out[i] = 0 }
            priming = true
        }
    }

    private mutating func discard(_ n: Int) {
        let n = min(n - n % channels, count)
        head = (head + n) % buffer.count
        count -= n
    }
}
