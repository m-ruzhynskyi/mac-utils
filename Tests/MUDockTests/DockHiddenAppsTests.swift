import Foundation
import MUCore
import XCTest
@testable import MUDock

/// «Не показывать в Dock»: значка нет ни на одной панели, программа и её закрепления остаются.
final class DockHiddenAppsTests: XCTestCase {
    private let main = DockDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), uuid: "A")
    private let side = DockDisplay(id: 2, frame: CGRect(x: 1000, y: 0, width: 1000, height: 800), uuid: "B")
    private let apps = [DockApp(pid: 10, name: "Torrent", bundleID: "t"), DockApp(pid: 11, name: "Torrent", bundleID: "t"),
                        DockApp(pid: 20, name: "Notes", bundleID: "n"), DockApp(pid: 30, name: "Tool")]

    private func window(_ id: CGWindowID, _ pid: pid_t, _ frame: CGRect) -> DockWindow { DockWindow(id: id, pid: pid, frame: frame) }

    private func panels(_ settings: DockSettings, full: Bool = false) -> [DockPanelState] {
        let small = CGRect(x: 10, y: 10, width: 300, height: 300)
        return DockComposer.panels(windows: [window(1, 10, full ? main.frame : small), window(2, 11, small.offsetBy(dx: 1000, dy: 0)), window(3, 20, small), window(4, 30, small)],
                                   apps: apps, displays: [main, side], settings: settings)
    }

    func testHiddenOnEveryPanelWithEveryInstance() {
        var settings = DockSettings()
        settings.pin("t", .everywhere, at: DockPlace(display: "A"))
        XCTAssertEqual(panels(settings).map { $0.items.filter { $0.bundleID == "t" }.count }, [1, 2])
        settings.setHidden(true, "t")
        XCTAssertEqual(panels(settings).map { $0.items.map(\.bundleID) }, [[DockSettings.finder, "n", nil], [DockSettings.finder]],
                       "остальные, и программа без кода, на месте")
        settings.showsPins = false
        XCTAssertEqual(panels(settings).map { $0.items.map(\.bundleID) }, [["n", nil], []])
    }

    func testFullScreenWindowOfHiddenAppStillCovers() {
        var settings = DockSettings()
        settings.setHidden(true, "t")
        XCTAssertEqual(panels(settings, full: true).map(\.isCovered), [true, false], "панель не вылезает поверх фильма")
    }

    func testReturnsToTheSamePlace() {
        var settings = DockSettings()
        for id in ["a", "t", "b"] { settings.pin(id, .everywhere, at: DockPlace(display: "A")) }
        let before = settings
        settings.setHidden(true, "t")
        settings.setHidden(true, "t")
        XCTAssertEqual(settings.hiddenApps, ["t"], "без повторов")
        XCTAssertEqual(settings.pinned(at: DockPlace(display: "A")), [DockSettings.finder, "a", "b"])
        settings.setHidden(false, "t")
        XCTAssertEqual(settings, before)
    }

    func testSavedAndReadBack() throws {
        var settings = DockSettings()
        settings.setHidden(true, "t")
        XCTAssertEqual(try JSONDecoder().decode(DockSettings.self, from: JSONEncoder().encode(settings)), settings)
        func read(_ json: String) throws -> DockSettings { try JSONDecoder().decode(DockSettings.self, from: Data(json.utf8)) }
        XCTAssertEqual(try read("{}").hiddenApps, [], "запись прежней версии")
        XCTAssertEqual(try read(#"{"hiddenApps":["t",5,"n"],"iconSize":"large"}"#).hiddenApps, ["t", "n"], "повреждённая запись теряется одна")
        XCTAssertEqual(try read(#"{"hiddenApps":"t","iconSize":"large"}"#).iconSize, .large)
        XCTAssertFalse(settings.isHidden(nil))
    }
}
