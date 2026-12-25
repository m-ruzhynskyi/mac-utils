import AppKit
import XCTest
@testable import MUDock

/// Закрепление отдельно для монитора.
final class DockPinScopeTests: XCTestCase {
    private let mac = DockPlace(display: "MAC", space: DockSpaceKey(uuid: "1", display: "MAC"))
    private let mac2 = DockPlace(display: "MAC", space: DockSpaceKey(uuid: "2", display: "MAC"))
    private let pad = DockPlace(display: "PAD", space: DockSpaceKey(uuid: "3", display: "PAD"))
    private let new = DockPlace(display: "NEW", space: DockSpaceKey(uuid: "4", display: "NEW"))

    private func settings(_ ids: String...) -> DockSettings {
        var value = DockSettings()
        value.pins = ids.map { DockPin(bundleID: $0) }
        return value
    }

    /// Где видна программа: Mac (два Space), iPad, новый монитор.
    private func seen(_ value: DockSettings, _ id: String = "s") -> [Bool] { [mac, mac2, pad, new].map { value.pinned(at: $0).contains(id) } }
    private func info(_ value: DockSettings, _ place: DockPlace) -> DockPinInfo? { value.pinInfo("s", at: place) }

    /// Safari закреплён на MacBook, а на iPad — нет: двумя путями.
    func testOnlyOnOneDisplay() {
        var value = settings("a", "s", "b")
        XCTAssertEqual(info(value, mac), DockPinInfo(scope: .everywhere))
        value.pin("s", .display, at: mac)
        XCTAssertEqual(seen(value), [true, true, false, false])
        XCTAssertEqual(info(value, mac), DockPinInfo(scope: .display))
        XCTAssertNil(info(value, pad))
        XCTAssertEqual(value.pinned(at: mac), ["a", "s", "b"], "место в порядке прежнее")

        value = settings("a", "s", "b")
        value.unpin("s", .display, at: pad)
        XCTAssertEqual(seen(value), [true, true, false, true], "остальные мониторы, и новый тоже, не задеты")
        XCTAssertEqual(info(value, mac), DockPinInfo(scope: .display, hasOthers: true))
        value.pin("s", .display, at: pad)
        XCTAssertEqual(value.pins, settings("a", "s", "b").pins, "вернули — снова на всех")
    }

    func testSeveralDisplays() {
        var value = settings()
        value.pin("s", .display, at: mac)
        value.pin("s", .display, at: mac)
        value.pin("s", .display, at: pad)
        XCTAssertEqual(value.pins.count, 2)
        XCTAssertEqual(seen(value), [true, true, true, false])
        XCTAssertEqual(info(value, pad), DockPinInfo(scope: .display, hasOthers: true))
        value.unpin("s", .display, at: pad)
        XCTAssertEqual(seen(value), [true, true, false, false])
        value.pin("s", .everywhere, at: pad)
        XCTAssertEqual(value.pins, [DockPin(bundleID: "s")])
        value.unpin("s", .everywhere, at: mac)
        XCTAssertEqual(value.pins, [])
    }

    func testSpaceAndDisplay() {
        var value = settings("s")
        value.pin("s", .space, at: mac)
        XCTAssertEqual(seen(value), [true, false, false, false])
        XCTAssertEqual(info(value, mac), DockPinInfo(scope: .space))
        value.pin("s", .display, at: pad)
        XCTAssertEqual(seen(value), [true, false, true, false])
        XCTAssertEqual(info(value, mac), DockPinInfo(scope: .space, hasOthers: true))
        value.pin("s", .display, at: mac2)
        XCTAssertEqual(seen(value), [true, true, true, false], "Space вошёл в монитор")
        XCTAssertEqual(value.pins.count, 2)
        value.pin("s", .space, at: mac)
        XCTAssertEqual(seen(value), [true, false, true, false])
        value.unpin("s", .space, at: mac)
        XCTAssertEqual(seen(value), [false, false, true, false])

        value = settings("s")
        value.unpin("s", .display, at: pad)
        value.pin("s", .space, at: mac)
        XCTAssertEqual(seen(value), [true, false, false, true], "на других мониторах осталось")
    }

    /// Записи прежней сборки: всё «на всех» и в Space — на своих местах.
    func testOldRecordsAreKept() throws {
        let old = #"{"pins":[{"bundleID":"com.apple.finder"},{"bundleID":"s"},{"bundleID":"w","space":{"uuid":"1","display":"MAC"}}]}"#
        let value = try JSONDecoder().decode(DockSettings.self, from: Data(old.utf8))
        XCTAssertEqual(seen(value), [true, true, true, true])
        XCTAssertEqual(seen(value, "w"), [true, false, false, false])
        var changed = value
        changed.unpin("s", .display, at: pad)
        changed.pin("x", .display, at: pad)
        XCTAssertEqual(try JSONDecoder().decode(DockSettings.self, from: JSONEncoder().encode(changed)), changed)
        // Монитор отключали надолго: закрепления монитора не устаревают.
        changed.expire(spaces: [DockSpaceKey(uuid: "1", display: "MAC")], displays: ["MAC"], now: Date(timeIntervalSinceNow: 90 * 24 * 3600))
        XCTAssertEqual(seen(changed), [true, true, false, true])
        XCTAssertTrue(changed.pinned(at: pad).contains("x"))
    }

    /// Тянули на iPad — на MacBook ничего не поменялось, кроме общего порядка.
    func testDragActsOnItsDisplay() {
        func item(_ id: String, _ value: DockSettings, _ place: DockPlace) -> DockItem {
            let pin = value.pinInfo(id, at: place)
            var item = DockItem(pid: 5, bundleID: id, name: "", windows: [], isActive: false, isPinned: pin != nil)
            item.pin = pin
            return item
        }
        func drag(_ id: String, _ target: DockDropTarget, _ value: DockSettings, _ place: DockPlace) -> DockSettings {
            DockDrag.apply(target, item(id, value, place), items: value.pinned(at: place).map { item($0, value, place) }, place: place, to: value)
        }
        var value = drag("s", .remove, settings("a", "s", "b"), pad)
        XCTAssertEqual(value.pinned(at: pad), ["a", "b"])
        XCTAssertEqual(value.pinned(at: mac), ["a", "s", "b"])
        value = drag("n", .pin(1), value, pad)
        XCTAssertEqual(value.pinned(at: pad), ["a", "n", "b"])
        XCTAssertEqual(value.pinned(at: mac), ["a", "s", "b"])
        value = drag("b", .pin(0), value, pad)
        XCTAssertEqual(value.pinned(at: pad), ["b", "a", "n"])
        XCTAssertEqual(value.pinned(at: mac), ["b", "a", "s"], "порядок общий")

        value = settings("a")
        value.pin("s", .space, at: mac)
        value = drag("s", .remove, value, mac)
        XCTAssertEqual(value.pins, settings("a").pins)
    }

    func testComposerUsesDisplay() {
        let displays = [DockDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), uuid: "MAC"),
                        DockDisplay(id: 2, frame: CGRect(x: 1000, y: 0, width: 1000, height: 800), uuid: "PAD")]
        var value = settings("a")
        value.pin("s", .display, at: pad)
        func ids(_ value: DockSettings) -> [[String?]] { DockComposer.panels(windows: [], apps: [], displays: displays, settings: value).map { $0.items.map(\.bundleID) } }
        XCTAssertEqual(ids(value), [["a"], ["a", "s"]])
        value.perDisplay = false
        XCTAssertEqual(ids(value), [["a", "s"]], "одна панель на все мониторы ничего не теряет")
    }
}
