import AppKit
import MUCore
import XCTest
@testable import MUDock

final class DockComposerTests: XCTestCase {
    private let main = DockDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1710, height: 1107))
    private let side = DockDisplay(id: 2, frame: CGRect(x: 1710, y: -200, width: 2560, height: 1440))
    private let apps = [
        DockApp(pid: 30, name: "Editor", launched: Date(timeIntervalSince1970: 100)),
        DockApp(pid: 10, name: "Browser", launched: Date(timeIntervalSince1970: 200)),
        DockApp(pid: 20, name: "Chat", launched: Date(timeIntervalSince1970: 300)),
    ]

    /// Без закреплённых: только открытые программы.
    private var plain: DockSettings { var s = DockSettings(); s.showsPins = false; return s }

    private func window(_ id: CGWindowID, _ pid: pid_t, _ x: CGFloat, _ y: CGFloat = 100, _ w: CGFloat = 800, _ h: CGFloat = 600) -> DockWindow {
        DockWindow(id: id, pid: pid, frame: CGRect(x: x, y: y, width: w, height: h))
    }

    private func panels(_ windows: [DockWindow], active: CGWindowID? = nil) -> [DockPanelState] {
        DockComposer.panels(windows: windows, apps: apps, displays: [main, side], settings: plain, activeWindow: active)
    }

    func testEachDisplayShowsOnlyItsOwnAppsAndCounts() {
        let result = panels([window(1, 10, 100), window(2, 10, 200), window(3, 10, 2000), window(4, 20, 2100)], active: 2)
        XCTAssertEqual(result.map(\.displayID), [1, 2])
        func item(_ index: Int, _ windows: [CGWindowID], isActive: Bool) -> DockItem {
            var item = DockItem(pid: apps[index].pid, name: apps[index].name, windows: windows, isActive: isActive)
            item.launched = apps[index].launched
            return item
        }
        XCTAssertEqual(result[0].items, [item(1, [1, 2], isActive: true)])
        XCTAssertEqual(result[1].items, [item(1, [3], isActive: false), item(2, [4], isActive: false)])
    }

    func testWindowBelongsToDisplayWithLargerPart() {
        XCTAssertEqual(DockComposer.display(of: CGRect(x: 1210, y: 100, width: 800, height: 600), in: [main, side]), 1)
        XCTAssertEqual(DockComposer.display(of: CGRect(x: 1510, y: 100, width: 800, height: 600), in: [main, side]), 2)
        XCTAssertNil(DockComposer.display(of: CGRect(x: -5000, y: 0, width: 800, height: 600), in: [main, side]))
    }

    func testOrderIsLaunchOrderNotWindowOrder() {
        let first = panels([window(1, 20, 0), window(2, 10, 0), window(3, 30, 0)])[0].items.map(\.pid)
        let second = panels([window(3, 30, 0), window(1, 20, 0), window(2, 10, 0)], active: 1)[0].items.map(\.pid)
        XCTAssertEqual(first, [30, 10, 20])
        XCTAssertEqual(first, second)
    }

    func testHiddenDisplayHasNoPanelAndItsAppsAreNowhere() {
        let virtual = DockDisplay(id: 9, frame: CGRect(x: 4270, y: 0, width: 1440, height: 900))
        // У Chat окно и на скрытом, и на обычном экране: его не должно быть нигде.
        let result = DockComposer.panels(windows: [window(1, 20, 4300), window(2, 20, 100), window(3, 10, 100)], apps: apps,
                                         displays: [main, side, virtual], settings: plain, hidden: [9])
        XCTAssertEqual(result.map(\.displayID), [1, 2])
        XCTAssertEqual(result.flatMap { $0.items.map(\.pid) }, [10])
    }

    func testUnknownProcessesAndEmptyDisplay() {
        let result = panels([window(1, 99, 100)])
        XCTAssertEqual(result.map(\.items.count), [0, 0])
    }

    func testCoveredOnlyWhenWindowFillsWholeDisplay() {
        let full = DockWindow(id: 1, pid: 10, frame: side.frame)
        let zoomed = DockWindow(id: 2, pid: 20, frame: CGRect(x: 0, y: 37, width: 1710, height: 1070))
        XCTAssertEqual(panels([full, zoomed]).map(\.isCovered), [false, true])
    }

    /// D9: программа не выбрана в «Скрытом экране» — видна только с обычными окнами; выбрана или неизвестно — нигде.
    func testHiddenDisplayRespectsChoice() {
        let virtual = DockDisplay(id: 9, frame: CGRect(x: 4270, y: 0, width: 1440, height: 900))
        func items(_ chosen: [pid_t: Bool], _ windows: [DockWindow]) -> [[CGWindowID]] {
            DockComposer.panels(windows: windows, apps: apps, displays: [main, virtual], settings: plain, hidden: [9], chosen: chosen)
                .flatMap { $0.items.map(\.windows) }
        }
        let both = [window(1, 20, 4300), window(2, 20, 100)]
        XCTAssertEqual(items([20: false], both), [[2]])
        XCTAssertEqual(items([20: true], both), [])
        XCTAssertEqual(items([:], both), [])
        XCTAssertEqual(items([20: false], [window(1, 20, 4300)]), [], "других окон нет — программы в панели нет")
    }

    func testAwayWindowsGoLastAndNeverCover() {
        let away = DockWindow(id: 5, pid: 10, frame: main.frame, isAway: true)
        let state = panels([away, window(1, 10, 100), window(2, 10, 200)])[0]
        XCTAssertEqual(state.items.map(\.windows), [[1, 2, 5]])
        XCTAssertFalse(state.isCovered)
    }

    func testMetrics() {
        func state(_ count: Int, _ placement: DockPlacement = .bottom, number: Int? = nil) -> DockPanelState {
            DockPanelState(displayID: 1, items: (0..<count).map { DockItem(pid: pid_t($0 + 1), name: "", windows: [], isActive: false) },
                           isCovered: false, placement: placement, spaceNumber: number)
        }
        let screen = CGRect(x: 0, y: 0, width: 1710, height: 1070)
        XCTAssertTrue(DockMetrics.fit(state(5), visible: screen) == (44, 5))
        // 38 программ на 1710 pt: мельче, но все; 60 — уже 32 pt и часть под «+N».
        let small = DockMetrics.fit(state(38), visible: screen)
        XCTAssertLessThan(small.iconSize, 44)
        XCTAssertEqual(small.shown, 38)
        XCTAssertTrue(DockMetrics.fit(state(60), visible: screen) == (32, 41))
        XCTAssertLessThan(DockMetrics.fit(state(60, number: 1), visible: screen).shown, 41, "номеру Space тоже нужно место")
        XCTAssertLessThan(DockMetrics.fit(state(38, .left), visible: screen).shown, 38, "сбоку места меньше")
        // Системный Dock виден (70 pt снизу) — панель над ним.
        let size = CGSize(width: 300, height: 70), visible = CGRect(x: 1710, y: 70, width: 2560, height: 1340)
        XCTAssertEqual(DockMetrics.frame(size: size, visible: visible, placement: .bottom).origin, CGPoint(x: 2840, y: 76))
        XCTAssertEqual(DockMetrics.frame(size: size, visible: visible, placement: .left).origin, CGPoint(x: 1716, y: 705))
        XCTAssertEqual(DockMetrics.frame(size: size, visible: visible, placement: .right).origin, CGPoint(x: 3964, y: 705))
        let panel = CGRect(x: 100, y: 200, width: 70, height: 400)
        XCTAssertEqual(DockMetrics.iconCenter(1, iconSize: 44, state: state(3, .left), panel: panel), CGPoint(x: 170, y: 600 - 10 - 58 - 22))
        XCTAssertEqual(DockMetrics.iconCenter(1, iconSize: 44, state: state(3, .right), panel: panel).x, 100)
        XCTAssertEqual(DockMetrics.iconCenter(0, iconSize: 44, state: state(3, number: 2), panel: panel), CGPoint(x: 100 + 10 + 28 + 22, y: 600))
    }

    @MainActor
    func testPanelNeverTakesFocus() {
        let panel = DockPanel()
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        let visible = CGRect(x: 0, y: 0, width: 1710, height: 1070)
        let items = (1...60).map { DockItem(pid: pid_t($0), name: "\($0)", windows: [CGWindowID($0)], isActive: false) }
        panel.update(DockPanelState(displayID: 1, items: items, isCovered: false), visible: visible, actions: DockPanelActions(icon: { _ in NSImage() }))
        XCTAssertGreaterThan(panel.frame.width, 800)
        XCTAssertTrue(visible.contains(panel.frame), "\(panel.frame)")
        panel.setShown(false)
        XCTAssertFalse(panel.isVisible)
    }

    /// Убранное мини-окном: программа остаётся на панели своего экрана, окно — как свёрнутое.
    func testParkedWindowLooksPutAway() {
        let displays = [DockDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800)), DockDisplay(id: 9, frame: CGRect(x: 1000, y: 760, width: 1000, height: 800))]
        let parked = DockWindow(id: 5, pid: 7, frame: CGRect(x: 1100, y: 800, width: 400, height: 300)), home = CGRect(x: 100, y: 40, width: 400, height: 300)
        let windows = DockWidgetWindows.settingAside([5: home], in: [parked])
        XCTAssertEqual([windows[0].frame], [home])
        XCTAssertTrue(windows[0].isAway)
        let app = DockApp(pid: 7, name: "A", bundleID: "a.b")
        let panels = DockComposer.panels(windows: windows, apps: [app], displays: displays, hidden: [9])
        XCTAssertEqual(panels.map(\.displayID), [1])
        XCTAssertEqual(panels[0].items.first { $0.pid == 7 }?.windows, [5])
    }
}
