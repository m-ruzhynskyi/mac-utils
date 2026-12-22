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
        var expected = StreamWire.Settings(width: 2560, height: 1664, fps: 60, bitrateKbps: 25_000, codec: .hevc, yuv444: true, window: .space)
        expected.customBitrate = true
        XCTAssertEqual(full, expected, "число в пресете — выбор человека, и 25 000 тоже")
        var auto = preset
        auto.bitrate = MoonlightPreset.autoBitrate
        XCTAssertEqual(BuiltinStream.settings(auto, options: BuiltinOptions()).customBitrate, false, "«авто» — считает MU Stream")
        XCTAssertNil(full.keepScale, "не выбирали — MU Stream оставляет своё")
        XCTAssertEqual(BuiltinStream.settings(preset, options: BuiltinOptions(keepScale: true)).keepScale, true)
        var other = preset
        other.displayMode = .borderless
        XCTAssertEqual(BuiltinStream.settings(other, options: BuiltinOptions()).window, .cover)
        other.displayMode = .windowed
        XCTAssertEqual(BuiltinStream.settings(other, options: BuiltinOptions()).window, .window)
        XCTAssertEqual(BuiltinStream.settings(other, options: BuiltinOptions()).codec, .auto)
        XCTAssertFalse(BuiltinStream(component: StreamComponent(executable: nil)).isAvailable, "без MU Stream в сборке — недоступен")
    }

    /// События MU Stream → приложение: «Отключиться» в её окне — тот же путь, что в Mac Utils (блокировка, потом disconnect);
    /// конец сеанса — `builtinEnded`; пояснение — тост; остальное не трогает сессию.
    func testBuiltinEventsRouting() {
        var log: [String] = []
        func route(_ event: StreamWire.Event) {
            BuiltinEvents.handle(event, disconnect: { log.append("disconnect") }, ended: { log.append("ended") }, notify: { log.append("тост: \($0)") },
                                 keepScale: { log.append("масштаб: \($0)") })
        }
        route(.keepScale(true))
        XCTAssertEqual(log, ["масштаб: true"])
        log = []
        route(.disconnectRequested)
        route(.notice("ПК не закрив сеанс"))
        route(.closed)
        route(.state(.ended(reason: "host", message: nil)))
        route(.state(.ended(reason: StreamComponent.noAnswer, message: nil)))
        for quiet in [StreamWire.Event.hello(version: 1), .state(.streaming), .state(.pairing(pin: "1234")), .stats(StreamWire.Stats())] { route(quiet) }
        XCTAssertEqual(log, ["disconnect", "тост: ПК не закрив сеанс", "ended", "ended", "ended",
                             "тост: MU Stream не ответила, и сеанс не начался. Попробуйте ещё раз"])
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
