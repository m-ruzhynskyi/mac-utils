import AppKit
import SwiftUI
import XCTest
@testable import MUDock

/// Перестановка значков мышью (A4).
@MainActor
final class DockDragTests: XCTestCase {
    private func pin(_ id: String) -> DockItem { DockItem(pid: nil, bundleID: id, name: id, windows: [], isActive: false, isPinned: true) }
    private func open(_ pid: pid_t, _ id: String?) -> DockItem { DockItem(pid: pid, bundleID: id, name: "", windows: [], isActive: false) }
    private var items: [DockItem] { [pin(DockSettings.finder), pin("a"), pin("b"), open(5, "c"), open(6, "d")] }

    private func check(_ item: DockItem, over index: Int, shift: CGFloat = 0, _ expected: DockDropTarget, _ note: String = "", line: UInt = #line) {
        for placement in [DockPlacement.bottom, .left, .right] {
            let state = DockPanelState(displayID: 1, items: items, isCovered: false, placement: placement)
            let vertical = placement.isVertical
            let panel = CGRect(x: 300, y: 300, width: vertical ? 64 : 300, height: vertical ? 300 : 64)
            let center = DockMetrics.iconCenter(index, iconSize: 44, state: state, panel: panel)
            let cursor = vertical ? CGPoint(x: panel.midX, y: center.y - shift) : CGPoint(x: center.x + shift, y: panel.midY)
            XCTAssertEqual(DockDrag.target(item, at: cursor, iconSize: 44, state: state, panel: panel), expected, "\(placement) \(note)", line: line)
        }
    }

    func testTargets() {
        check(pin("a"), over: 1, .pin(1), "на месте")
        check(pin("a"), over: 2, .pin(2))
        check(pin("b"), over: 1, .pin(1))
        check(pin("b"), over: 0, .pin(1), "Finder остаётся первым")
        check(pin("a"), over: 4, .pin(2), "закреплённые — перед открытыми")
        check(open(5, "c"), over: 3, .none, "своё место")
        check(open(6, "d"), over: 3, .none, "открытые между собой не переставляются")
        check(open(6, "d"), over: 2, shift: 10, .pin(3), "после последней закреплённой")
        check(open(6, "d"), over: 2, shift: -10, .pin(2))
        check(open(6, "d"), over: 0, .pin(1))
        check(pin(DockSettings.finder), over: 2, .none)
        check(open(6, nil), over: 1, .none, "закреплять нечего")
    }

    func testPulledAway() {
        let state = DockPanelState(displayID: 1, items: items, isCovered: false)
        let panel = CGRect(x: 300, y: 0, width: 300, height: 64)
        func target(_ item: DockItem, _ y: CGFloat) -> DockDropTarget {
            DockDrag.target(item, at: CGPoint(x: DockMetrics.iconCenter(1, iconSize: 44, state: state, panel: panel).x, y: y), iconSize: 44, state: state, panel: panel)
        }
        XCTAssertEqual(target(pin("a"), 64 + 60), .remove)
        XCTAssertEqual(target(pin("a"), 64 + 30), .pin(1), "чуть вышел за край — ещё не убираем")
        XCTAssertEqual(target(open(5, "c"), 64 + 60), .none)
        XCTAssertEqual(target(pin(DockSettings.finder), 64 + 60), .none)
    }

    /// Пока тянули, сменился Space, где закреплённых нет: падения и лишних закреплений быть не должно.
    func testNoPinsLeft() {
        let item = DockItem(pid: 1, bundleID: "a", name: "", windows: [], isActive: false, isPinned: true)
        let state = DockPanelState(displayID: 1, items: [], isCovered: false)
        let panel = CGRect(x: 0, y: 6, width: 300, height: 64)
        XCTAssertEqual(DockDrag.target(item, at: CGPoint(x: 100, y: 30), iconSize: 44, state: state, panel: panel), .none)
        let settings = DockSettings()
        XCTAssertEqual(DockDrag.apply(.pin(-1), item, items: [], place: DockPlace(), to: settings), settings)
    }

    /// Второй экземпляр закреплённой на всех программы: перетаскивание не снимает её с других мониторов.
    func testSecondInstanceKeepsPins() {
        var settings = DockSettings()
        settings.pins = [DockPin(bundleID: "a"), DockPin(bundleID: "b")]
        let apps = [DockApp(pid: 1, name: "A", bundleID: "a"), DockApp(pid: 2, name: "A", bundleID: "a")]
        let state = DockComposer.panels(windows: [DockWindow(id: 1, pid: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 200)), DockWindow(id: 2, pid: 2, frame: CGRect(x: 0, y: 0, width: 200, height: 200))],
                                        apps: apps, displays: [DockDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), uuid: "M")], settings: settings)[0]
        let second = state.items[2]
        XCTAssertFalse(second.isPinned)
        XCTAssertEqual(second.pin, DockPinInfo(scope: .everywhere), "меню показывает правду")
        let changed = DockDrag.apply(.pin(0), second, items: state.items, place: state.place, to: settings)
        XCTAssertEqual(Set(changed.pinned(at: DockPlace(display: "S"))), ["a", "b"])
    }

    func testPreview() {
        func ids(_ id: String, _ target: DockDropTarget) -> [String?] { DockDrag.preview(items, id: id, target: target).map(\.bundleID) }
        let f = DockSettings.finder
        XCTAssertEqual(ids("pin-a", .pin(2)), [f, "b", "a", "c", "d"])
        XCTAssertEqual(ids("pid-6", .pin(1)), [f, "d", "a", "b", "c"])
        for target in [DockDropTarget.none, .remove] { XCTAssertEqual(ids("pin-a", target), items.map(\.bundleID)) }
    }

    func testApply() {
        var settings = DockSettings()
        settings.pin("a", .everywhere, at: DockPlace()); settings.pin("b", .everywhere, at: DockPlace())
        let f = DockSettings.finder
        func result(_ item: DockItem, _ target: DockDropTarget) -> [String] {
            DockDrag.apply(target, item, items: items, place: DockPlace(), to: settings).pinned(at: DockPlace(space: nil))
        }
        XCTAssertEqual(result(pin("a"), .pin(2)), [f, "b", "a"])
        XCTAssertEqual(result(pin("b"), .pin(1)), [f, "b", "a"])
        XCTAssertEqual(result(pin("a"), .pin(1)), [f, "a", "b"])
        XCTAssertEqual(result(open(6, "d"), .pin(3)), [f, "a", "b", "d"])
        XCTAssertEqual(result(open(6, "d"), .pin(2)), [f, "a", "d", "b"])
        XCTAssertEqual(result(pin("a"), .remove), [f, "b"])
        XCTAssertEqual(result(open(6, "d"), .none), [f, "a", "b"])
    }

    /// Порядок общий для всех экранов и Space и переживает перезапуск.
    func testOrderIsSharedAndSaved() throws {
        let one = DockSpaceKey(uuid: "1", display: "x"), two = DockSpaceKey(uuid: "2", display: "y")
        var settings = DockSettings()
        settings.pin("a", .everywhere, at: DockPlace()); settings.pin("only2", .space, at: DockPlace(space: two)); settings.pin("b", .everywhere, at: DockPlace()); settings.pin("c", .everywhere, at: DockPlace())
        settings.movePin("c", after: DockSettings.finder, before: "a", at: DockPlace(space: one))
        XCTAssertEqual(settings.pinned(at: DockPlace(space: one)), [DockSettings.finder, "c", "a", "b"])
        XCTAssertEqual(settings.pinned(at: DockPlace(space: two)), [DockSettings.finder, "c", "a", "only2", "b"])
        let name = "dock-drag-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        DockSettingsStore(defaults).save(settings)
        XCTAssertEqual(DockSettingsStore(defaults).load().pins, settings.pins)
        let before = settings
        settings.movePin("нет", after: nil, before: "a", at: DockPlace(space: one))
        XCTAssertEqual(settings, before)
    }

    // MARK: Мышь

    /// Клик остаётся кликом, а перетаскивание им не становится. Окно за экраном, события — только ему.
    func testDragIsNotAClick() throws {
        for placement in [DockPlacement.bottom, .left, .right] { try checkDragIsNotAClick(placement) }
    }

    private func checkDragIsNotAClick(_ placement: DockPlacement) throws {
        var opened = 0, steps: [String] = []
        let panel = DockPanel()
        let state = DockPanelState(displayID: 1, items: [pin("a"), pin("b")], isCovered: false, placement: placement)
        panel.update(state, visible: CGRect(x: -20_000, y: -20_000, width: 1000, height: 700),
                     actions: DockPanelActions(icon: { _ in NSImage() }, open: { _ in opened += 1 }))
        var allowed = true
        panel.onDrag = {
            switch $0 {
            case .began: steps.append("began"); return allowed
            case .moved: steps.append("moved")
            case .ended: steps.append("ended")
            }
            return true
        }
        // Панель должна выехать: спрятанная держит значки за своим краем.
        panel.setShown(true)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        panel.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let center = DockMetrics.iconCenter(0, iconSize: 44, state: state, panel: panel.dockFrame)
        let target = placement.isVertical ? CGPoint(x: panel.dockFrame.midX, y: center.y) : CGPoint(x: center.x, y: panel.dockFrame.midY)
        let start = panel.convertPoint(fromScreen: target)
        XCTAssertFalse(panel.contentView?.hitTest(start) is DockPointerView, "значок под курсором")
        func send(_ type: NSEvent.EventType, dx: CGFloat = 0) throws {
            panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: start.x + dx, y: start.y), modifierFlags: [],
                                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                                                             eventNumber: 0, clickCount: 1, pressure: 1)))
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        try send(.leftMouseDown); try send(.leftMouseDragged, dx: 2); try send(.leftMouseUp, dx: 2)
        XCTAssertEqual(opened, 1, "дрогнувшая рука — клик")
        XCTAssertEqual(steps, [])
        try send(.leftMouseDown); try send(.leftMouseDragged, dx: 9); try send(.leftMouseDragged, dx: 12); try send(.leftMouseUp, dx: 12)
        XCTAssertEqual(steps, ["began", "moved", "moved", "ended"])
        XCTAssertEqual(opened, 1, "отпустили над тем же значком — не клик")
        steps = []; allowed = false
        try send(.leftMouseDown); try send(.leftMouseDragged, dx: 9); try send(.leftMouseDragged, dx: 12); try send(.leftMouseUp, dx: 12)
        XCTAssertEqual(steps, ["began"], "тянуть нечего — больше не спрашиваем")
    }

    func testGhostIsVeiledWhileLive() {
        let ghost = DockGhost()
        var done: (@MainActor () -> Void)?
        ghost.veil = DockVeil(isLive: { true }, hideFromViewers: { done = $0 })
        ghost.show(NSImage(), size: 44, center: CGPoint(x: -20_000, y: -20_000))
        XCTAssertEqual(ghost.alpha, 0)
        done?()
        XCTAssertEqual(ghost.alpha, 1)
        ghost.hide()
    }
}
