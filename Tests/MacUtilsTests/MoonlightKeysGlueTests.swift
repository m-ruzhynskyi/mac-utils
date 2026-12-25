@testable import MacUtils
import MUAppSwitcher
import MUMoonlightKeys
import MUCore
import XCTest

/// Тест 321925a: ⌘Tab при Moonlight впереди и горячие клавиши Mac Utils, которые ловит перехват.
@MainActor
final class MoonlightKeysGlueTests: XCTestCase {
    /// Снимок над Moonlight: строка журнала для живой проверки (ревью #240, «Главный риск»).
    func testOverlayOverMoonlightLogLine() {
        XCTAssertEqual(MoonlightKeysGlue.overlayLine(after: 0.3, key: true, cursor: NSPoint(x: 812.6, y: 400)),
                       "снимок над Moonlight, через 0.3 с: оверлей ключевой, курсор 812,400")
        XCTAssertTrue(MoonlightKeysGlue.overlayLine(after: 1.5, key: false, cursor: .zero).contains("НЕ ключевой"))
    }

    func testEveryMacUtilsHotKeyIsCaughtInStreamIncludingDesktopEscape() {
        let keys = MoonlightKeysGlue.reservedKeys()
        XCTAssertEqual(keys.count, HotKeyAction.allCases.count - 1, "все горячие клавиши Mac Utils, кроме Finder, — в перехвате")
        XCTAssertFalse(keys.contains { $0.id == HotKeyID.openFinder }, "⌘E в стриме уходит на ПК (Win+E)")
        XCTAssertTrue(keys.contains { $0.id == HotKeyID.screenshot }, "снимок экрана (⇧⌘X, в том числе от Logi)")
        XCTAssertTrue(keys.contains { $0.id == HotKeyID.pcDesktop }, "⌃⌥⌘W — запасной выход из стрима")
        XCTAssertFalse(keys.contains { $0.keyCode == KeyCode.tab && $0.mods == .option }, "⌥Tab — не горячая клавиша Mac: уходит на ПК")
    }

    func testCommandTabFallsBackWhenSwitcherIsOff() {
        // В тестах переключатель Mac Utils не запущен (нет перехвата): ⌘Tab из стрима — прошлая программа (её здесь не трогаем).
        XCTAssertFalse(AppSwitcher.shared.showHoldingCommand(reverse: false))
        XCTAssertFalse(AppSwitcher.shared.isActive, "перехват Moonlight клавиши переключателю не отдаёт")
    }

    func testSelfTestWithAllAppHotKeys() {
        // Все горячие клавиши Mac Utils (⌥Space — с одним ⌥, ⌥⇧+клавиша, ⌃⌥⌘W): ни клавиша, ни ⌃⌥⇧ на ПК не уходят,
        // ⌥⇧ отдельно и ⌥ + обычная клавиша — как есть, ⌘Q удержан — Alt+F4 один раз.
        XCTAssertEqual(MoonlightKeysSelfTest.failures(reserved: MoonlightKeysGlue.reservedKeys()), [])
    }

    /// ⌥Tab в стриме — Alt+Tab на ПК. ⌘Tab: Moonlight ловит свой перехват, из MU Stream он уводит на Mac.
    func testTabStaysInTheStream() {
        for command in [false, true] {
            XCTAssertTrue(MoonlightKeysGlue.frontKeepsTab(command: command, moonlight: true, front: MoonlightKeys.bundleID))
            XCTAssertFalse(MoonlightKeysGlue.frontKeepsTab(command: command, moonlight: false, front: "com.apple.finder"))
            XCTAssertFalse(MoonlightKeysGlue.frontKeepsTab(command: command, moonlight: false, front: nil))
        }
        XCTAssertTrue(MoonlightKeysGlue.frontKeepsTab(command: false, moonlight: false, front: StreamApps.muStream))
        XCTAssertFalse(MoonlightKeysGlue.frontKeepsTab(command: true, moonlight: false, front: StreamApps.muStream))
        XCTAssertTrue(AppExclusions.matches(StreamApps.muStream, in: AppExclusions.defaultList), "как Moonlight: перехваты Mac Utils на паузе")
    }

    func testDesktopHotKeyIsTheEscape() {
        XCTAssertEqual(AppAction(hotKey: .pcDesktop), .pcDesktop)
        XCTAssertEqual(MoonlightEscape.step(moonlightFront: true, moonlightRunning: true, hiddenByEscape: false), .hideStream)
    }
}
