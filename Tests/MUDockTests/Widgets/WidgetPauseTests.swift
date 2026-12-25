import AppKit
import SwiftUI
import XCTest
@testable import MUDock

/// Виджеты и пауза опроса: экран заблокировали — полос нет, а программы лишний раз не читаются.
@MainActor
final class WidgetPauseTests: XCTestCase {
    private final class Widgets: DockWidgets {
        var onUpdate: ([DockWidgetStrip]) -> Void = { _ in }
        var busyDisplay: CGDirectDisplayID? { nil }
        var windowNumbers: Set<Int> { [] }
        func closeCard() {}
        func span(display: CGDirectDisplayID, placement: DockPlacement, iconSize: CGFloat, hasTrash: Bool, limit: CGFloat) -> DockWidgetSpan { .none }
        func view(display: CGDirectDisplayID, placement: DockPlacement, baseSize: CGFloat, iconSize: CGFloat, hasTrash: Bool, limit: CGFloat, hidesTips: Bool) -> AnyView { AnyView(EmptyView()) }
        func update(_ strips: [DockWidgetStrip], cursor: CGPoint) { onUpdate(strips) }
    }

    private func controller(_ apps: DockAppList) throws -> DockController {
        let suite = "dock-widget-pause-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let controller = DockController(store: DockSettingsStore(defaults), trash: DockTrash(state: { .empty }, open: {}, recycle: { _ in }), apps: apps, input: { 0 })
        controller.isScreenLocked = { false }
        return controller
    }

    /// Виджеты в ответ на остановку просят перерисовку: опрос уже стоит, программы не перечитываются.
    func testLockStopsWidgetsLast() throws {
        var reads = 0
        let controller = try controller(DockAppList { reads += 1; return [] }), widgets = Widgets()
        controller.widgets = widgets
        controller.start()
        defer { controller.stop() }
        var last: [DockWidgetStrip]?, polls: [TimeInterval?] = []
        widgets.onUpdate = { [weak controller] in
            last = $0
            polls.append(controller?.pollInterval)
            controller?.widgetsChanged()
        }
        let before = reads
        controller.pause(.locked, true)
        XCTAssertEqual(last, [])
        XCTAssertEqual(polls, [nil])
        XCTAssertEqual(reads, before)
        widgets.onUpdate = { last = $0 }
        last = nil
        controller.pause(.locked, false)
        XCTAssertNotNil(last, "после разблокировки виджеты снова получают полосы")
    }

    /// Окна для мини-окон — из общего списка программ: каждую секунду систему о всех программах не спрашиваем.
    func testWindowsUseSharedAppList() throws {
        var reads = 0
        let controller = try controller(DockAppList { reads += 1; return [] })
        controller.start()
        defer { controller.stop() }
        let before = reads
        for _ in 0..<5 { _ = controller.widgetWindows() }
        XCTAssertEqual(reads, before)
    }
}
