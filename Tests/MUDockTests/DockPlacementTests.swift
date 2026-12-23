import AppKit
import SwiftUI
import XCTest
@testable import MUDock

/// Место панели для каждого монитора.
@MainActor
final class DockPlacementTests: XCTestCase {
    func testDisplayNames() {
        let size = CGSize(width: 1920, height: 1080)
        let list = DockDisplayChoice.list([("m", "Built-in", 0, size), ("b", "DELL", 1920, size), ("a", "DELL", -1920, size)])
        XCTAssertEqual(list.map(\.name), ["DELL (1)", "Built-in", "DELL (2)"], "слева направо, одинаковые — с номером")
        XCTAssertEqual(list.map(\.id), ["a", "m", "b"])
        XCTAssertEqual(list.map(\.isMain), [false, true, false])
    }

    /// Монитор отключили и вернули под другим номером: место помнится по UUID, остальные не задеты.
    func testPlacementSurvivesReconnect() throws {
        let name = "dock-place-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var settings = DockSettings()
        settings.placements["S"] = .right
        settings.placements["T"] = DockPlacement.none
        DockSettingsStore(defaults).save(settings)
        let loaded = DockSettingsStore(defaults).load()
        func panels(_ displays: [(CGDirectDisplayID, String)]) -> [DockPlacement] {
            DockComposer.panels(windows: [], apps: [], displays: displays.map { DockDisplay(id: $0.0, frame: CGRect(x: CGFloat($0.0) * 1000, y: 0, width: 1000, height: 800), uuid: $0.1) },
                                settings: loaded).map(\.placement)
        }
        XCTAssertEqual(panels([(1, "M"), (2, "S"), (3, "T")]), [.bottom, .right])
        XCTAssertEqual(panels([(1, "M")]), [.bottom])
        XCTAssertEqual(panels([(1, "M"), (9, "S")]), [.bottom, .right])
    }

    /// Панель, подпись и выбор окна — внутри экрана и не поверх панели, у любого края и при любом значке.
    func testEverythingStaysOnScreen() {
        let visible = CGRect(x: -1500, y: 200, width: 1440, height: 860)
        let items = (1...60).map { DockItem(pid: $0, name: "", windows: [], isActive: false) }
        for placement in [DockPlacement.left, .right, .bottom] {
            let state = DockPanelState(displayID: 1, items: items, isCovered: false, placement: placement, trash: .full)
            let fit = DockMetrics.fit(state, visible: visible)
            let view = DockPanelView(state: state, fit: fit, actions: DockPanelActions(icon: { _ in NSImage() }))
            let panel = DockMetrics.frame(size: NSHostingView(rootView: view).fittingSize, visible: visible, placement: placement)
            XCTAssertTrue(visible.contains(panel), "\(placement) \(panel)")
            XCTAssertLessThan(fit.shown, items.count)
            for slot in [DockSlot.item(0), .item(fit.shown - 1), .rest(fit.shown), .trash] {
                let anchor = DockMetrics.center(slot, iconSize: fit.iconSize, state: state, panel: panel)
                for size in [CGSize(width: 90, height: 24), CGSize(width: 260, height: 600)] {
                    let frame = CGRect(origin: DockPickerLayout.origin(size: size, anchor: anchor, placement: placement, visible: visible), size: size)
                    XCTAssertTrue(visible.contains(frame), "\(placement) \(slot) \(frame)")
                    XCTAssertFalse(frame.intersects(panel), "\(placement) \(slot)")
                }
            }
        }
    }

    /// Спрятанная боковая панель выезжает от своего края, и сторож системного Dock до него пускает.
    func testSidePanelRevealsAtItsEdge() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        for (placement, x) in [(DockPlacement.left, CGFloat(3)), (.right, 997)] {
            let panel = DockMetrics.frame(size: CGSize(width: 64, height: 400), visible: screen, placement: placement)
            func shown(_ point: CGPoint, was: Bool) -> Bool {
                DockReveal.isShown(tucked: true, wasShown: was, keepsEdge: false, isBusy: false, cursor: point, panel: panel, screen: screen, placement: placement)
            }
            XCTAssertTrue(shown(CGPoint(x: x, y: 400), was: false), "\(placement): курсор там, где его держит сторож")
            XCTAssertFalse(shown(CGPoint(x: x, y: 20), was: false), "не напротив панели")
            XCTAssertFalse(shown(CGPoint(x: 500, y: 3), was: false), "нижний край — не её")
            XCTAssertTrue(shown(CGPoint(x: panel.midX, y: 400), was: true))
            XCTAssertFalse(shown(CGPoint(x: 500, y: 400), was: true))
        }
    }

    /// Место сменили на ходу: та же панель встаёт к новому краю.
    func testPanelMovesAtOnce() {
        let panel = DockPanel(), visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let items = (1...3).map { DockItem(pid: $0, name: "", windows: [], isActive: false) }
        for placement in [DockPlacement.bottom, .left, .right, .bottom] {
            panel.update(DockPanelState(displayID: 1, items: items, isCovered: false, placement: placement), visible: visible,
                         actions: DockPanelActions(icon: { _ in NSImage() }))
            XCTAssertEqual(panel.dockFrame.height > panel.dockFrame.width, placement.isVertical)
            XCTAssertTrue(panel.frame.contains(panel.dockFrame))
            switch placement {
            case .left: XCTAssertEqual(panel.frame.minX, visible.minX)
            case .right: XCTAssertEqual(panel.frame.maxX, visible.maxX)
            default: XCTAssertEqual(panel.frame.minY, visible.minY)
            }
        }
    }
}
