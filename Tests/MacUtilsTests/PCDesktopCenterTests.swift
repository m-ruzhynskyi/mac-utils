import AppKit
import XCTest
@testable import MacUtils
@testable import MUAppSwitcher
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

    func testSwitcherItemOnlyWithKnownPCAndRunsAction() throws {
        // Под тестами адреса ПК нет — пункта нет.
        XCTAssertEqual(PCDesktopCenter.switcherItems(moonlightRunning: false).count, 0)
        var ran = 0
        let item = SwitcherItem.action(id: "pc-desktop", title: "Рабочий ПК", appName: "Рабочий стол ПК", icon: NSImage()) { ran += 1 }
        XCTAssertEqual(item.label, "Рабочий ПК")
        XCTAssertNil(item.windowID)
        XCTAssertEqual(item.pid, NSRunningApplication.current.processIdentifier, "своё приложение, без чужого окна")
        try XCTUnwrap(item.action)()
        XCTAssertEqual(ran, 1)
    }

    func testHotKeyIsFreeAndInPCSection() {
        XCTAssertEqual(HotKeyAction.pcDesktop.section, .pc)
        XCTAssertEqual(HotKeyAction.pcDesktop.defaultCombo.title, "⌃⌥⌘W")
        XCTAssertNotEqual(HotKeyAction.pcDesktop.defaultCombo, HotKeyAction.windowPin.defaultCombo, "⌃⌥P — у «Окна поверх всех»")
        XCTAssertEqual(AppAction(hotKey: .pcDesktop), .pcDesktop)
    }
}
