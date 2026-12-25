import CoreGraphics
import XCTest
@testable import MUDock

/// Режимы, закрепление и выезд от края.
final class DockSettingsTests: XCTestCase {
    private let work = DockSpaceKey(uuid: "w", display: "M"), rest = DockSpaceKey(uuid: "", display: "M")
    private var main: DockDisplay { DockDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), uuid: "M", space: work, spaceNumber: 1) }
    private let side = DockDisplay(id: 2, frame: CGRect(x: 1000, y: 0, width: 1000, height: 800), uuid: "S",
                                   space: DockSpaceKey(uuid: "s", display: "S"), spaceNumber: 1)
    private let apps = [DockApp(pid: 10, name: "Browser", bundleID: "b", launched: Date(timeIntervalSince1970: 1)),
                        DockApp(pid: 20, name: "Chat", bundleID: "c", launched: Date(timeIntervalSince1970: 2))]
    /// Браузер: по окну на экранах, одно в другом Space главного экрана; чат — на втором экране.
    private var windows: [DockWindow] {
        [window(1, 10, 100), window(2, 10, 1100), window(3, 10, 200, elsewhere: true), window(4, 20, 1200)]
    }

    private func window(_ id: CGWindowID, _ pid: pid_t, _ x: CGFloat, elsewhere: Bool = false) -> DockWindow {
        DockWindow(id: id, pid: pid, frame: CGRect(x: x, y: 100, width: 300, height: 300), isElsewhere: elsewhere)
    }

    private func settings(pins: [DockPin] = [], _ change: (inout DockSettings) -> Void = { _ in }) -> DockSettings {
        var settings = DockSettings()
        settings.pins = pins
        change(&settings)
        return settings
    }

    private func panels(_ settings: DockSettings) -> [DockPanelState] {
        DockComposer.panels(windows: windows, apps: apps, displays: [main, side], settings: settings)
    }

    /// Таблица раздела 3: четыре сочетания режимов.
    func testModes() {
        func ids(_ space: Bool, _ display: Bool) -> [[[CGWindowID]]] {
            panels(settings { $0.currentSpaceOnly = space; $0.perDisplay = display }).map { $0.items.map(\.windows) }
        }
        XCTAssertEqual(ids(true, true), [[[1]], [[2], [4]]])
        XCTAssertEqual(ids(true, false), [[[1, 2], [4]]])
        XCTAssertEqual(ids(false, true), [[[1, 3]], [[2], [4]]])
        XCTAssertEqual(ids(false, false), [[[1, 2, 3], [4]]])
        XCTAssertEqual(panels(settings()).map(\.spaceNumber), [1, 1])
        XCTAssertNil(panels(settings { $0.perDisplay = false })[0].spaceNumber)
    }

    func testPlacementNoneHasNoPanel() {
        let states = panels(settings { $0.placements = ["M": .none, "S": .left] })
        XCTAssertEqual(states.map(\.displayID), [2])
        XCTAssertEqual(states[0].placement, .left)
    }

    func testPinnedGoFirstAndFinderLeads() {
        let state = panels(settings(pins: [DockPin(bundleID: "c"), DockPin(bundleID: "x"), DockPin(bundleID: DockSettings.finder)]))[0]
        XCTAssertEqual(state.items.map(\.bundleID), [DockSettings.finder, "c", "x", "b"])
        XCTAssertEqual(state.items.map(\.isPinned), [true, true, true, false])
        XCTAssertEqual(state.items[1].outside, 4, "у чата здесь окон нет — клик ведёт к окну на другом экране")
        XCTAssertEqual(state.items[1].windows, [])
        XCTAssertNil(state.items[2].pid)
        XCTAssertEqual(Set(state.items.map(\.id)).count, 4)
    }

    func testPinInOneSpace() {
        var value = settings()
        value.pin("c", .space, at: DockPlace(space: work))
        value.pin("c", .space, at: DockPlace(space: work))
        XCTAssertEqual(value.pins.count, 1)
        XCTAssertEqual(value.pinned(at: DockPlace(space: work)), ["c"])
        XCTAssertEqual(value.pinned(at: DockPlace(space: rest)), [])
        XCTAssertEqual(value.pinned(at: DockPlace(space: nil)), ["c"], "Space неизвестен — закрепление видно везде (S2)")
        value.pin("c", .space, at: DockPlace(space: rest))
        value.unpin("c", .space, at: DockPlace(space: work))
        XCTAssertEqual(value.pinned(at: DockPlace(space: rest)), ["c"], "в другом Space осталось")
        value.pin("c", .everywhere, at: DockPlace())
        XCTAssertEqual(value.pins, [DockPin(bundleID: "c")])
        value.showsPins = false
        XCTAssertEqual(value.pinned(at: DockPlace(space: work)), [])
    }

    /// P2 и D5: Space удалили — 30 дней хранится; отключили экран — срок не идёт.
    func testExpiredPins() {
        let start = Date(timeIntervalSince1970: 0), month = DockSettings.keepMissing
        var value = settings(pins: [DockPin(bundleID: "a", space: work), DockPin(bundleID: "e")])
        value.expire(spaces: [rest], displays: ["S"], now: start)
        XCTAssertNil(value.pins[0].missingSince)
        value.expire(spaces: [], displays: ["M"], now: start)
        XCTAssertNil(value.pins[0].missingSince, "ответа нет — ничего не решаем")
        value.expire(spaces: [rest], displays: ["M"], now: start)
        XCTAssertEqual(value.pins[0].missingSince, start)
        var back = value
        back.expire(spaces: [work], displays: ["M"], now: start + month * 2)
        XCTAssertNil(back.pins[0].missingSince)
        value.expire(spaces: [rest], displays: ["M"], now: start + month)
        XCTAssertEqual(value.pins.count, 2)
        value.expire(spaces: [rest], displays: ["M"], now: start + month + 1)
        XCTAssertEqual(value.pins.map(\.bundleID), ["e"])
    }

    /// D10: закреплённая программа с окном на «Скрытом экране» выглядит незапущенной.
    func testConcealedPin() {
        let virtual = DockDisplay(id: 9, frame: CGRect(x: 2000, y: 0, width: 1000, height: 800))
        func browser(_ windows: [DockWindow], _ chosen: [pid_t: Bool]) -> DockItem? {
            DockComposer.panels(windows: windows, apps: apps, displays: [main, virtual], settings: settings(pins: [DockPin(bundleID: "b")]),
                                hidden: [9], chosen: chosen)[0].items.first
        }
        let both = [window(1, 10, 100), window(2, 10, 2100)]
        for chosen in [[:], [10: true]] as [[pid_t: Bool]] {
            let item = browser(both, chosen)
            XCTAssertEqual(item?.isConcealed, true)
            XCTAssertNil(item?.pid)
            XCTAssertNil(item?.outside)
            XCTAssertEqual(item?.windows, [])
        }
        XCTAssertEqual(browser(both, [10: false])?.windows, [1])
        XCTAssertEqual(browser([window(2, 10, 2100)], [10: false])?.isConcealed, true, "других окон нет")
    }

    func testBrokenSettingsKeepTheRest() throws {
        let json = #"{"perDisplay":false,"iconSize":"huge","pins":[{"bundleID":"a"}],"extra":1}"#
        let value = try JSONDecoder().decode(DockSettings.self, from: Data(json.utf8))
        XCTAssertFalse(value.perDisplay)
        XCTAssertEqual(value.iconSize, .medium)
        XCTAssertEqual(value.pins, [DockPin(bundleID: "a")])
        // Одна незнакомая запись не уносит остальные.
        let mixed = #"{"placements":{"M":"left","S":"top"},"pins":[{"bundleID":"a"},{"id":7},{"bundleID":"b","display":"M"}]}"#
        let kept = try JSONDecoder().decode(DockSettings.self, from: Data(mixed.utf8))
        XCTAssertEqual(kept.placements, ["M": .left])
        XCTAssertEqual(kept.pins, [DockPin(bundleID: "a"), DockPin(bundleID: "b", display: "M")])
        XCTAssertEqual(try JSONDecoder().decode(DockSettings.self, from: Data(#"{"pins":[]}"#.utf8)).pins, [], "всё откреплено — не то же, что записи нет")
        XCTAssertEqual(try JSONDecoder().decode(DockSettings.self, from: Data(#"{"pins":5}"#.utf8)).pins, DockSettings().pins)
        let suite = "dock-tests-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DockSettingsStore(defaults)
        XCTAssertEqual(store.load(), DockSettings())
        store.save(value)
        XCTAssertEqual(store.load(), value)
    }

    func testHoverOpensOnceAfterDelay() {
        var hover = DockHover()
        XCTAssertFalse(hover.update("a", now: 0))
        XCTAssertFalse(hover.update("a", now: 0.1))
        XCTAssertTrue(hover.update("a", now: 0.3))
        XCTAssertFalse(hover.update("a", now: 5), "закрыли — само не открывается, пока курсор не уйдёт")
        XCTAssertFalse(hover.update("b", now: 6))
        hover.spend()
        XCTAssertFalse(hover.update("b", now: 7), "после клика превью не выскакивает")
        XCTAssertFalse(hover.update(nil, now: 8))
        XCTAssertFalse(hover.update("b", now: 9))
        XCTAssertTrue(hover.update("b", now: 9.4))
    }

    func testClickBeforeHoverIsSeen() {
        var hover = DockHover()
        XCTAssertFalse(hover.update("a", now: 0))
        hover.spend("b")
        XCTAssertFalse(hover.update("b", now: 0.1))
        XCTAssertFalse(hover.update("b", now: 5), "кликнули раньше, чем опрос увидел иконку")
        XCTAssertFalse(hover.update(nil, now: 6))
        XCTAssertFalse(hover.update("b", now: 7))
        XCTAssertTrue(hover.update("b", now: 7.3))
    }

    func testItemUnderCursor() {
        func state(_ placement: DockPlacement, _ number: Int? = nil) -> DockPanelState {
            DockPanelState(displayID: 1, items: (1...3).map { DockItem(pid: $0, name: "", windows: [], isActive: false) }, isCovered: false,
                           placement: placement, spaceNumber: number)
        }
        for state in [state(.bottom), state(.bottom, 2), state(.left), state(.right, 1)] {
            let panel = state.placement.isVertical ? CGRect(x: 100, y: 100, width: 64, height: 300) : CGRect(x: 100, y: 100, width: 300, height: 70)
            for index in 0..<3 {
                var point = DockMetrics.iconCenter(index, iconSize: 44, state: state, panel: panel)
                if state.placement.isVertical { point.x = panel.midX } else { point.y = panel.midY }
                XCTAssertEqual(DockMetrics.item(at: point, fit: (44, 3), state: state, panel: panel), index)
            }
            XCTAssertNil(DockMetrics.item(at: CGPoint(x: panel.minX + 2, y: panel.maxY - 2), fit: (44, 3), state: state, panel: panel))
            XCTAssertNil(DockMetrics.item(at: .zero, fit: (44, 3), state: state, panel: panel))
        }
        let bottom = state(.bottom), panel = CGRect(x: 0, y: 0, width: 300, height: 70)
        let third = DockMetrics.iconCenter(2, iconSize: 44, state: bottom, panel: panel)
        XCTAssertNil(DockMetrics.item(at: CGPoint(x: third.x, y: 30), fit: (44, 2), state: bottom, panel: panel), "это уже «+N»")
    }

    func testSlideTurnsBackWithoutJump() {
        var slide = DockSlide()
        slide.set(true)
        var frames = 0
        while slide.isMoving, frames < 100 { slide.step(1.0 / 60); frames += 1 }
        XCTAssertEqual(Double(frames) / 60, DockSlide.duration, accuracy: 0.03)
        XCTAssertEqual(slide.eased, 1)
        slide.set(false)
        for _ in 0..<5 { slide.step(1.0 / 60) }
        let middle = slide.eased
        slide.set(true)
        XCTAssertEqual(slide.eased, middle, "разворот — с того же места")
        slide.step(1.0 / 60)
        XCTAssertGreaterThan(slide.eased, middle)
        slide.step(5)
        XCTAssertLessThan(slide.progress, 1, "задержка кадра не перескакивает остаток пути")
        let size = CGSize(width: 300, height: 70), hidden = DockSlide(), shown = DockSlide(isShown: true)
        XCTAssertEqual(hidden.offset(size: size, placement: .bottom), CGPoint(x: 0, y: -76))
        XCTAssertEqual(hidden.offset(size: size, placement: .left), CGPoint(x: -306, y: 0))
        XCTAssertEqual(hidden.offset(size: size, placement: .right), CGPoint(x: 306, y: 0))
        XCTAssertEqual(shown.offset(size: size, placement: .bottom), .zero)
    }

    func testReveal() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800), panel = CGRect(x: 300, y: 6, width: 400, height: 70)
        func shown(_ cursor: CGPoint, was: Bool = false, tucked: Bool = true, keeps: Bool = false, busy: Bool = false) -> Bool {
            DockReveal.isShown(tucked: tucked, wasShown: was, keepsEdge: keeps, isBusy: busy, cursor: cursor, panel: panel, screen: screen, placement: .bottom)
        }
        let middle = CGPoint(x: 500, y: 400), edge = CGPoint(x: 500, y: 3)
        XCTAssertTrue(shown(middle, tucked: false))
        XCTAssertFalse(shown(middle))
        XCTAssertTrue(shown(edge), "сторож останавливает курсор за 3 pt — до полосы всё равно достаёт")
        XCTAssertFalse(shown(CGPoint(x: 100, y: 3)), "полоса — только напротив панели")
        XCTAssertFalse(shown(edge, keeps: true), "под стримом край не наш")
        XCTAssertTrue(shown(CGPoint(x: 500, y: 80), was: true))
        XCTAssertFalse(shown(middle, was: true))
        XCTAssertTrue(shown(middle, was: true, busy: true), "открыт выбор окна или меню")
        XCTAssertTrue(DockReveal.isUnder(panel: panel, windows: [CGRect(x: 0, y: 0, width: 1000, height: 760)]))
        XCTAssertFalse(DockReveal.isUnder(panel: panel, windows: [CGRect(x: 0, y: 76, width: 1000, height: 600)]))
    }
}
