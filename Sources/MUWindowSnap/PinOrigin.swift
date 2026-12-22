import Foundation

/// Чьё окно закреплять: память о программах впереди, без AppKit (проверяется тестами).
package struct PinOrigin {
    package enum Target: Equatable {
        case app(pid_t)
        /// Впереди окно самого Mac Utils: копию своего окна не делаем.
        case ownWindow
        case none
    }

    package let own: pid_t
    /// Последняя обычная чужая программа впереди.
    private(set) var lastApp: pid_t?
    /// Что было впереди перед панелью (или окном инструментов).
    private(set) var beforePanel: Target = .none

    package init(own: pid_t) { self.own = own }

    /// Программа вышла вперёд. Фоновые службы (`isRegular == false`) не считаются: закреплять у них нечего.
    package mutating func activated(_ pid: pid_t, isRegular: Bool) {
        guard pid != own, isRegular else { return }
        lastApp = pid
        beforePanel = .app(pid)
    }

    package mutating func terminated(_ pid: pid_t) {
        if lastApp == pid { lastApp = nil }
        if beforePanel == .app(pid) { beforePanel = .none }
    }

    /// Панель сейчас откроется и сама выйдет вперёд: запомнить, что было до неё.
    package mutating func panelWillOpen(front: pid_t?, ownWindowVisible: Bool) {
        beforePanel = current(front: front, ownWindowVisible: ownWindowVisible)
    }

    /// Из панели — то, что было до неё; по ⌃⌥P и из меню — то, что впереди сейчас.
    package func target(front: pid_t?, ownWindowVisible: Bool, fromPanel: Bool) -> Target {
        fromPanel ? beforePanel : current(front: front, ownWindowVisible: ownWindowVisible)
    }

    /// Панель закрылась, а Mac Utils остался впереди без окон: человек видит окно прежней программы — оно и нужно.
    private func current(front: pid_t?, ownWindowVisible: Bool) -> Target {
        guard let front else { return .none }
        if front != own { return .app(front) }
        if ownWindowVisible { return .ownWindow }
        return lastApp.map { .app($0) } ?? .none
    }
}
