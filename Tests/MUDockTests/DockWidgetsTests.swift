import CoreGraphics
import MUCore
import XCTest
@testable import MUDock

final class DockWidgetsTests: XCTestCase {
    private func state(_ length: CGFloat, items: Int = 3, placement: DockPlacement = .bottom, trash: DockTrashState? = .empty) -> DockPanelState {
        var state = DockPanelState(displayID: 1, items: (0..<items).map { DockItem(pid: pid_t($0 + 1), name: "A\($0)", windows: [], isActive: false) }, isCovered: false, placement: placement, trash: trash)
        state.widgets = DockWidgetSpan(length: length, revision: 1)
        return state
    }
    private let visible = CGRect(x: 0, y: 0, width: 1200, height: 800)

    func testWidgetsTakeRoomFromIcons() {
        XCTAssertEqual(DockMetrics.fit(state(0), visible: visible).iconSize, state(0).iconSize)
        XCTAssertLessThan(DockMetrics.fit(state(700, items: 20), visible: visible).shown, DockMetrics.fit(state(0, items: 20), visible: visible).shown)
    }

    func testStripStandsBeforeTrash() {
        let panel = CGRect(x: 100, y: 10, width: 600, height: 70)
        let bare = DockMetrics.widgets(state(200, trash: nil), iconSize: 48, panel: panel), before = DockMetrics.widgets(state(200), iconSize: 48, panel: panel)
        XCTAssertEqual(bare.maxX, panel.maxX - DockMetrics.padding)
        XCTAssertEqual(before.maxX, bare.maxX - 48 - DockMetrics.spacing)
        XCTAssertEqual(before.width, 200)
    }

    /// Сбоку полоса тоже забирает место у программ и стоит перед корзиной (внизу столбика).
    func testSidePanelLeavesRoomForWidgets() {
        for placement in [DockPlacement.left, .right] {
            let bare = state(0, items: 20, placement: placement), full = state(300, items: 20, placement: placement)
            XCTAssertLessThan(DockMetrics.fit(full, visible: visible).shown, DockMetrics.fit(bare, visible: visible).shown)
            let panel = CGRect(x: 10, y: 50, width: 68, height: 700), strip = DockMetrics.widgets(full, iconSize: 48, panel: panel)
            XCTAssertEqual(strip.height, 300)
            XCTAssertEqual(strip.minY, panel.minY + DockMetrics.padding + 48 + DockMetrics.dots + DockMetrics.spacing)
            XCTAssertTrue(panel.contains(strip))
        }
    }

    /// Без «Универсального доступа» свёрнутое окно плитки — не закрытое (W6).
    func testKnownWindowIsAwayNotClosed() throws {
        func entry(_ id: Int, _ pid: Int) throws -> CGWindowEntry {
            try XCTUnwrap(CGWindowEntry(info: ["kCGWindowLayer": 0, "kCGWindowOwnerPID": Int32(pid), "kCGWindowNumber": UInt32(id),
                                               "kCGWindowBounds": CGRect(x: 0, y: 0, width: 500, height: 400).dictionaryRepresentation]))
        }
        let shown = DockWindow(id: 1, pid: 10, frame: .zero)
        let all = DockWidgetWindows.adding([try entry(1, 10), try entry(2, 10), try entry(3, 99)], to: [shown], apps: [10])
        XCTAssertEqual(all.map(\.id), [1, 2])
        XCTAssertEqual(all.map(\.isAway), [false, true])
    }

    /// Окна «Скрытого экрана» и его программ в виджеты не попадают (D9).
    func testHiddenScreenIsNotOffered() {
        let displays = [DockDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800)), DockDisplay(id: 2, frame: CGRect(x: 1000, y: 0, width: 1000, height: 800))]
        func window(_ id: CGWindowID, _ pid: pid_t, _ x: CGFloat) -> DockWindow { DockWindow(id: id, pid: pid, frame: CGRect(x: x, y: 0, width: 500, height: 500)) }
        let windows = [window(1, 10, 0), window(2, 20, 1100), window(3, 20, 0), window(4, 30, 0), window(5, 40, 1100), window(6, 40, 0)]
        let open = DockWidgetWindows.open(windows, displays: displays, hidden: [2]) { $0 == 30 ? true : $0 == 40 ? nil : false }
        XCTAssertEqual(open.map(\.id), [1, 3])
        XCTAssertEqual(DockWidgetWindows.open(windows, displays: displays, hidden: []) { _ in true }.count, 6)
    }
}
