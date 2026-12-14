import AppKit
import XCTest
import MUCore
@testable import MUTheme

@MainActor
final class ThemeModeTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let name = "MUThemeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testDefaultIsSystem() {
        XCTAssertEqual(ThemeMode.default, .system)
        XCTAssertEqual(ThemeMode.stored(in: makeDefaults()), .system)
    }

    func testStoredRoundTrip() {
        let defaults = makeDefaults()
        for mode in ThemeMode.allCases {
            mode.save(to: defaults)
            XCTAssertEqual(ThemeMode.stored(in: defaults), mode)
            XCTAssertEqual(defaults.string(forKey: Pref.themeMode), mode.rawValue)
        }
    }

    func testUnknownStoredValueFallsBackToSystem() {
        let defaults = makeDefaults()
        defaults.set("sepia", forKey: Pref.themeMode)
        XCTAssertEqual(ThemeMode.stored(in: defaults), .system)
        defaults.set(3, forKey: Pref.themeMode)
        XCTAssertEqual(ThemeMode.stored(in: defaults), .system)
    }

    func testAppearanceNames() {
        XCTAssertNil(ThemeMode.system.appearance)
        XCTAssertEqual(ThemeMode.light.appearance?.name, .aqua)
        XCTAssertEqual(ThemeMode.dark.appearance?.name, .darkAqua)
    }

    func testSetSavesAndAppliesToTarget() {
        let defaults = makeDefaults()
        let view = NSView()
        ThemeController.set(.dark, defaults: defaults, target: view)
        XCTAssertEqual(view.appearance?.name, .darkAqua)
        XCTAssertEqual(ThemeMode.stored(in: defaults), .dark)
        ThemeController.set(.light, defaults: defaults, target: view)
        XCTAssertEqual(view.appearance?.name, .aqua)
        ThemeController.set(.system, defaults: defaults, target: view)
        XCTAssertNil(view.appearance)
    }

    func testApplyStoredAtLaunch() {
        let defaults = makeDefaults()
        ThemeMode.dark.save(to: defaults)
        let view = NSView()
        ThemeController.applyStored(defaults: defaults, target: view)
        XCTAssertEqual(view.appearance?.name, .darkAqua)
    }

    func testRawValuesAreStable() {
        // Значения лежат в UserDefaults пользователей — менять нельзя.
        XCTAssertEqual(ThemeMode.allCases.map(\.rawValue), ["system", "light", "dark"])
    }
}
