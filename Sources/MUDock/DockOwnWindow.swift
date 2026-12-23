import AppKit
import MUCore

/// Обычное окно самого Mac Utils: редактор, просмотр трансляции, настройки. Себя через Accessibility не спрашиваем.
package struct DockOwnWindow: Equatable, Sendable {
    package let id: CGWindowID
    package let title: String
    /// Координаты CG.
    package let frame: CGRect
    package let isMinimized: Bool

    package init(id: CGWindowID, title: String, frame: CGRect, isMinimized: Bool) {
        self.id = id; self.title = title; self.frame = frame; self.isMinimized = isMinimized
    }
}

/// Кого показывать: всех, у кого есть обычное окно, даже если значка в системном Dock нет.
package enum DockEligible {
    /// `hasWindow` — у программы есть видимое окно нулевого слоя (для своих — обычное).
    package static func isCandidate(_ policy: NSApplication.ActivationPolicy, isOwn: Bool, hasWindow: Bool) -> Bool {
        if isOwn { return hasWindow }
        switch policy {
        case .regular: return true
        // Без значка: чаще всего это оверлеи и служебные окна, поэтому ещё нужно подтверждение Accessibility.
        case .accessory: return hasWindow
        default: return false
        }
    }

    /// Записи WindowServer без служебных окон Mac Utils (оверлеи, панели).
    package static func entries(_ all: [CGWindowEntry], own pid: pid_t, windows: [DockOwnWindow]) -> [CGWindowEntry] {
        let ids = Set(windows.map(\.id))
        return all.filter { $0.pid != pid || ids.contains($0.id) }
    }
}
