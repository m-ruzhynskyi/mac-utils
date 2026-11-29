import AppKit
import XCTest
@testable import MacUtils
@testable import MULink
@testable import MUPCDesktop

/// MOON-6 в приложении: ответ MU Link на `lock` → итог блокировки, пункт в ⌥Tab, сочетание. Ничего не запускается.
@MainActor
final class PCDesktopCenterTests: XCTestCase {
    func testLinkLockResultMapping() {
        XCTAssertEqual(LinkLocker.map(.done), .confirmed)
        XCTAssertNil(LinkLocker.map(.notConnected), "нет связи — запасной путь")
        XCTAssertNil(LinkLocker.map(.unsupported), "старый Share без lock — запасной путь")
        XCTAssertEqual(LinkLocker.map(.noAnswer), .unconfirmed("ПК не подтвердил блокировку за 3 с"))
        XCTAssertEqual(LinkLocker.map(.failed("access-denied")), .unconfirmed("ПК не заблокировался (access-denied)"))
    }

    func testHotKeyIsFreeAndInPCSection() {
        XCTAssertEqual(HotKeyAction.pcDesktop.section, .pc)
        XCTAssertEqual(HotKeyAction.pcDesktop.defaultCombo.title, "⌃⌥⌘W")
        XCTAssertNotEqual(HotKeyAction.pcDesktop.defaultCombo, HotKeyAction.windowPin.defaultCombo, "⌃⌥P — у «Окна поверх всех»")
        XCTAssertEqual(AppAction(hotKey: .pcDesktop), .pcDesktop)
    }
}
