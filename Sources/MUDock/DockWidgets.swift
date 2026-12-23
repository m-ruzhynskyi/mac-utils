import AppKit
import MUCore
import SwiftUI

/// Сколько места на панели занимают виджеты. Меняется `revision` — панель перерисовывается.
package struct DockWidgetSpan: Equatable, Sendable {
    /// Вдоль панели, вместе с просветами между виджетами; 0 — виджетов нет, панель такая же, как без них.
    package let length: CGFloat
    package let revision: Int
    package static let none = DockWidgetSpan(length: 0, revision: 0)
    package var isEmpty: Bool { length <= 0 }
    /// Место вместе с просветом до соседа.
    var room: CGFloat { isEmpty ? 0 : length + DockMetrics.spacing }

    package init(length: CGFloat, revision: Int) { self.length = length; self.revision = revision }
}

/// Полоса виджетов одной панели: где она на экране и видна ли.
package struct DockWidgetStrip: Equatable, Sendable {
    package let display: CGDirectDisplayID
    /// Координаты Cocoa.
    package let frame: CGRect
    package let panel: CGRect
    package let visible: CGRect
    package let placement: DockPlacement
    package let isShown: Bool

    package init(display: CGDirectDisplayID, frame: CGRect, panel: CGRect, visible: CGRect, placement: DockPlacement, isShown: Bool) {
        self.display = display; self.frame = frame; self.panel = panel; self.visible = visible; self.placement = placement; self.isShown = isShown
    }
}

/// Виджеты между программами и корзиной. Панель о них знает только это: сами виджеты — в папке `Widgets`.
@MainActor
package protocol DockWidgets: AnyObject {
    func span(display: CGDirectDisplayID, placement: DockPlacement, iconSize: CGFloat, hasTrash: Bool) -> DockWidgetSpan
    /// `iconSize` — сторона значка на этой панели сейчас: в тесноте она меньше выбранной.
    func view(display: CGDirectDisplayID, placement: DockPlacement, baseSize: CGFloat, iconSize: CGFloat, hasTrash: Bool, hidesTips: Bool) -> AnyView
    /// После каждого опроса и движения курсора. Панели нет на экране — `isShown` false.
    func update(_ strips: [DockWidgetStrip], cursor: CGPoint)
    /// Открыта карточка виджета этой панели: автоскрытие ждёт.
    var busyDisplay: CGDirectDisplayID? { get }
    /// Свои окна виджетов: из трансляции их убирают вместе с панелью.
    var windowNumbers: Set<Int> { get }
}

/// Чужое окно, которое можно показать в виджете.
package struct DockWidgetWindow: Equatable, Sendable, Identifiable {
    package let id: CGWindowID
    package let pid: pid_t
    package let bundleID: String
    package let appName: String
    package let title: String
    /// Координаты CG.
    package let frame: CGRect
    /// На видимом сейчас Space и не свёрнуто.
    package let isOnScreen: Bool

    package init(id: CGWindowID, pid: pid_t, bundleID: String, appName: String, title: String, frame: CGRect, isOnScreen: Bool) {
        self.id = id; self.pid = pid; self.bundleID = bundleID; self.appName = appName; self.title = title; self.frame = frame; self.isOnScreen = isOnScreen
    }
}

package enum DockWidgetWindows {
    /// Без «Универсального доступа» свёрнутые окна и окна скрытых программ в список не попадают. Окно плитки, которое ещё
    /// существует, — не закрыто, а только не видно (W6).
    package static func adding(_ known: [CGWindowEntry], to windows: [DockWindow], apps: Set<pid_t>) -> [DockWindow] {
        let ids = Set(windows.map(\.id))
        return windows + known.filter { !ids.contains($0.id) && apps.contains($0.pid) }.map { DockWindow(id: $0.id, pid: $0.pid, frame: $0.frame, isAway: true) }
    }

    /// Окна «Скрытого экрана» виджетам не отдаём (D9): ни те, что на его дисплее, ни остальные окна выбранной в нём программы;
    /// выбрана ли она, неизвестно — тоже.
    package static func open(_ windows: [DockWindow], displays: [DockDisplay], hidden: Set<CGDirectDisplayID>, isChosen: (pid_t) -> Bool?) -> [DockWindow] {
        guard !hidden.isEmpty else { return windows }
        let concealed = windows.filter { DockComposer.display(of: $0.frame, in: displays).map(hidden.contains) ?? false }
        let ids = Set(concealed.map(\.id))
        let secret = Set(concealed.map(\.pid) + windows.map(\.pid).filter { isChosen($0) == true }).filter { isChosen($0) ?? true }
        return windows.filter { !ids.contains($0.id) && !secret.contains($0.pid) }
    }
}

extension DockMetrics {
    /// Полоса виджетов: перед корзиной или в самом конце панели (координаты Cocoa).
    package static func widgets(_ state: DockPanelState, iconSize: CGFloat, panel: CGRect) -> CGRect {
        let length = state.widgets.length, isVertical = state.placement.isVertical
        let after = padding + (state.trash == nil ? 0 : iconSize + (isVertical ? dots : 0) + spacing)
        return isVertical ? CGRect(x: panel.minX, y: panel.minY + after, width: panel.width, height: length)
            : CGRect(x: panel.maxX - after - length, y: panel.minY, width: length, height: panel.height)
    }
}
