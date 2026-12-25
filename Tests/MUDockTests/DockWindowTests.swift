import AppKit
import MUCore
import XCTest
@testable import MUDock

/// Какое окно поднимает клик, что видит выбор окна и когда перечитываются окна программы.
final class DockWindowTests: XCTestCase {
    private func item(_ windows: [CGWindowID]) -> DockItem { DockItem(pid: 10, name: "Browser", windows: windows, isActive: false) }

    private func entry(_ id: CGWindowID, _ pid: pid_t = 10, x: CGFloat = 0) -> CGWindowEntry {
        CGWindowEntry(info: [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: pid, kCGWindowNumber as String: id,
                             kCGWindowBounds as String: CGRect(x: x, y: 0, width: 400, height: 300).dictionaryRepresentation])!
    }

    private func fact(_ id: CGWindowID, minimized: Bool = false, ordinary: Bool = true) -> DockWindowFact {
        DockWindowFact(id: id, title: "\(id)", frame: CGRect(x: 0, y: 0, width: 400, height: 300), isMinimized: minimized, isOrdinary: ordinary)
    }

    func testKeyEventIsOutsideContent() {
        let records = DockKeyEvent.records(window: 0x1234_5678)
        XCTAssertEqual(records.map { $0[0x08] }, [1, 2])
        for record in records {
            XCTAssertEqual(record.count, 0x100)
            XCTAssertEqual(record[0x04], 0xF8)
            XCTAssertEqual(record[0x3A], 0x10)
            XCTAssertEqual(record[0x3C..<0x40], [0x78, 0x56, 0x34, 0x12])
            record.withUnsafeBytes {
                XCTAssertEqual($0.loadUnaligned(fromByteOffset: 0x10, as: CGPoint.self), CGPoint(x: 300_000, y: 300_000))
                XCTAssertEqual($0.loadUnaligned(fromByteOffset: 0x20, as: CGPoint.self), CGPoint(x: 300_000, y: 300_000))
            }
            XCTAssertTrue(record[0xF8...].allSatisfy { $0 == 0 })
        }
    }

    func testClick() {
        XCTAssertEqual(DockClick.of(item([7]), canRaise: true), .raise(7))
        XCTAssertEqual(DockClick.of(item([7, 8]), canRaise: true), .pick)
        XCTAssertEqual(DockClick.of(item([7, 8]), canRaise: false), .openApp, "без «Универсального доступа» окно не выбрать")
        XCTAssertEqual(DockClick.of(item([]), canRaise: true), .openApp)
        func active(_ windows: [CGWindowID]) -> DockItem { DockItem(pid: 10, name: "", windows: windows, isActive: true) }
        XCTAssertEqual(DockClick.of(active([7]), canRaise: true), .minimize(7), "уже впереди — свернуть")
        XCTAssertEqual(DockClick.of(active([7, 8]), canRaise: true), .pick, "несколько окон — выбор")
        XCTAssertEqual(DockClick.of(active([7]), canRaise: false), .openApp)
        func pin(pid: pid_t?, outside: CGWindowID? = nil, concealed: Bool = false) -> DockItem {
            DockItem(pid: pid, bundleID: "b", name: "Browser", windows: [], outside: outside, isActive: false, isPinned: true, isConcealed: concealed)
        }
        XCTAssertEqual(DockClick.of(pin(pid: 10, outside: 5), canRaise: true), .raise(5))
        XCTAssertEqual(DockClick.of(pin(pid: nil), canRaise: true), .openApp)
        XCTAssertEqual(DockClick.of(pin(pid: nil, concealed: true), canRaise: true), .nothing)
        XCTAssertEqual(DockClick.of(pin(pid: nil, concealed: true), canRaise: false), .nothing)
    }

    /// A8: по номеру, без номеров — по единственной рамке; похожее окно вместо нужного не берём.
    func testMatch() {
        let a = CGRect(x: 0, y: 0, width: 400, height: 300), b = CGRect(x: 2000, y: 0, width: 400, height: 300)
        XCTAssertEqual(DockWindowMatch.index(of: 2, frame: a, in: [(1, a), (2, b)]), 1)
        XCTAssertNil(DockWindowMatch.index(of: 3, frame: a, in: [(1, a), (2, b)]), "окно закрыли: у другого тот же размер, но свой номер")
        XCTAssertEqual(DockWindowMatch.index(of: 2, frame: b, in: [(nil, a), (nil, b)]), 1)
        XCTAssertNil(DockWindowMatch.index(of: 2, frame: a, in: [(nil, a), (nil, a)]))
        XCTAssertNil(DockWindowMatch.index(of: 2, frame: nil, in: [(nil, a)]))
        XCTAssertEqual(DockWindowMatch.only(CGRect(x: 5, y: 0, width: 400, height: 300), in: [entry(1), entry(2, x: 5)]), 2)
        XCTAssertNil(DockWindowMatch.only(CGRect(x: 0, y: 0, width: 400, height: 300), in: [entry(1), entry(2)]))
    }

    func testServiceWindowNeedsTwoMisses() {
        var memory = DockAppMemory()
        memory.update([fact(1), fact(3, ordinary: false)], visible: [1, 2, 3], now: 0)
        XCTAssertFalse(memory.isService(1))
        XCTAssertFalse(memory.isService(2), "новое окно могло ещё не попасть в Accessibility")
        XCTAssertTrue(memory.isService(3))
        memory.update([fact(1)], visible: [1, 2], now: 2)
        XCTAssertTrue(memory.isService(2))
        // Обычное окно в другом Space Accessibility не отдаёт — служебным оно не становится.
        memory.update([], visible: [1], now: 4)
        memory.update([], visible: [1], now: 6)
        XCTAssertFalse(memory.isService(1))
    }

    func testReadsOnlyWhenThereIsAReason() {
        var memory = DockAppMemory()
        XCTAssertTrue(memory.needsRead(visible: [1], now: 0))
        memory.update([fact(1)], visible: [1], now: 0)
        XCTAssertFalse(memory.needsRead(visible: [1], now: 1000), "всё известно — программу не опрашиваем")
        XCTAssertTrue(memory.needsRead(visible: [1, 2], now: 0.1))
        // Неизвестное окно и молчащая программа: паузы растут, но не больше `maxPause`.
        memory.update(nil, visible: [1, 2], now: 1)
        XCTAssertFalse(memory.needsRead(visible: [1, 2], now: 1.5))
        XCTAssertTrue(memory.needsRead(visible: [1, 2], now: 2.1))
        for now in stride(from: 10.0, to: 200, by: 10) { memory.update(nil, visible: [1, 2], now: now) }
        XCTAssertFalse(memory.needsRead(visible: [1, 2], now: 191))
        XCTAssertTrue(memory.needsRead(visible: [1, 2], now: 190 + DockAppMemory.maxPause))
        XCTAssertFalse(memory.isService(2), "программа не ответила — это не повод прятать окно")
    }

    func testAwayWindows() {
        var memory = DockAppMemory()
        memory.update([fact(1), fact(2, minimized: true), fact(3, minimized: true, ordinary: false)], visible: [1], now: 0)
        XCTAssertEqual(memory.away(appHidden: false, visible: [1]).map(\.id), [2])
        XCTAssertEqual(memory.away(appHidden: true, visible: []).map(\.id), [1, 2])
        XCTAssertTrue(memory.needsRead(visible: [1], now: 1.1), "свёрнутое могли закрыть")
    }

    func testSpaceLayout() {
        func space(_ id: Int, _ uuid: String, type: Int = 0) -> [String: Any] { ["id64": NSNumber(value: id), "uuid": uuid, "type": NSNumber(value: type)] }
        let layouts = DockSpaceLayout.parse([
            ["Display Identifier": "A", "Current Space": space(4, "u4"), "Spaces": [space(1, ""), space(9, "full", type: 4), space(4, "u4")]],
            ["Display Identifier": "B", "Current Space": space(9, "full", type: 4), "Spaces": [space(2, "u2"), space(9, "full", type: 4)]],
            ["Display Identifier": "C"],
        ])
        XCTAssertEqual(layouts.map(\.currentID), [4, 9])
        XCTAssertEqual(layouts.map(\.number), [2, nil], "полноэкранные в счёт не идут")
        XCTAssertEqual(layouts[0].all.first, DockSpaceKey(uuid: "", display: "A"), "пустой UUID — отдельное значение на своём экране")
        XCTAssertNil(DockSpaceLayout.of("X", in: layouts))
        let single = DockSpaceLayout.parse([["Display Identifier": "Main", "Current Space": space(1, "u")]])
        XCTAssertEqual(DockSpaceLayout.of("X", in: single)?.currentID, 1, "один набор Space на все экраны")
        XCTAssertEqual(DockSpaceLayout.parse([]), [])
    }

    /// A9: видно ли, что вперёд вышло и окно другого экрана.
    func testMovedOrder() {
        let before = [entry(9, 20), entry(1), entry(8, 30), entry(2)]
        XCTAssertEqual(DockOrder.moved(pid: 10, except: 1, before: before, after: [entry(1), entry(9, 20), entry(8, 30), entry(2)]), 0)
        XCTAssertEqual(DockOrder.moved(pid: 10, except: 1, before: before, after: [entry(1), entry(2), entry(9, 20), entry(8, 30)]), 1)
    }

    func testCardsDoNotJumpWhileOpen() {
        let old = [DockCard(id: 1, title: "a"), DockCard(id: 2, title: "b")]
        let new = [DockCard(id: 3, title: "c"), DockCard(id: 2, title: "b2"), DockCard(id: 1, title: "a")]
        XCTAssertEqual(DockCard.merge(old, new).map(\.title), ["a", "b2", "c"])
        XCTAssertEqual(DockCard.merge(old, [new[1]]).map(\.id), [2])
    }

    func testLayout() {
        XCTAssertEqual(DockPickerLayout(count: 2, width: 1700).columns, 2)
        let many = DockPickerLayout(count: 9, width: 1700)
        XCTAssertEqual([many.columns, many.rows, many.visibleRows], [6, 2, 2])
        XCTAssertEqual(DockPickerLayout(count: 40, width: 1700).visibleRows, DockPickerLayout.maxRows)
        let narrow = DockPickerLayout(count: 5, width: 700)
        XCTAssertLessThanOrEqual(narrow.gridSize.width + 2 * DockPickerLayout.padding, 700)
        XCTAssertEqual(DockPickerLayout(count: 3, width: 1700, isColumn: true).columns, 1)
        XCTAssertEqual(DockPickerLayout(count: 4, width: 1700, isColumn: true).columns, 4)
        let visible = CGRect(x: 1710, y: 0, width: 1000, height: 800), size = CGSize(width: 400, height: 200)
        func origin(_ x: CGFloat, _ y: CGFloat, _ placement: DockPlacement) -> CGPoint {
            DockPickerLayout.origin(size: size, anchor: CGPoint(x: x, y: y), placement: placement, visible: visible)
        }
        XCTAssertEqual(origin(1750, 76, .bottom), CGPoint(x: 1718, y: 84), "не выходит за левый край своего экрана")
        XCTAssertEqual(origin(1790, 400, .left), CGPoint(x: 1798, y: 300))
        XCTAssertEqual(origin(2630, 790, .right), CGPoint(x: 2222, y: 592))
    }

    @MainActor
    /// Клик в своём окне (редактор, настройки) закрывает выбор, клик по самому выбору и панели — нет.
    func testClickInOwnWindowIsOutside() {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        XCTAssertTrue(DockPicker.isOutside(window))
        XCTAssertTrue(DockPicker.isOutside(nil))
        XCTAssertFalse(DockPicker.isOutside(DockPickerPanel()))
        XCTAssertFalse(DockPicker.isOutside(DockPanel()))
    }

    @MainActor
    func testPickerNeverTakesFocus() {
        let panel = DockPickerPanel()
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
    }
}
