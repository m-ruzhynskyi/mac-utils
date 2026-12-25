import AppKit
import XCTest
@testable import MacUtils
import MUCore
import MUDock
import MUFeatureCatalog
import MUMoonlightKeys

/// Подключение своего Dock к приложению.
@MainActor
final class DockGlueTests: XCTestCase {
    /// После обновления и на чистой установке Dock ни у кого не включается сам.
    func testOffByDefault() throws {
        // Равенство `legacyDefaults` и `Pref.register` проверяет FeatureListTests; здесь `Pref.register` не зовём: он меняет
        // умолчания всего процесса и мешает тестам настроек редактора.
        XCTAssertEqual(FeatureList.legacyDefaults[Pref.dock], false)
        for existing in [true, false] {
            let name = "DockGlueTests.\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            defaults.register(defaults: FeatureList.legacyDefaults)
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

    /// Окна Dock и «Зимы» прячутся от зрителей вместе, кто бы ни подключился первым.
    func testShareHidesWindowsOfAll() {
        let saved = AppRouter.shared.shareHiddenWindowNumbers
        defer { AppRouter.shared.shareHiddenWindowNumbers = saved }
        AppRouter.shared.shareHiddenWindowNumbers = { [] }
        var dock: Set<Int> = [1]
        AppRouter.shared.hideFromShare { dock }
        AppRouter.shared.hideFromShare { [7] }
        XCTAssertEqual(AppRouter.shared.shareHiddenWindowNumbers(), [1, 7])
        dock = [2]
        XCTAssertEqual(AppRouter.shared.shareHiddenWindowNumbers(), [2, 7])
    }

    /// Сторож не пускает курсор к краю на 3 pt, а наша спрятанная панель выезжает раньше — с 6 pt (K7).
    func testEdgeGuard() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 700), below = CGRect(x: 0, y: 700, width: 400, height: 400)
        let clamp = DockGlue.environment.clamp
        XCTAssertEqual(clamp(CGPoint(x: 600, y: 699), .bottom, [screen], [screen, below]), CGPoint(x: 600, y: 697))
        XCTAssertNil(clamp(CGPoint(x: 600, y: 690), .bottom, [screen], [screen, below]), "вдали от края курсор свободен")
        XCTAssertNil(clamp(CGPoint(x: 200, y: 699), .bottom, [screen], [screen, below]), "за краем другой монитор")
        XCTAssertNil(clamp(CGPoint(x: 600, y: 699), .bottom, [], [screen]), "экран не под охраной")
        XCTAssertGreaterThan(DockReveal.zone, 3)
    }

    /// Панель сбоку, системный Dock снизу: низ под охраной, а к боковому краю курсор доходит и панель выезжает.
    func testBottomGuardLeavesSidePanelAlone() {
        // Как у пользователя: iPad слева от основного экрана.
        let pad = CGRect(x: -1135, y: 100, width: 1135, height: 789), main = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        let clamp = DockGlue.environment.clamp
        XCTAssertEqual(clamp(CGPoint(x: -600, y: 888), .bottom, [pad], [pad, main]), CGPoint(x: -600, y: 886))
        XCTAssertEqual(clamp(CGPoint(x: -1135, y: 888), .bottom, [pad], [pad, main]), CGPoint(x: -1135, y: 886), "в углу меняется только высота")
        XCTAssertNil(clamp(CGPoint(x: 600, y: 1111), .bottom, [pad], [pad, main]), "соседний монитор не под охраной")
        for (placement, x) in [(DockPlacement.left, pad.minX), (.right, pad.maxX - 1)] {
            let point = CGPoint(x: x, y: 494)
            XCTAssertNil(clamp(point, .bottom, [pad], [pad, main]), "\(placement)")
            let panel = DockMetrics.frame(size: CGSize(width: 64, height: 400), visible: pad, placement: placement)
            XCTAssertTrue(DockReveal.isShown(tucked: true, wasShown: false, keepsEdge: false, isBusy: false, cursor: point, panel: panel, screen: pad,
                                             placement: placement), "\(placement)")
        }
    }

    /// Просмотр трансляции и редактор — обычные окна; панель, оверлей и плавающее окно в Dock не попадают.
    func testOwnWindows() {
        func window(_ title: String, _ style: NSWindow.StyleMask = [.titled, .closable], panel: Bool = false) -> NSWindow {
            let rect = NSRect(x: -20_000, y: -20_000, width: 300, height: 200)
            let window = panel ? NSPanel(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
                : NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
            window.title = title
            window.isReleasedWhenClosed = false
            return window
        }
        let viewer = window("Трансляция · ПК"), panel = window("Панель", panel: true), overlay = window("Оверлей", [.borderless]), hidden = window("Закрытое")
        let floating = window("Плавающее")
        floating.level = .floating
        let shown = [viewer, panel, overlay, floating]
        shown.forEach { $0.orderFrontRegardless() }
        defer { shown.forEach { $0.orderOut(nil) } }
        XCTAssertEqual(DockGlue.ownWindows(shown + [hidden]).map(\.title), ["Трансляция · ПК"])
    }
}
