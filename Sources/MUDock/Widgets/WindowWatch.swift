import Foundation
import IOSurface

/// Отпечаток области, за которой следят: средний цвет по мелкой сетке. Только в памяти (W10); кадр по нему не восстановить.
package enum WatchPrint {
    package static let columns = 48, rows = 32
    /// Меньше — сглаживание букв и сжатие цвета, а не новая цифра.
    package static let threshold = 8

    package static func of(_ surface: IOSurface) -> [UInt8] {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        return of(surface.baseAddress, width: surface.width, height: surface.height, bytesPerRow: surface.bytesPerRow)
    }

    /// BGRA, 8 бит на канал: три числа на клетку, чтобы увидеть и смену цвета при той же яркости.
    package static func of(_ base: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int) -> [UInt8] {
        guard width > 0, height > 0 else { return [] }
        var sums = [Int](repeating: 0, count: columns * rows * 3), counts = [Int](repeating: 0, count: columns * rows)
        for y in 0..<height {
            let line = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self), row = y * rows / height * columns
            for x in 0..<width {
                let cell = row + x * columns / width
                for channel in 0..<3 { sums[cell * 3 + channel] += Int(line[x * 4 + channel]) }
                counts[cell] += 1
            }
        }
        return sums.indices.map { counts[$0 / 3] == 0 ? 0 : UInt8(sums[$0] / counts[$0 / 3]) }
    }

    /// Клетки, которые отличаются.
    package static func changed(_ old: [UInt8], _ new: [UInt8]) -> Set<Int> {
        guard old.count == new.count else { return [] }
        return Set(old.indices.filter { abs(Int(old[$0]) - Int(new[$0])) >= threshold }.map { $0 / 3 })
    }
}

/// Изменилась ли область на самом деле. Мигание, постоянное движение и работу самого человека пропускает.
package struct WatchDetector {
    /// Новое состояние должно продержаться столько: мигнуло и вернулось — не в счёт.
    package static let holds: TimeInterval = 2
    /// Первые секунды смотрим, что движется само.
    package static let learns: TimeInterval = 10
    /// Столько смен за это время — клетка движется сама.
    package static let noisyChanges = 3
    /// После переезда на другой экран и смены размера буквы рисуются чуть иначе.
    package static let settles: TimeInterval = 3

    package private(set) var isOn = false
    /// Где изменилось: для «Не реагировать на это место».
    package private(set) var place: Set<Int> = []
    /// Места, которые просили не замечать.
    package var ignored: Set<Int>
    private var base: [UInt8] = []
    private var last: [UInt8] = []
    private var counts: [Int: Int] = [:]
    private var noise: Set<Int>?
    private var startedAt: TimeInterval?
    private var since: TimeInterval?
    private var settlesUntil: TimeInterval = 0

    package init(ignored: Set<Int> = []) { self.ignored = ignored }

    package mutating func frame(_ print: [UInt8], now: TimeInterval) {
        guard !print.isEmpty else { return }
        if startedAt == nil { startedAt = now }
        if last.count == print.count, noise == nil {
            for cell in WatchPrint.changed(last, print) { counts[cell, default: 0] += 1 }
        }
        last = print
        if base.count != print.count || now < settlesUntil && !isOn { base = print }
        // Вернулось к прежнему между двумя проверками.
        if since != nil, difference.isEmpty { since = nil }
    }

    /// Раз в секунду. `isWatched` — человек сейчас в этом окне: всё, что меняется, он видит сам.
    package mutating func tick(now: TimeInterval, isWatched: Bool) {
        if noise == nil, let startedAt, now - startedAt >= Self.learns { noise = Set(counts.filter { $0.value >= Self.noisyChanges }.keys) }
        if isWatched { return clear() }
        guard noise != nil, !isOn else { return }
        let now = now, place = difference
        guard !place.isEmpty else { since = nil; return }
        let since = since ?? now
        self.since = since
        if now - since >= Self.holds { (isOn, self.place) = (true, place) }
    }

    /// Просмотрено: нынешний вид — новая точка отсчёта.
    package mutating func clear() { (isOn, place, base, since) = (false, [], last, nil) }

    /// Закрытое окно открылось снова: это тоже перемена (входящий звонок).
    package mutating func appear() { (isOn, place) = (true, []) }

    /// Окно закрыли: его отпечатков не держим. Красное, которое ещё не видели, остаётся.
    package mutating func forget() {
        let (wasOn, ignored) = (isOn, ignored)
        self = WatchDetector(ignored: ignored)
        isOn = wasOn
    }

    /// Окно переехало или сменило размер: перемены первых секунд — не от программы. Красное остаётся.
    package mutating func settle(now: TimeInterval) {
        settlesUntil = now + Self.settles
        if !isOn { (base, since) = (last, nil) }
    }

    /// Место изменения вместе с соседними клетками: следующая цифра может быть чуть шире.
    package var placeWithEdges: Set<Int> {
        Set(place.flatMap { cell in
            let column = cell % WatchPrint.columns, row = cell / WatchPrint.columns
            return (-1...1).flatMap { dy in (-1...1).compactMap { dx in
                let x = column + dx, y = row + dy
                return (0..<WatchPrint.columns).contains(x) && (0..<WatchPrint.rows).contains(y) ? y * WatchPrint.columns + x : nil
            } }
        })
    }

    private var difference: Set<Int> { WatchPrint.changed(base, last).subtracting(noise ?? []).subtracting(ignored) }
}
