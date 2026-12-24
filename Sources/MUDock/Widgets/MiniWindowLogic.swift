import CoreGraphics
import Foundation
import IOSurface

/// Какое окно показывать (W5). Своё закрыли, а программа открыла новое (окно звонка) — берём его сами. Давно открытое соседнее
/// окно за новое не выдаём; подходят несколько — спрашиваем человека.
package enum MiniWindowMatch: Equatable {
    case found(DockWidgetWindow)
    case ambiguous
    case missing

    /// `siblings` — окна программы, которые были открыты вместе с нашим; `taken` — окна других плиток; `size` — каким было наше.
    package static func find(_ config: MiniWindowConfig, in windows: [DockWidgetWindow], siblings: Set<CGWindowID> = [], taken: Set<CGWindowID> = [],
                             size: CGSize? = nil) -> MiniWindowMatch {
        let own = windows.filter { $0.bundleID == config.bundleID }
        if let same = own.first(where: { $0.id == config.windowID && $0.pid == config.pid }) { return .found(same) }
        let free = own.filter { !taken.contains($0.id) }, fresh = free.filter { !siblings.contains($0.id) }
        let titled = config.title.isEmpty ? [] : fresh.filter { $0.title == config.title }
        if titled.count == 1 { return .found(titled[0]) }
        // У программы одно окно, и оно новое: спрашивать не о чем.
        if free.count == 1, fresh.count == 1 { return .found(fresh[0]) }
        let isLike = { (window: DockWidgetWindow) in isSameSize(window.frame.size, size) }
        let alike = titled.isEmpty ? fresh.filter { isSameTitle($0.title, config.title) || isLike($0) } : titled.filter(isLike)
        if alike.count == 1 { return .found(alike[0]) }
        return titled.isEmpty && alike.isEmpty ? .missing : .ambiguous
    }

    /// Те же слова: номер и время в заголовке у каждого звонка свои.
    private static func isSameTitle(_ a: String, _ b: String) -> Bool {
        let (a, b) = (a.lowercased().filter(\.isLetter), b.lowercased().filter(\.isLetter))
        return !a.isEmpty && a == b
    }

    private static func isSameSize(_ a: CGSize, _ b: CGSize?) -> Bool {
        guard let b, b.width > 0, b.height > 0 else { return false }
        return abs(a.width - b.width) <= b.width * 0.15 && abs(a.height - b.height) <= b.height * 0.15
    }
}

/// Что и в каком размере захватывать: только выбранная часть, не крупнее самой себя (W3).
package struct MiniWindowPlan: Equatable {
    /// В точках окна, начало вверху слева.
    package let source: CGRect
    package let width: Int
    package let height: Int
    package let fps: Int
    /// Кадр нужен только для сравнения.
    package let isWatch: Bool

    package init(window: CGSize, crop: CGRect, target: CGSize, scale: CGFloat, isSmooth: Bool, isWatch: Bool = false) {
        source = Self.source(crop, of: window)
        let ratio = min(1, min(target.width / max(source.width, 1), target.height / max(source.height, 1)))
        width = max(2, Int((source.width * ratio * scale).rounded()))
        height = max(2, Int((source.height * ratio * scale).rounded()))
        // Следим дважды в секунду: при одном кадре мигающий курсор ввода выглядел бы то постоянным, то пропавшим.
        fps = isWatch ? 2 : isSmooth ? 15 : 1
        self.isWatch = isWatch
    }

    /// Целые точки: у области с дробным началом macOS оставляет справа пустую полосу, до 5 % ширины.
    package static func source(_ crop: CGRect, of window: CGSize) -> CGRect {
        let whole = CGRect(origin: .zero, size: window)
        let left = (crop.minX * window.width).rounded(), top = (crop.minY * window.height).rounded()
        let part = CGRect(x: left, y: top, width: (crop.maxX * window.width).rounded() - left, height: (crop.maxY * window.height).rounded() - top).intersection(whole)
        return part.isNull || part.width < 1 || part.height < 1 ? whole : part
    }

    /// Область, за которой следят: мелко, но так, чтобы была видна одна сменившаяся цифра.
    package static func watching(_ area: CGRect, of window: CGSize) -> MiniWindowPlan {
        MiniWindowPlan(window: window, crop: area, target: CGSize(width: 240, height: 160), scale: 2, isSmooth: false, isWatch: true)
    }
}

/// Отпечаток кадра: средняя яркость по клеткам. Только в памяти; самих кадров не хранит (W10).
package enum MiniWindowPrint {
    package static let columns = 24, rows = 16
    /// Меньше — шум масштабирования.
    package static let threshold = 3

    package static func of(_ surface: IOSurface) -> [UInt8] {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        return of(surface.baseAddress, width: surface.width, height: surface.height, bytesPerRow: surface.bytesPerRow)
    }

    /// BGRA, 8 бит на канал.
    package static func of(_ base: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int) -> [UInt8] {
        guard width > 0, height > 0 else { return [] }
        // Для крупной картинки хватает каждой второй-третьей точки.
        let step = max(1, Int((Double(width * height) / 60_000).squareRoot().rounded(.up)))
        var sums = [Int](repeating: 0, count: columns * rows), counts = sums
        for y in stride(from: 0, to: height, by: step) {
            let line = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self), row = y * rows / height * columns
            for x in stride(from: 0, to: width, by: step) {
                let cell = row + x * columns / width
                sums[cell] += (Int(line[x * 4]) + 2 * Int(line[x * 4 + 1]) + Int(line[x * 4 + 2])) / 4
                counts[cell] += 1
            }
        }
        return zip(sums, counts).map { $1 == 0 ? 0 : UInt8($0 / $1) }
    }

    package static func isChanged(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        guard old.count == new.count else { return false }
        return zip(old, new).contains { abs(Int($0) - Int($1)) >= threshold }
    }
}

/// «Картинка замерла» (W7). «Изменилась» считает `WatchDetector`.
package struct MiniWindowSignal: Equatable {
    package static let frozenAfter: TimeInterval = 10
    /// Одно изменение — это открыли меню; «менялась» — когда их несколько подряд.
    package static let movingChanges = 3

    package let kind: MiniWindowConfig.Signal
    package private(set) var isOn = false
    private var lastChange: TimeInterval?
    private var changes = 0

    package init(_ kind: MiniWindowConfig.Signal) { self.kind = kind }

    /// Картинка изменилась.
    package mutating func change(now: TimeInterval) {
        if let lastChange, now - lastChange < Self.frozenAfter { changes += 1 } else { changes = 1 }
        lastChange = now
    }

    /// `isVisible` false — окно в другом Space, свёрнуто, закрыто другим или плитка не захватывается: тишина ничего не значит.
    package mutating func tick(now: TimeInterval, isVisible: Bool, isWatched: Bool) {
        guard isVisible else { (lastChange, changes) = (nil, 0); return }
        guard let last = lastChange, now - last >= Self.frozenAfter else { return }
        if kind == .frozen, changes >= Self.movingChanges, !isWatched { isOn = true }
        (lastChange, changes) = (nil, 0)
    }

    package mutating func clear() { isOn = false }
}

/// Размеры плитки на панели. Вдоль панели — от выбранного размера значка, поперёк — от нынешнего: в тесноте значки меньше.
package enum MiniWindowMetrics {
    package static let aspects: ClosedRange<CGFloat> = 0.05...20
    /// Короче не делаем: в плитку трудно попасть, а значки состояния не помещаются.
    package static let shortest: CGFloat = 0.6

    /// Длина — по пропорциям картинки, чтобы не было полей; размер задаёт самую большую. Узкой полосе в «Большом» место есть с запасом.
    package static func length(_ config: MiniWindowConfig, iconSize: CGFloat, isVertical: Bool) -> CGFloat {
        let most = length(config.size, iconSize: iconSize, isVertical: isVertical)
        guard let aspect = config.aspect else { return most }
        let wanted = iconSize * (isVertical ? 1 / aspect : aspect)
        return min(max(wanted, iconSize * shortest), config.size == .large ? most * 1.5 : most).rounded()
    }

    package static func length(_ size: MiniWindowConfig.Size, iconSize: CGFloat, isVertical: Bool) -> CGFloat {
        let ratio: CGFloat
        switch size {
        case .small: ratio = isVertical ? 0.7 : 1.4
        case .medium: ratio = isVertical ? 1 : 2
        case .large: ratio = isVertical ? 1.5 : 3
        }
        return (iconSize * ratio).rounded()
    }
}

/// Окно целиком закрыто другим: перестало рисовать не потому, что замерло.
package enum MiniWindowCover {
    /// `ids` и `frames` — видимые окна спереди назад.
    package static func isCovered(_ id: CGWindowID, in windows: [(id: CGWindowID, frame: CGRect)]) -> Bool {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return true }
        return windows[..<index].contains { $0.frame.contains(windows[index].frame) }
    }
}

/// Перетаскивание рамки за углы, сторон нет (W1). Доли окна.
package enum MiniWindowCrop {
    package static let minSide: CGFloat = 0.05
    package enum Corner: CaseIterable, Sendable { case topLeft, topRight, bottomLeft, bottomRight }

    package static func drag(_ crop: CGRect, _ corner: Corner, to point: CGPoint) -> CGRect {
        var (left, right, top, bottom) = (crop.minX, crop.maxX, crop.minY, crop.maxY)
        let x = min(max(point.x, 0), 1), y = min(max(point.y, 0), 1)
        if corner == .topLeft || corner == .bottomLeft { left = min(x, right - minSide) } else { right = max(x, left + minSide) }
        if corner == .topLeft || corner == .topRight { top = min(y, bottom - minSide) } else { bottom = max(y, top + minSide) }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// Обведённое мышью — в долях окна. nil — клик без рамки. Слишком маленькое расширяем до наименьшего, не выходя за окно.
    package static func area(from a: CGPoint, to b: CGPoint, in size: CGSize) -> CGRect? {
        guard size.width > 0, size.height > 0, max(abs(a.x - b.x), abs(a.y - b.y)) >= 4 else { return nil }
        func side(_ a: CGFloat, _ b: CGFloat, _ length: CGFloat) -> (CGFloat, CGFloat) {
            let low = min(max(min(a, b) / length, 0), 1), high = min(max(max(a, b) / length, 0), 1)
            guard high - low < minSide else { return (low, high - low) }
            return (min(max(0, (low + high - minSide) / 2), 1 - minSide), minSide)
        }
        let (x, width) = side(a.x, b.x, size.width), (y, height) = side(a.y, b.y, size.height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    package static func move(_ crop: CGRect, by offset: CGSize) -> CGRect {
        CGRect(x: min(max(crop.minX + offset.width, 0), 1 - crop.width), y: min(max(crop.minY + offset.height, 0), 1 - crop.height),
               width: crop.width, height: crop.height)
    }
}
