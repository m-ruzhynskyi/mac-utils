import Foundation
import CoreGraphics

package enum DockEdge: String, Sendable {
    case bottom, left, right
}

/// Док: рамка панели значков (глобальные координаты, y вниз), край экрана, автоскрытие.
package struct WinterDockInfo: Equatable, Sendable {
    package var frame: CGRect?
    package var edge: DockEdge
    package var autohide: Bool
    package init(frame: CGRect?, edge: DockEdge = .bottom, autohide: Bool = false) {
        self.frame = frame; self.edge = edge; self.autohide = autohide
    }

    /// Кромка для сугроба на этом экране, nil — сугроба на Доке нет (сбоку, скрывается, рамка неизвестна или сомнительна).
    package func driftEdge(on screen: CGRect) -> CGRect? {
        guard edge == .bottom, !autohide, let f = frame else { return nil }
        // Рамка должна лежать внизу этого экрана и быть правдоподобной: при сомнении сугроба нет (ТЗ 8).
        guard f.width >= 60, f.height >= 24, f.height <= 200,
              f.minX >= screen.minX - 1, f.maxX <= screen.maxX + 1,
              f.maxY <= screen.maxY + 1, f.maxY >= screen.maxY - 40 else { return nil }
        return f
    }
}

package protocol WinterDockSource: AnyObject {
    func dock() -> WinterDockInfo
}
