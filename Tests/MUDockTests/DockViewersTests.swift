import Foundation
import MUCore
import SwiftUI
import XCTest
@testable import MUDock

/// «Показывать Dock в трансляции»: зрители видят только значки, и только то, что можно.
@MainActor
final class DockViewersTests: XCTestCase {
    func testOffByDefault() throws {
        XCTAssertFalse(DockSettings().showsOnStream)
        XCTAssertFalse(try JSONDecoder().decode(DockSettings.self, from: Data(#"{"autoHide":true}"#.utf8)).showsOnStream, "после обновления тоже")
        XCTAssertFalse(try JSONDecoder().decode(DockSettings.self, from: Data(#"{"showsOnStream":"да"}"#.utf8)).showsOnStream, "повреждённая запись не открывает")
        var settings = DockSettings()
        settings.showsOnStream = true
        XCTAssertTrue(try JSONDecoder().decode(DockSettings.self, from: JSONEncoder().encode(settings)).showsOnStream)
    }

    /// Выбор окна, превью, подписи и карточки скрыты всегда; панели — пока не открыты зрителям.
    func testOnlyPanelsAreShown() {
        for exposure in [DockExposure.hidden, .hiding] {
            XCTAssertEqual(exposure.hiddenNumbers(panels: [1, 2], others: [7, 8, 0, -1]), [1, 2, 7, 8])
        }
        XCTAssertEqual(DockExposure.shown.hiddenNumbers(panels: [1, 2], others: [7, 8, 0, -1]), [7, 8])
    }

    /// Открываем после перерисовки, а возвращаем скрытое — только когда панель ушла из картинки.
    func testOrder() {
        var exposure = DockExposure.hidden
        XCTAssertFalse(exposure.before(wants: true, isLive: true))
        XCTAssertTrue(exposure.isClean(wants: true))
        XCTAssertEqual(exposure, .hidden, "ещё не перерисована — зрителям рано")
        exposure.after(wants: true)
        XCTAssertEqual(exposure, .shown)

        XCTAssertTrue(exposure.before(wants: false, isLive: true), "просим убрать")
        exposure.after(wants: false)
        XCTAssertEqual(exposure, .hiding)
        XCTAssertTrue(exposure.isClean(wants: false), "пока видят зрители, лишнее не возвращаем")
        XCTAssertFalse(exposure.before(wants: false, isLive: true), "просим один раз")
        XCTAssertTrue(exposure.hid())
        XCTAssertFalse(exposure.isClean(wants: false))
        XCTAssertFalse(exposure.hid())
    }

    func testChangedMindAndEndOfBroadcast() {
        var exposure = DockExposure.shown
        _ = exposure.before(wants: false, isLive: true)
        _ = exposure.before(wants: true, isLive: true)
        exposure.after(wants: true)
        XCTAssertFalse(exposure.hid(), "включили снова: опоздавший ответ ничего не прячет")
        XCTAssertEqual(exposure, .shown)
        XCTAssertFalse(exposure.before(wants: false, isLive: false), "эфир кончился — просить некого")
        XCTAssertEqual(exposure, .hidden, "в следующем эфире панель снова сначала чистим")
    }

    /// Программы «Скрытого экрана» — и открытые, и закреплённые, и среди фоновых — зрителям не показываем.
    func testSecretAppsAreRemoved() {
        func item(_ id: String?, _ pid: pid_t?) -> DockItem { DockItem(pid: pid, bundleID: id, name: "", windows: [], isActive: false, isPinned: pid == nil) }
        var state = DockPanelState(displayID: 1, items: [item("a", 1), item("secret", 2), item("secret", nil), item(nil, 3)], isCovered: false, trash: .full)
        state.background = DockBackgroundTile(apps: [DockApp(pid: 5, name: "", bundleID: "secret"), DockApp(pid: 6, name: "", bundleID: "b")], suggested: 1)
        let clean = state.cleaned { id in id.map { $0 == "secret" } }
        XCTAssertEqual(clean.items.map(\.bundleID), ["a"], "без кода программы не знаем — тоже убираем")
        XCTAssertEqual(clean.background?.apps.map(\.bundleID), ["b"])
        XCTAssertEqual(clean.trash, .full)
    }

    /// Переключатель действует посреди эфира, без перезапуска; эфир — подменный.
    func testSwitchDuringBroadcast() throws {
        let suite = "dock-viewers-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let controller = DockController(store: DockSettingsStore(defaults), trash: DockTrash(state: { .empty }, open: {}, recycle: { _ in }),
                                        apps: DockAppList { [] }, input: { 0 })
        var live = true, waiting: [@MainActor () -> Void] = []
        controller.isScreenLocked = { false }
        controller.environment = DockEnvironment(isChosenHidden: { _ in false }, isLive: { live }, hideFromViewers: { waiting.append($0) })
        controller.start()
        defer { controller.stop() }
        XCTAssertEqual(controller.exposure, .hidden, "по умолчанию зрители Dock не видят")
        controller.settings.showsOnStream = true
        XCTAssertEqual(controller.exposure, .shown)
        waiting = []
        controller.settings.showsOnStream = false
        XCTAssertEqual(controller.exposure, .hiding)
        XCTAssertEqual(waiting.count, 1)
        waiting.forEach { $0() }
        XCTAssertEqual(controller.exposure, .hidden)
        live = false
        controller.settings.showsOnStream = true
        XCTAssertEqual(controller.exposure, .hidden, "эфира нет")
        live = true
        controller.settings.autoHide.toggle()
        XCTAssertEqual(controller.exposure, .shown)
        controller.stop()
        XCTAssertEqual(controller.exposure, .hidden)
    }

    private final class Widgets: DockWidgets {
        var strips: [DockWidgetStrip] = [], views = 0, onSpan: () -> Void = {}
        var busyDisplay: CGDirectDisplayID? { nil }
        var windowNumbers: Set<Int> { [90_001] }
        func closeCard() {}
        func span(display: CGDirectDisplayID, placement: DockPlacement, iconSize: CGFloat, hasTrash: Bool, limit: CGFloat) -> DockWidgetSpan {
            onSpan()
            return DockWidgetSpan(length: 100, revision: 1, iconSize: iconSize, limit: limit)
        }
        func view(display: CGDirectDisplayID, placement: DockPlacement, baseSize: CGFloat, iconSize: CGFloat, hasTrash: Bool, limit: CGFloat, hidesTips: Bool) -> AnyView {
            views += 1
            return AnyView(Color.clear.frame(width: 100, height: 48))
        }
        func update(_ strips: [DockWidgetStrip], cursor: CGPoint) { self.strips = strips }
    }

    /// Мини-окна и «Музыка» — содержимое чужих окон: на панели, которую видят зрители, их нет.
    func testWidgetsAreNeverShownToViewers() throws {
        let suite = "dock-viewers-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let controller = DockController(store: DockSettingsStore(defaults), trash: DockTrash(state: { .empty }, open: {}, recycle: { _ in }),
                                        apps: DockAppList { [] }, input: { 0 }), widgets = Widgets()
        var waiting: [@MainActor () -> Void] = []
        controller.isScreenLocked = { false }
        controller.environment = DockEnvironment(isChosenHidden: { _ in false }, isLive: { true }, hideFromViewers: { waiting.append($0) })
        controller.widgets = widgets
        widgets.onSpan = { [weak controller] in XCTAssertEqual(controller?.exposure, .hidden, "полосу считаем, только пока панель скрыта от зрителей") }
        controller.start()
        defer { controller.stop() }
        try XCTSkipIf(controller.states.isEmpty, "нет экрана")
        func hasWidgets() -> Bool { controller.states.contains { !$0.widgets.isEmpty } || !widgets.strips.isEmpty }
        XCTAssertTrue(hasWidgets())

        controller.settings.showsOnStream = true
        XCTAssertEqual(controller.exposure, .shown)
        XCTAssertFalse(hasWidgets())
        XCTAssertTrue(controller.windowNumbers.contains(90_001), "карточки и вытащенные окна скрыты всегда")
        // Плитка просит перерисовку сама: на чистую панель она не возвращается.
        let views = widgets.views
        controller.widgetsChanged()
        XCTAssertFalse(hasWidgets())
        XCTAssertEqual(widgets.views, views)

        waiting = []
        controller.settings.showsOnStream = false
        controller.widgetsChanged()
        XCTAssertFalse(hasWidgets(), "панель ещё в картинке")
        XCTAssertEqual(waiting.count, 1)
        waiting.forEach { $0() }
        XCTAssertEqual(controller.exposure, .hidden)
        XCTAssertTrue(hasWidgets())
        XCTAssertTrue(controller.windowNumbers.contains(90_001))
    }
}
