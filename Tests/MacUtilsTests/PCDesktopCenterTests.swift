import AppKit
import XCTest
@testable import MacUtils
@testable import MUAppSwitcher
@testable import MULink
@testable import MUPCDesktop
@testable import MUMoonlightStream
@testable import MUPCStatus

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

    /// Пресет → команда MU Stream: режимы окна Moonlight переводятся в режимы MU Stream, кодек и 4:4:4 — из настроек.
    func testBuiltinSettingsFromPreset() {
        let preset = MoonlightPreset(id: "work", name: "Работа", width: 2560, height: 1664, fps: 60, bitrate: 25_000, displayMode: .fullscreen)
        let full = BuiltinStream.settings(preset, options: BuiltinOptions(codec: .hevc, yuv444: true))
        XCTAssertEqual(full, StreamWire.Settings(width: 2560, height: 1664, fps: 60, bitrateKbps: 25_000, codec: .hevc, yuv444: true, window: .space))
        var other = preset
        other.displayMode = .borderless
        XCTAssertEqual(BuiltinStream.settings(other, options: BuiltinOptions()).window, .cover)
        other.displayMode = .windowed
        XCTAssertEqual(BuiltinStream.settings(other, options: BuiltinOptions()).window, .window)
        XCTAssertEqual(BuiltinStream.settings(other, options: BuiltinOptions()).codec, .auto)
        XCTAssertFalse(BuiltinStream(component: StreamComponent(executable: nil)).isAvailable, "без MU Stream в сборке — недоступен")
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
