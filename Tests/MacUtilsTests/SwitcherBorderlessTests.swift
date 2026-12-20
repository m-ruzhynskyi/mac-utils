import ApplicationServices
import MUAppSwitcher
import XCTest

/// Окно без рамки на весь экран (стрим, игра) macOS отдаёт как `AXUnknown` — в ⌥Tab оно должно быть.
final class SwitcherBorderlessTests: XCTestCase {
    private let notched = CGRect(x: 0, y: 0, width: 1710, height: 1112), external = CGRect(x: 1710, y: -200, width: 2560, height: 1440)

    private func shown(_ subrole: String?, _ frame: CGRect, title: String = "Рабочий ПК", role: String = kAXWindowRole) -> Bool {
        AXWindowInfo.isSwitchable(role: role, subrole: subrole, title: title, frame: frame, displays: [notched, external])
    }

    func testBorderlessFullScreenWindowIsShown() {
        for subrole in [kAXUnknownSubrole, nil] {
            XCTAssertTrue(shown(subrole, notched))
            XCTAssertTrue(shown(subrole, external), "второй монитор")
            XCTAssertTrue(shown(subrole, CGRect(x: 0, y: 37.5, width: 1710, height: 1074.5)), "ниже выреза камеры")
        }
    }

    func testOverlaysAndPartsAreNot() {
        XCTAssertFalse(shown(kAXUnknownSubrole, notched, title: ""), "оверлей без заголовка")
        XCTAssertFalse(shown(kAXUnknownSubrole, CGRect(x: 200, y: 200, width: 900, height: 600)), "меньше экрана")
        XCTAssertFalse(shown(kAXUnknownSubrole, CGRect(x: 0, y: 300, width: 1710, height: 812)), "полоса внизу")
        XCTAssertFalse(shown(kAXUnknownSubrole, CGRect(x: 0, y: 0, width: 1710, height: 38)), "полоса вверху")
        XCTAssertFalse(shown(kAXSystemDialogSubrole, notched))
        XCTAssertFalse(shown(kAXFloatingWindowSubrole, notched))
        XCTAssertFalse(shown(kAXUnknownSubrole, notched, role: "AXSheet"))
    }

    func testOrdinaryWindowsAsBefore() {
        let small = CGRect(x: 200, y: 200, width: 300, height: 200)
        XCTAssertTrue(shown(kAXStandardWindowSubrole, small, title: ""))
        XCTAssertTrue(shown(kAXDialogSubrole, small, title: ""))
    }
}
