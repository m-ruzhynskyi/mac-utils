import AppKit
import SwiftUI
import XCTest
@testable import MacUtils
@testable import MUDesign
@testable import MUWinter

/// Раздел «Зима»: выключенный главный переключатель («Снегопад», «Гирлянда») снова включается со страницы.
/// Баг 1.13.0: переключатель лежал в карточке с `.disabled(!snowOn)` и, выключенный, становился серым навсегда.
@MainActor
final class WinterPageTests: XCTestCase {
    private func controller(_ change: (inout WinterSettings) -> Void) -> WinterController {
        let defaults = UserDefaults(suiteName: "winter.page.\(UUID())")!
        let sceneURL = FileManager.default.temporaryDirectory.appendingPathComponent("winter-page-\(UUID()).json")
        let c = WinterController(store: WinterSettingsStore(defaults: defaults), sceneStore: WinterSceneStore(url: sceneURL))
        c.screenSource = { [] }  // на живые экраны ничего не выводится; зима в тестах выключена
        c.update(change)
        addTeardownBlock { try? FileManager.default.removeItem(at: sceneURL) }
        return c
    }

    /// Нарисовать страницу (без окна) и вернуть, какие переключатели активны: заголовок → активен.
    private func toggles(_ page: WinterPage) -> [String: Bool] {
        var seen: [String: Bool] = [:]
        ToggleRow.probe = { seen[$0] = $1 }
        defer { ToggleRow.probe = nil }
        let host = NSHostingView(rootView: page.frame(width: 900, height: 1600))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 1600)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        host.layoutSubtreeIfNeeded()
        return seen
    }

    func testSnowfallSwitchStaysEnabledWhenSnowIsOff() {
        let t = toggles(WinterPage(winter: controller { $0.snowOn = false; $0.garlandOn = false }))
        XCTAssertEqual(t["Снегопад"], true, "выключенный «Снегопад» можно включить")
        XCTAssertEqual(t["Глубина"], false, "«Глубина» ждёт включённого снега")
        XCTAssertEqual(t["На окнах"], true, "сугробы от снегопада не зависят")
    }

    func testSnowRowsEnabledWhenSnowIsOn() {
        let t = toggles(WinterPage(winter: controller { $0.snowOn = true }))
        XCTAssertEqual(t["Снегопад"], true)
        XCTAssertEqual(t["Глубина"], true)
    }

    func testGarlandSwitchStaysEnabledWhenGarlandIsOff() {
        let t = toggles(WinterPage(winter: controller { $0.garlandOn = false }, tab: .lights))
        XCTAssertEqual(t["Гирлянда"], true, "выключенную гирлянду можно включить")
        XCTAssertEqual(t["Звёздочки и ёлочки"], false)
        let on = toggles(WinterPage(winter: controller { $0.garlandOn = true }, tab: .lights))
        XCTAssertEqual(on["Звёздочки и ёлочки"], true)
    }

    func testSoundAndGuestsSwitchesStayEnabledWhenOff() {
        let sound = toggles(WinterPage(winter: controller { $0.soundOn = false }, tab: .sound))
        XCTAssertEqual(sound["Звуки зимы"], true)
        let guests = toggles(WinterPage(winter: controller { $0.guestsAuto = false }, tab: .guests))
        XCTAssertEqual(guests["Заходят сами"], true)
    }

    func testSubtitleSaysWhatIsLeft() {
        var s = WinterSettings()
        s.snowOn = false; s.garlandOn = true
        XCTAssertEqual(WinterPage.snowSubtitle(s), "Выключен — остаются только огни")
        s.garlandOn = false
        XCTAssertEqual(WinterPage.snowSubtitle(s), "Выключен", "без гирлянды не обещаем огни")
    }
}
