import Carbon.HIToolbox
import XCTest
@testable import MUCore

/// Функции просят своё сочетание на каждую запись в UserDefaults: в журнал должна попадать только смена состояния.
/// Настоящие сочетания не занимаются — регистрация подставная и всегда отвечает отказом.
@MainActor
final class HotKeyCenterLogTests: XCTestCase {
    private let id: UInt32 = 9_001
    private let combo = LayoutHotKey(keyCode: kVK_ANSI_P, modifiers: controlKey | optionKey)

    func testRepeatedRequestsAreLoggedOncePerState() {
        let center = HotKeyCenter()
        var status = OSStatus(eventHotKeyExistsErr)
        var allowed = false
        var noted: [HotKeyCenter.Noted] = []
        center.carbonRegister = { _, _ in (status, nil) }
        center.isAllowed = { _ in allowed }
        center.onNoted = { noted.append($1) }
        func ask() {
            for _ in 0..<3 { center.register(id: id, keyCode: combo.keyCode, modifiers: combo.modifiers) {} }
        }

        ask()
        XCTAssertEqual(noted, [.disabled])

        allowed = true
        ask()
        let taken = HotKeyCenter.Noted.failed(OSStatus(eventHotKeyExistsErr), combo)
        XCTAssertEqual(noted, [.disabled, taken])

        status = OSStatus(paramErr)
        ask()
        let broken = HotKeyCenter.Noted.failed(OSStatus(paramErr), combo)
        XCTAssertEqual(noted, [.disabled, taken, broken], "другая ошибка — новая запись")

        center.suspend(id: id)
        ask()
        XCTAssertEqual(noted, [.disabled, taken, broken, .suspended])

        center.resume(id: id)
        XCTAssertEqual(noted.last, broken, "после записи состояние снова видно")

        center.unregister(id: id)
        ask()
        XCTAssertEqual(noted.count, 6, "функцию выключили и включили — состояние пишется заново")
    }
}
