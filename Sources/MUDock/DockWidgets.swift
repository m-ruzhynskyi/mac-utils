import AppKit
import MUCore
import SwiftUI

/// Сколько места на панели занимают виджеты. Меняется `revision` — панель перерисовывается.
package struct DockWidgetSpan: Equatable, Sendable {
    /// Вдоль панели, вместе с просветами между виджетами; 0 — виджетов нет, панель такая же, как без них.
    package let length: CGFloat
    package let revision: Int
    /// Сторона значка, при которой виджеты и программы помещаются вместе; крупнее значки не становятся.
    package let iconSize: CGFloat
    /// Больше этого полоса не занимает: что не вошло, не показано.
    package let limit: CGFloat
    package static let none = DockWidgetSpan(length: 0, revision: 0)
    package var isEmpty: Bool { length <= 0 }
    /// Место вместе с просветом до соседа.
    var room: CGFloat { isEmpty ? 0 : length + DockMetrics.spacing }

    package init(length: CGFloat, revision: Int, iconSize: CGFloat = .infinity, limit: CGFloat = .infinity) {
        self.length = length; self.revision = revision; self.iconSize = iconSize; self.limit = limit
    }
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
    /// Как в `DockWidgetSpan`; nil — выбранный размер.
    package let iconSize: CGFloat?
    package let limit: CGFloat

    package init(display: CGDirectDisplayID, frame: CGRect, panel: CGRect, visible: CGRect, placement: DockPlacement, isShown: Bool, iconSize: CGFloat? = nil, limit: CGFloat = .infinity) {
        self.iconSize = iconSize; self.limit = limit
        self.display = display; self.frame = frame; self.panel = panel; self.visible = visible; self.placement = placement; self.isShown = isShown
    }
}

/// Виджеты между программами и концом панели («Фоновые», корзина): `hasTrash` — там что-то есть. Панель о них знает только это: сами виджеты — в папке `Widgets`.
@MainActor
package protocol DockWidgets: AnyObject {
    func span(display: CGDirectDisplayID, placement: DockPlacement, iconSize: CGFloat, hasTrash: Bool, limit: CGFloat) -> DockWidgetSpan
    /// `baseSize` и `limit` — из `DockWidgetSpan`, `iconSize` — сторона значка на этой панели сейчас.
    func view(display: CGDirectDisplayID, placement: DockPlacement, baseSize: CGFloat, iconSize: CGFloat, hasTrash: Bool, limit: CGFloat, hidesTips: Bool) -> AnyView
    /// После каждого опроса и движения курсора. Панели нет на экране — `isShown` false.
    func update(_ strips: [DockWidgetStrip], cursor: CGPoint)
    /// Открыта карточка виджета этой панели: автоскрытие ждёт.
    var busyDisplay: CGDirectDisplayID? { get }
    /// Рядом открывают другую карточку.
    func closeCard()
    /// Свои окна виджетов: из трансляции их убирают всегда, даже если панель зрителям видна.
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

/// Убранные с экрана окна. Подключает приложение: как именно их прячут, Dock не знает.
@MainActor
package struct DockParking {
    package enum Failure: Equatable { case noAccess, notHere, failed }

    /// Убранные окна и места, где они стояли (координаты CG).
    package var homes: @MainActor () -> [CGWindowID: CGRect] = { [:] }
    package var park: @MainActor (CGWindowID, pid_t) async -> Failure? = { _, _ in .failed }
    package var unpark: @MainActor (CGWindowID) -> Void = { _ in }
    /// Вернуть сейчас нельзя: программу прячет включённый «Скрытый экран».
    package var isHeld: @MainActor (CGWindowID) -> Bool = { _ in false }
    /// Дисплей, на котором они стоят. На нём ничего тайного нет, в отличие от «Скрытого экрана».
    package var isDisplay: (CGDirectDisplayID) -> Bool = { _ in false }

    package nonisolated init() {}
}

package enum DockWidgetWindows {
    /// Убранное окно для Dock — как свёрнутое, на своём прежнем месте.
    package static func settingAside(_ homes: [CGWindowID: CGRect], in windows: [DockWindow]) -> [DockWindow] {
        guard !homes.isEmpty else { return windows }
        return windows.map { window in homes[window.id].map { DockWindow(id: window.id, pid: window.pid, frame: $0, isAway: true) } ?? window }
    }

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
    /// Длина панели вместе с просветами до краёв экрана; `count` — мест под программы, вместе с «+N».
    package static func length(count: Int, iconSize: CGFloat, state: DockPanelState, widgets: CGFloat) -> CGFloat {
        let slots = CGFloat(count + state.tail), extra = state.placement.isVertical ? dots : 0
        return 2 * (padding + gap) + (state.spaceNumber == nil ? 0 : number + spacing) + slots * (iconSize + extra) + max(0, slots - 1) * spacing
            + (widgets > 0 ? widgets + spacing : 0)
    }

    /// Программ, которым место есть всегда: дальше уступают виджеты.
    package static let minItems = 3

    /// Полоса виджетов для этой панели. Тесно — виджеты уменьшаются вместе со значками, а не вытесняют программы; тесно и при
    /// самых мелких — последние виджеты не показываем: за экран панель не выходит.
    package static func widgets(_ state: DockPanelState, visible: CGRect, span: (_ iconSize: CGFloat, _ limit: CGFloat) -> DockWidgetSpan) -> DockWidgetSpan {
        let room = state.placement.isVertical ? visible.height : visible.width, count = state.items.count
        func fits(_ span: DockWidgetSpan, _ size: CGFloat) -> Bool { length(count: count, iconSize: size, state: state, widgets: span.length) <= room }
        let full = span(state.iconSize, .infinity)
        if full.isEmpty || fits(full, state.iconSize) { return full }
        let small = span(minIconSize, .infinity)
        guard fits(small, minIconSize) else {
            let kept = min(count, minItems + 1)
            return span(minIconSize, max(0, room - length(count: kept, iconSize: minIconSize, state: state, widgets: 0) - spacing))
        }
        var best = small, low = minIconSize, high = state.iconSize
        while high - low > 1 {
            let middle = ((low + high) / 2).rounded(.down), next = span(middle, .infinity)
            if fits(next, middle) { (best, low) = (next, middle) } else { high = middle }
        }
        return best
    }

    /// Полоса виджетов: перед «Фоновыми» и корзиной или в самом конце панели (координаты Cocoa).
    package static func widgets(_ state: DockPanelState, iconSize: CGFloat, panel: CGRect) -> CGRect {
        let length = state.widgets.length, isVertical = state.placement.isVertical
        let after = padding + CGFloat(state.tail) * (iconSize + (isVertical ? dots : 0) + spacing)
        return isVertical ? CGRect(x: panel.minX, y: panel.minY + after, width: panel.width, height: length)
            : CGRect(x: panel.maxX - after - length, y: panel.minY, width: length, height: panel.height)
    }
}
