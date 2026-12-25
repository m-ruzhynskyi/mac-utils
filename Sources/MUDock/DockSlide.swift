import CoreGraphics
import Foundation

/// Плавный выезд и уход панели: 0 — за краем, 1 — на месте. Развернуть движение можно в любой момент: оно продолжается
/// с того же места, без рывка. Без системы: проверяется тестами.
package struct DockSlide: Equatable {
    package static let duration: TimeInterval = 0.22
    /// Курсор ушёл — панель ждёт: быстрый возврат её не дёргает.
    package static let hideDelay: TimeInterval = 0.25

    package private(set) var progress: Double
    package private(set) var isShown: Bool

    package init(isShown: Bool = false) { self.isShown = isShown; progress = isShown ? 1 : 0 }

    package var isMoving: Bool { progress != (isShown ? 1 : 0) }

    package mutating func set(_ shown: Bool) { isShown = shown }
    package mutating func finish() { progress = isShown ? 1 : 0 }

    package mutating func step(_ time: TimeInterval) {
        // Кадр задержался (занят главный поток) — не перескакиваем полпути.
        let part = min(max(time, 0), 1.0 / 30) / Self.duration
        progress = isShown ? min(1, progress + part) : max(0, progress - part)
    }

    /// Симметричный ease-in-out: на развороте положение совпадает.
    package var eased: Double { progress * progress * (3 - 2 * progress) }

    /// Сдвиг содержимого к краю экрана (координаты Cocoa).
    package func offset(size: CGSize, placement: DockPlacement) -> CGPoint {
        let away = CGFloat(1 - eased)
        switch placement {
        case .left: return CGPoint(x: -away * (size.width + DockMetrics.gap), y: 0)
        case .right: return CGPoint(x: away * (size.width + DockMetrics.gap), y: 0)
        case .bottom, .none: return CGPoint(x: 0, y: -away * (size.height + DockMetrics.gap))
        }
    }
}
