import XCTest
@testable import MUCore

final class SystemAppearanceTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let name = "SystemAppearanceTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testDarkWhenStyleIsDark() {
        let defaults = makeDefaults()
        defaults.set("Dark", forKey: SystemAppearance.styleKey)
        XCTAssertTrue(SystemAppearance.isDark(defaults: defaults))
        defaults.set("dark", forKey: SystemAppearance.styleKey)
        XCTAssertTrue(SystemAppearance.isDark(defaults: defaults))
    }

    func testLightWhenStyleMissingOrOther() {
        let defaults = makeDefaults()
        XCTAssertFalse(SystemAppearance.isDark(defaults: defaults))
        defaults.set("Light", forKey: SystemAppearance.styleKey)
        XCTAssertFalse(SystemAppearance.isDark(defaults: defaults))
        defaults.set(1, forKey: SystemAppearance.styleKey)
        XCTAssertFalse(SystemAppearance.isDark(defaults: defaults))
    }

    func testReadsOnlyAndNeverWrites() {
        let defaults = makeDefaults()
        _ = SystemAppearance.isDark(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: SystemAppearance.styleKey))
    }

    func testKeysMatchMacOS() {
        XCTAssertEqual(SystemAppearance.styleKey, "AppleInterfaceStyle")
        XCTAssertEqual(SystemAppearance.changedNotification.rawValue, "AppleInterfaceThemeChangedNotification")
    }

    func testObserverFiresOnNotificationAndStops() {
        let center = NotificationCenter()
        var calls = 0
        let fired = expectation(description: "handler")
        let token = SystemAppearance.observe(center: center) { calls += 1; fired.fulfill() }
        center.post(name: SystemAppearance.changedNotification, object: nil)
        wait(for: [fired], timeout: 2)
        XCTAssertEqual(calls, 1)
        SystemAppearance.stopObserving(token, center: center)
        center.post(name: SystemAppearance.changedNotification, object: nil)
        let none = expectation(description: "no more calls")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { none.fulfill() }
        wait(for: [none], timeout: 2)
        XCTAssertEqual(calls, 1)
    }
}
