import AppKit
import XCTest
@testable import MUDock

/// Окно убирают кликом: способ и то, что значок не мигает. Чужих программ не трогаем.
@MainActor
final class DockHoldTests: XCTestCase {
    private let displays = [DockDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), uuid: "1"),
                            DockDisplay(id: 2, frame: CGRect(x: 1000, y: 0, width: 1000, height: 800), uuid: "2")]

    private func window(_ id: CGWindowID, _ pid: pid_t = 5, x: CGFloat = 1100, away: Bool = false, elsewhere: Bool = false) -> DockWindow {
        DockWindow(id: id, pid: pid, frame: CGRect(x: x, y: 100, width: 400, height: 300), isAway: away, isElsewhere: elsewhere)
    }

    func testHidesAppOnlyWhenNothingElseDisappears() {
        func hides(_ others: DockWindow...) -> Bool { DockPutAway.hidesApp(1, pid: 5, windows: [window(1)] + others, displays: displays) }
        XCTAssertTrue(hides())
        XCTAssertTrue(hides(window(2, 6, x: 100)), "чужое окно не мешает")
        XCTAssertFalse(hides(window(2, x: 100)), "второе окно на другом экране исчезло бы вместе с этим")
        XCTAssertFalse(hides(window(2, x: 100, elsewhere: true)), "и в другом Space другого экрана")
        XCTAssertTrue(hides(window(2, x: 100, away: true)), "свёрнутое уже не видно")
        XCTAssertTrue(hides(window(2, elsewhere: true)))
        XCTAssertFalse(DockPutAway.hidesApp(9, pid: 5, windows: [window(1)], displays: displays))
    }

    private func panels(_ windows: [DockWindow]) -> [[pid_t?]] {
        DockComposer.panels(windows: windows, apps: [DockApp(pid: 5, name: "A", bundleID: "a", launched: nil)], displays: displays)
            .map { $0.items.filter { $0.pid != nil }.map(\.pid) }
    }

    /// Всё, что показывает macOS по дороге: окно ещё на месте, в анимации на чужом экране, пропало, названо свёрнутым.
    func testIconStaysOnItsDisplay() throws {
        for kind in [DockHold.Kind.hiding, .minimizing] {
            let hold = DockHold(kind, windows: [window(1)], since: 10)
            for list in [[window(1)], [window(1, x: 100)], []] {
                XCTAssertEqual(panels(try XCTUnwrap(hold.apply(to: list, now: 10.1))), [[], [5]], "\(kind) \(list)")
            }
            XCTAssertNil(hold.apply(to: [window(1, away: true)], now: 10.5), "macOS подтвердила")
            XCTAssertNil(hold.apply(to: [], now: 13), "не дождались — верим списку")
        }
        XCTAssertEqual(panels([window(1, away: true)]), [[], [5]])
    }

    func testReturningWindow() throws {
        let hold = DockHold(.returning, windows: [window(1, away: true), window(2, away: true)], since: 0)
        for list in [[], [window(1, x: 100)], [window(1, away: true)]] {
            let held = try XCTUnwrap(hold.apply(to: list, now: 0.1))
            XCTAssertEqual(panels(held), [[], [5]])
            XCTAssertEqual(Set(held.map(\.id)), [1, 2], "без повторов")
        }
        let half = try XCTUnwrap(hold.apply(to: [window(1), window(3, 6, x: 100)], now: 0.1))
        XCTAssertEqual(half.map(\.id), [1, 3, 2])
        XCTAssertEqual(half.map(\.isAway), [false, false, true])
        XCTAssertNil(hold.apply(to: [window(1), window(2)], now: 0.1), "все на месте")
    }

    // MARK: Своё окно

    private func ownWindow(_ style: NSWindow.StyleMask = [.titled, .miniaturizable]) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 200, height: 100), styleMask: style, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    func testOwnWindowIsClearOnlyDuringAnimation() {
        let window = ownWindow(), name = NSWindow.didMiniaturizeNotification
        window.alphaValue = 0.8
        DockOwnMinimizer.run(window, until: name) { XCTAssertEqual(window.alphaValue, 0) }
        // Передумали, не дождавшись конца: прежняя прозрачность не теряется.
        DockOwnMinimizer.run(window, until: NSWindow.didDeminiaturizeNotification) {}
        NotificationCenter.default.post(name: name, object: window)
        XCTAssertEqual(window.alphaValue, 0, "запоздавшее уведомление прошлого раза")
        NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: window)
        XCTAssertEqual(window.alphaValue, 0.8, accuracy: 0.01)
    }

    func testOwnWindowNeverStaysClear() {
        let window = ownWindow()
        DockOwnMinimizer.run(window, until: NSWindow.didMiniaturizeNotification) {}
        // На занятом Mac запасной таймер опаздывает: ждём до срока с запасом.
        let end = Date(timeIntervalSinceNow: DockOwnMinimizer.fallback + 20)
        while window.alphaValue != 1, Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        XCTAssertEqual(window.alphaValue, 1, "уведомление не пришло")
        XCTAssertFalse(DockOwnMinimizer.canMinimize(ownWindow([.titled])))
    }
}
