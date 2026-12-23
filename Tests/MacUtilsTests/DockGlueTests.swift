import XCTest
@testable import MacUtils
import MUCore
import MUFeatureCatalog
import MUMoonlightKeys

/// Подключение своего Dock к приложению.
@MainActor
final class DockGlueTests: XCTestCase {
    /// После обновления и на чистой установке Dock ни у кого не включается сам.
    func testOffByDefault() throws {
        Pref.register()
        let registered = UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)
        XCTAssertEqual(registered[Pref.dock] as? Bool, false)
        for existing in [true, false] {
            let name = "DockGlueTests.\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            defaults.register(defaults: registered)
            let catalog = FeatureCatalog(features: FeatureList.all, defaults: defaults)
            catalog.registerDefaults()
            catalog.migrateIfNeeded(existingInstall: existing, persistedKeys: [], legacyDefaults: FeatureList.legacyDefaults,
                                    freshPreset: FeatureList.recommendedFeatures)
            XCTAssertFalse(catalog.isOn("dock"), "existing=\(existing)")
        }
    }

    func testStreamsAreProtected() {
        let isStream = DockGlue.environment.isStream
        XCTAssertTrue(isStream(MoonlightKeys.bundleID))
        XCTAssertTrue(isStream(StreamApps.muStream))
        XCTAssertFalse(isStream("com.apple.Safari"))
        XCTAssertFalse(isStream(nil))
    }

    /// Выбрана ли программа, неизвестно без её bundle id — тогда панель прячет её целиком.
    func testHiddenScreenChoice() {
        let saved = UserDefaults.standard.object(forKey: Pref.hiddenScreenApps)
        defer { UserDefaults.standard.set(saved, forKey: Pref.hiddenScreenApps) }
        UserDefaults.standard.set(["com.example.secret"], forKey: Pref.hiddenScreenApps)
        XCTAssertEqual(DockGlue.environment.isChosenHidden("com.example.secret"), true)
        XCTAssertEqual(DockGlue.environment.isChosenHidden("com.apple.Safari"), false)
        XCTAssertNil(DockGlue.environment.isChosenHidden(nil))
    }
}
