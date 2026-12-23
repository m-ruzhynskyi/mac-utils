import AppKit
import SwiftUI

/// Куда ведущий перетащил плашку: монитор, середина и верхний край долями его рабочей области — переживает смену
/// разрешения и масштаба. Плашка растёт от этого места и за край не выходит.
package struct ShareBarPlace: Codable, Equatable {
    package var screen: String
    package var x: Double
    package var y: Double

    package init(screen: String, x: Double, y: Double) {
        self.screen = screen
        self.x = x
        self.y = y
    }

    package init(screen: String, frame: NSRect, area: NSRect) {
        self.init(screen: screen, x: (frame.midX - area.minX) / area.width, y: (area.maxY - frame.maxY) / area.height)
    }

    /// Обычное место: сверху по центру.
    package static func standard(screen: String, area: NSRect) -> ShareBarPlace { ShareBarPlace(screen: screen, x: 0.5, y: 8 / area.height) }

    package func frame(size: NSSize, area: NSRect) -> NSRect {
        Self.clamped(NSRect(x: (area.minX + x * area.width - size.width / 2).rounded(), y: (area.maxY - y * area.height - size.height).rounded(),
                            width: size.width, height: size.height), in: area)
    }

    /// Не помещается целиком — видны левый и верхний края.
    package static func clamped(_ frame: NSRect, in area: NSRect) -> NSRect {
        var frame = frame
        frame.origin.x = max(min(frame.minX, area.maxX - frame.width), area.minX)
        frame.origin.y = min(max(frame.minY, area.minY), area.maxY - frame.height)
        return frame
    }

    /// Испорченная запись — как будто её нет.
    package static func decode(_ data: Data?) -> ShareBarPlace? {
        guard let data, let place = try? JSONDecoder().decode(ShareBarPlace.self, from: data),
              (0...1).contains(place.x), (0...1).contains(place.y) else { return nil }
        return place
    }

    /// Постоянный ключ монитора: номер после переподключения бывает другим.
    package static func key(_ screen: NSScreen) -> String {
        guard let id = screen.displayID else { return "" }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "display-\(id)" }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

/// Плашку взяли мышью: где был курсор и где стояло окно.
package struct ShareBarDrag {
    package let mouse: NSPoint
    package let frame: NSRect

    package init(mouse: NSPoint, frame: NSRect) {
        self.mouse = mouse
        self.frame = frame
    }

    package func place(mouse now: NSPoint, screen: String, area: NSRect) -> ShareBarPlace {
        let moved = frame.offsetBy(dx: now.x - mouse.x, dy: now.y - mouse.y)
        return ShareBarPlace(screen: screen, frame: ShareBarPlace.clamped(moved, in: area), area: area)
    }
}

/// Пустое место и подписи плашки тянут окно; кнопки лежат выше и нажимаются как обычно.
struct ShareBarDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { ShareBar.shared.dragBegan(at: NSEvent.mouseLocation) }
        override func mouseDragged(with event: NSEvent) { ShareBar.shared.dragMoved(to: NSEvent.mouseLocation) }
        override func mouseUp(with event: NSEvent) { ShareBar.shared.dragEnded() }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}
