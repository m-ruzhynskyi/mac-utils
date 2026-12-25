import AppKit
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
        state.widgets = DockWidgetSpan(length: 200, revision: 1)
        XCTAssertEqual(state.cleaned { _ in false }.widgets, .none, "полосы виджетов нет вся, с «Монитором»")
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

    /// Фильтр не встал: карточку не открываем, просим снова; кончился эфир — показываем.
    func testVeilInsistsUntilHidden() {
        var live = true, answers = [false, false, true], asked = 0, isDone = false, again: (@MainActor () -> Void)?
        func ask() { DockVeil.insist(isLive: { live }, hide: { asked += 1; $0(answers.removeFirst()) }, later: { again = $0 }, done: { isDone = true }) }
        ask()
        XCTAssertFalse(isDone)
        again?()
        XCTAssertFalse(isDone)
        again?()
        XCTAssertTrue(isDone)
        XCTAssertEqual(asked, 3)
        (answers, isDone) = ([false], false)
        ask()
        live = false
        again?()
        XCTAssertTrue(isDone)
        XCTAssertEqual(asked, 4)
    }

    /// Карточку показали снова, пока трансляция её ещё не убрала: прозрачной она и остаётся.
    func testRepeatedShowDoesNotLiftVeil() {
        let window = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        var waiting: [@MainActor () -> Void] = [], live = true, shows = 0
        let veil = DockVeil(isLive: { live }, hideFromViewers: { waiting.append($0) })
        veil.reveal(window, isNew: true) { shows += 1 }
        veil.reveal(window, isNew: false) { shows += 1; XCTAssertEqual(window.alphaValue, 0) }
        XCTAssertEqual(window.alphaValue, 0)
        XCTAssertEqual(waiting.count, 1, "просим один раз")
        // Закрыли и открыли как новое: ответ на первую просьбу ко второй не относится.
        veil.reveal(window, isNew: true, alpha: 0.5) { shows += 1 }
        waiting[0]()
        XCTAssertEqual(window.alphaValue, 0)
        waiting[1]()
        XCTAssertEqual(window.alphaValue, 0.5)
        veil.reveal(window, isNew: false) { shows += 1 }
        XCTAssertEqual(window.alphaValue, 1, "уже убрано — показываем сразу")
        // Эфир кончился, ответа не дождались.
        veil.reveal(window, isNew: true) { shows += 1 }
        live = false
        veil.reveal(window, isNew: false) { shows += 1 }
        XCTAssertEqual(window.alphaValue, 1)
        XCTAssertEqual(shows, 6)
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
        var waiting: [@MainActor (Bool) -> Void] = []
        controller.isScreenLocked = { false }
        controller.environment = DockEnvironment(isChosenHidden: { _ in false }, isLive: { true }, hideFromViewers: { waiting.append($0) })
        controller.widgets = widgets
        widgets.onSpan = { [weak controller] in XCTAssertEqual(controller?.exposure.phase, .hidden, "полосу считаем, только пока панель скрыта от зрителей") }
        controller.start()
        defer { controller.stop() }
        try XCTSkipIf(controller.states.isEmpty, "нет экрана")
        func hasWidgets() -> Bool { controller.states.contains { !$0.widgets.isEmpty } || !widgets.strips.isEmpty }
        XCTAssertTrue(hasWidgets())

        controller.settings.showsOnStream = true
        XCTAssertEqual(controller.exposure.phase, .shown)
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
        waiting.removeFirst()(false)
        controller.widgetsChanged()
        XCTAssertFalse(hasWidgets(), "убрать панель не вышло — виджеты не возвращаются")
        let end = Date(timeIntervalSinceNow: 5)
        while waiting.isEmpty, Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        XCTAssertFalse(hasWidgets())
        try XCTUnwrap(waiting.first)(true)
        XCTAssertEqual(controller.exposure.phase, .hidden)
        XCTAssertTrue(hasWidgets())
        XCTAssertTrue(controller.windowNumbers.contains(90_001))
    }
}
