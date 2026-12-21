import Foundation

/// H.264/HEVC: Annex B (коди початку 00 00 01) → блоки з 4-байтною довжиною, як того чекає VideoToolbox.
public enum AnnexB {
    /// Межі блоків без кодів початку (і без зайвих нулів перед наступним 4-байтним кодом).
    public static func units(_ data: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        var out: [Range<Int>] = [], start = -1, i = 0
        let n = data.count
        func close(at end: Int) {
            guard start >= 0 else { return }
            var e = end
            while e > start, data[e - 1] == 0 { e -= 1 }
            if e > start { out.append(start..<e) }
        }
        while i + 2 < n {
            if data[i + 2] > 1 { i += 3; continue }
            if data[i] == 0, data[i + 1] == 0, data[i + 2] == 1 {
                close(at: i)
                start = i + 3
                i += 3
            } else {
                i += 1
            }
        }
        close(at: n)
        return out
    }

    public static func lengthPrefixed(_ data: UnsafeBufferPointer<UInt8>) -> Data {
        let units = units(data)
        var out = Data(capacity: units.reduce(0) { $0 + $1.count + 4 })
        for unit in units {
            withUnsafeBytes(of: UInt32(unit.count).bigEndian) { out.append(contentsOf: $0) }
            out.append(UnsafeBufferPointer(rebasing: data[unit]))
        }
        return out
    }

    public static func lengthPrefixed(_ data: Data) -> Data {
        data.withUnsafeBytes { lengthPrefixed($0.bindMemory(to: UInt8.self)) }
    }

    public static func split(_ data: Data) -> [Data] {
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            return units(bytes).map { Data(UnsafeBufferPointer(rebasing: bytes[$0])) }
        }
    }
}
