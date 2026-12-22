import CoreGraphics

/// Точка у вікні → точка на екрані ПК.
public struct PointerMapper: Equatable, Sendable {
    /// Прямокутник картинки у вікні (пропорції ПК — чи показаної області — збережено).
    public let video: CGRect
    /// Показана частина потоку в пікселях ПК: обрізка (етап 0 — лише вікно програми) або весь потік.
    public let source: CGRect
    /// Обрізано: миша йде в пікселях потоку, а не в точках вікна.
    public let isCropped: Bool
    public let stream: CGSize

    /// `pixelsPerPoint` — масштаб екрана: краї картинки стають на межі пікселів (без пів пікселя, що розмазує кожен рядок).
    /// Відхилення пропорцій менше пікселя картинка просто заповнює. `crop` — область потоку (пікселі ПК), яку показати;
    /// поза потоком чи порожня — показується весь потік.
    public init(view: CGSize, stream: CGSize, pixelsPerPoint: CGFloat = 0, crop: CGRect? = nil) {
        self.stream = stream
        let whole = CGRect(origin: .zero, size: stream)
        let part = crop.flatMap { StreamCrop.clamp($0, stream: stream) }
        (source, isCropped) = part.map { ($0, true) } ?? (whole, false)
        let shown = source.size
        guard view.width > 0, view.height > 0, shown.width > 0, shown.height > 0 else { video = .zero; return }
        let scale = min(view.width / shown.width, view.height / shown.height)
        let size = CGSize(width: shown.width * scale, height: shown.height * scale)
        let rect = CGRect(x: (view.width - size.width) / 2, y: (view.height - size.height) / 2, width: size.width, height: size.height)
        guard pixelsPerPoint > 0 else { video = rect; return }
        func snap(_ v: CGFloat) -> CGFloat { (v * pixelsPerPoint).rounded() / pixelsPerPoint }
        let (minX, minY) = (max(snap(rect.minX), 0), max(snap(rect.minY), 0))
        let (maxX, maxY) = (min(snap(rect.maxX), view.width), min(snap(rect.maxY), view.height))
        video = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Увесь кадр потоку в координатах вікна: показана область лягає рівно на `video`, решта — за її межами (обрізається).
    public var streamFrame: CGRect {
        guard source.width > 0, source.height > 0 else { return video }
        let sx = video.width / source.width, sy = video.height / source.height
        return CGRect(x: video.minX - source.minX * sx, y: video.minY - source.minY * sy, width: stream.width * sx, height: stream.height * sy)
    }

    public struct Position: Equatable, Sendable { public let x, y, width, height: Int16 }

    /// Точка у вікні → піксель картинки ПК (`stream` — роздільність потоку). Поза картинкою — nil (чорні смуги).
    public func streamPoint(_ p: CGPoint, stream: CGSize) -> StreamPoint? {
        guard video.width > 0, video.height > 0, p.x >= video.minX, p.x <= video.maxX, p.y >= video.minY, p.y <= video.maxY else { return nil }
        let src = isCropped ? source : CGRect(origin: .zero, size: stream)
        let x = Int((src.minX + (p.x - video.minX) / video.width * src.width).rounded(.down))
        let y = Int((src.minY + (p.y - video.minY) / video.height * src.height).rounded(.down))
        return StreamPoint(x: min(x, Int(src.maxX) - 1), y: min(y, Int(src.maxY) - 1))
    }

    /// Початок координат угорі ліворуч. Поза картинкою — притиснуто до краю. Без обрізки — у точках картинки (ПК
    /// розтягує їх на свій екран); з обрізкою — у пікселях потоку, щоб клацання в кутах області влучали в її пікселі.
    public func position(_ p: CGPoint) -> Position? {
        guard video.width >= 2, video.height >= 2 else { return nil }
        guard isCropped else {
            let w = min(video.width, 32767).rounded(), h = min(video.height, 32767).rounded()
            let x = ((p.x - video.minX) / video.width * w).rounded(), y = ((p.y - video.minY) / video.height * h).rounded()
            return Position(x: Int16(min(max(x, 0), w - 1)), y: Int16(min(max(y, 0), h - 1)), width: Int16(w), height: Int16(h))
        }
        func pixel(_ v: CGFloat, _ start: CGFloat, _ length: CGFloat, _ from: CGFloat, _ size: CGFloat) -> CGFloat {
            let f = min(max((v - start) / length, 0), 1)
            return min(max((from + f * size).rounded(.down), from), from + size - 1)
        }
        let w = min(stream.width, 32767), h = min(stream.height, 32767)
        let x = pixel(p.x, video.minX, video.width, source.minX, source.width), y = pixel(p.y, video.minY, video.height, source.minY, source.height)
        return Position(x: Int16(min(x, w - 1)), y: Int16(min(y, h - 1)), width: Int16(w), height: Int16(h))
    }

    public func contains(_ p: CGPoint) -> Bool { video.contains(p) }
}

/// Прокрутка → одиниці Windows (120 — одна поділка колеса). Дробова решта накопичується, щоб повільний рух не губився.
public struct ScrollAccumulator: Sendable {
    private var restX = 0.0, restY = 0.0
    /// Скільки точок трекпада — одна поділка.
    static let pointsPerNotch = 40.0

    public init() {}

    public mutating func add(dx: Double, dy: Double, precise: Bool) -> (x: Int16, y: Int16) {
        // Звичайне колесо: macOS прискорює його сама, тож не більше поділки за подію (як у Moonlight).
        let scale = precise ? 120 / Self.pointsPerNotch : 120
        let limit = precise ? 1200.0 : 120.0
        func step(_ delta: Double, _ rest: inout Double) -> Int16 {
            guard delta.isFinite, delta != 0 else { return 0 }
            if rest * delta < 0 { rest = 0 }
            let total = min(max(delta * scale, -limit), limit) + rest
            let whole = total.rounded(.towardZero)
            rest = total - whole
            return Int16(whole)
        }
        // Горизонталь: у Windows додатне — праворуч, у macOS — ліворуч.
        return (step(-dx, &restX), step(dy, &restY))
    }
}
