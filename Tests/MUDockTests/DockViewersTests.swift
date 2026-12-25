import Foundation
import MUCore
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

    private func shown() -> DockExposure {
        var exposure = DockExposure()
        exposure.after(wants: true)
        return exposure
    }

    /// Выбор окна, превью, подписи и карточки скрыты всегда; панели — пока не открыты зрителям.
    func testOnlyPanelsAreShown() {
        var exposure = DockExposure()
        XCTAssertEqual(exposure.hiddenNumbers(panels: [1, 2], others: [7, 8, 0, -1]), [1, 2, 7, 8])
        exposure.after(wants: true)
        XCTAssertEqual(exposure.hiddenNumbers(panels: [1, 2], others: [7, 8, 0, -1]), [7, 8])
        _ = exposure.before(wants: false, isLive: true, now: 0)
        XCTAssertEqual(exposure.hiddenNumbers(panels: [1, 2], others: [7, 8, 0, -1]), [1, 2, 7, 8])
    }

    /// Открываем после перерисовки, а возвращаем скрытое — только когда панель ушла из картинки.
    func testOrder() throws {
        var exposure = DockExposure()
        XCTAssertNil(exposure.before(wants: true, isLive: true, now: 0))
        XCTAssertTrue(exposure.isClean(wants: true))
        XCTAssertEqual(exposure.phase, .hidden, "ещё не перерисована — зрителям рано")
        exposure.after(wants: true)
        XCTAssertEqual(exposure.phase, .shown)

        let request = try XCTUnwrap(exposure.before(wants: false, isLive: true, now: 0), "просим убрать")
        exposure.after(wants: false)
        XCTAssertEqual(exposure.phase, .hiding)
        XCTAssertTrue(exposure.isClean(wants: false), "пока видят зрители, лишнее не возвращаем")
        XCTAssertNil(exposure.before(wants: false, isLive: true, now: 100), "ответа ещё нет — второй раз не просим")
        XCTAssertTrue(exposure.answered(request, isHidden: true, now: 100))
        XCTAssertFalse(exposure.isClean(wants: false))
        XCTAssertFalse(exposure.answered(request, isHidden: true, now: 100))
    }

    /// Фильтр не встал: панель остаётся без лишнего, просим снова, пока не выйдет.
    func testFailureKeepsPanelClean() throws {
        var exposure = shown()
        for attempt in 0..<5 {
            let now = Double(attempt) * 10
            let request = try XCTUnwrap(exposure.before(wants: false, isLive: true, now: now), "\(attempt)")
            XCTAssertFalse(exposure.answered(request, isHidden: false, now: now))
            XCTAssertTrue(exposure.isClean(wants: false))
            XCTAssertNil(exposure.before(wants: false, isLive: true, now: now + 0.5), "не чаще раза в секунду")
        }
        let last = try XCTUnwrap(exposure.before(wants: false, isLive: true, now: 100))
        XCTAssertTrue(exposure.answered(last, isHidden: true, now: 100))
        XCTAssertEqual(exposure.phase, .hidden)
    }

    /// «Выключил, включил, выключил»: ответ на первую просьбу ко второй не относится.
    func testAnswerBelongsToItsRequest() throws {
        var exposure = shown()
        let first = try XCTUnwrap(exposure.before(wants: false, isLive: true, now: 0))
        _ = exposure.before(wants: true, isLive: true, now: 0)
        exposure.after(wants: true)
        XCTAssertFalse(exposure.answered(first, isHidden: true, now: 0), "включили снова: опоздавший ответ ничего не прячет")
        XCTAssertEqual(exposure.phase, .shown)
        let second = try XCTUnwrap(exposure.before(wants: false, isLive: true, now: 0))
        XCTAssertFalse(exposure.answered(first, isHidden: true, now: 0))
        XCTAssertTrue(exposure.isClean(wants: false))
        XCTAssertTrue(exposure.answered(second, isHidden: true, now: 0))
    }

    func testEndOfBroadcast() {
        var exposure = shown()
        XCTAssertNil(exposure.before(wants: false, isLive: false, now: 0), "эфир кончился — просить некого")
        XCTAssertEqual(exposure.phase, .hidden, "в следующем эфире панель снова сначала чистим")
        exposure = shown()
        let request = exposure.before(wants: false, isLive: true, now: 0)
        _ = exposure.before(wants: false, isLive: false, now: 0)
        exposure.after(wants: true)
        XCTAssertFalse(exposure.answered(request ?? 0, isHidden: true, now: 0), "ответ прошлого эфира")
        XCTAssertEqual(exposure.phase, .shown)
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
        var live = true, waiting: [@MainActor (Bool) -> Void] = []
        controller.isScreenLocked = { false }
        controller.environment = DockEnvironment(isChosenHidden: { _ in false }, isLive: { live }, hideFromViewers: { waiting.append($0) })
        controller.start()
        defer { controller.stop() }
        XCTAssertEqual(controller.exposure.phase, .hidden, "по умолчанию зрители Dock не видят")
        controller.settings.showsOnStream = true
        XCTAssertEqual(controller.exposure.phase, .shown)
        waiting = []
        controller.settings.showsOnStream = false
        XCTAssertEqual(controller.exposure.phase, .hiding)
        XCTAssertEqual(waiting.count, 1)
        waiting.removeFirst()(false)
        XCTAssertEqual(controller.exposure.phase, .hiding, "фильтр не встал — лишнее не возвращаем")
        let end = Date(timeIntervalSinceNow: 5)
        while waiting.isEmpty, Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        XCTAssertEqual(waiting.count, 1, "просим снова сами")
        waiting.first?(true)
        XCTAssertEqual(controller.exposure.phase, .hidden)
        live = false
        controller.settings.showsOnStream = true
        XCTAssertEqual(controller.exposure.phase, .hidden, "эфира нет")
        live = true
        controller.settings.autoHide.toggle()
        XCTAssertEqual(controller.exposure.phase, .shown)
        controller.stop()
        XCTAssertEqual(controller.exposure.phase, .hidden)
    }
}
