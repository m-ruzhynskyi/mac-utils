import AppKit
import XCTest
@testable import MUDock

/// Нагрузка: программы читаются по событиям, опрос в покое редкий, на заблокированном экране стоит.
@MainActor
final class DockPaceTests: XCTestCase {
    func testPace() {
        var pace = DockPace(now: 100)
        func interval(_ now: TimeInterval, input: TimeInterval = 60, isBusy: Bool = false) -> TimeInterval { pace.interval(now: now, input: input, isBusy: isBusy) }
        XCTAssertEqual(interval(101), DockPace.fast)
        XCTAssertEqual(interval(104), DockPace.slow)
        XCTAssertEqual(interval(104, input: 1), DockPace.fast, "человек работает")
        XCTAssertEqual(interval(104, isBusy: true), DockPace.fast)
        pace.wake(110)
        pace.wake(105)
        XCTAssertEqual(interval(112), DockPace.fast)
        XCTAssertEqual(interval(114), DockPace.slow)
        func isDue(_ now: TimeInterval, input: TimeInterval) -> Bool { pace.isDue(now: now, read: 120, input: input, isBusy: false) }
        XCTAssertFalse(isDue(120.25, input: 60))
        XCTAssertFalse(isDue(120.75, input: 60))
        XCTAssertTrue(isDue(121, input: 60))
        XCTAssertTrue(isDue(120.25, input: 0.1), "нажали клавишу после паузы — читаем сразу")
    }

    func testAppsAreReadOnlyAfterEvents() {
        var reads = 0
        let list = DockAppList { reads += 1; return [DockAppList.Entry(app: DockApp(pid: 1, name: "A"), policy: .regular, isHidden: false)] }
        for tick in 0..<16 { XCTAssertEqual(list.list(now: 100 + Double(tick) * 0.25).count, 1) }
        XCTAssertEqual(reads, 1, "четыре секунды опроса — одно чтение")
        list.invalidate()
        _ = list.list(now: 104)
        XCTAssertEqual(reads, 2)
        _ = list.list(now: 104 + DockAppList.keep)
        XCTAssertEqual(reads, 3, "и раз в 5 с на всякий случай")
    }

    private func controller(input: @escaping () -> TimeInterval, apps: DockAppList? = nil) throws -> DockController {
        let suite = "dock-pace-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return DockController(store: DockSettingsStore(defaults), trash: DockTrash(state: { .empty }, open: {}, recycle: { _ in }), apps: apps, input: input)
    }

    /// Погас и заблокирован сразу: опрос возвращается, только когда кончились обе причины.
    func testPauses() throws {
        var reads = 0
        let controller = try controller(input: { 0 }, apps: DockAppList { reads += 1; return [] })
        controller.isScreenLocked = { false }
        controller.pause(.locked, true)
        XCTAssertNil(controller.pollInterval, "выключен")
        controller.start()
        XCTAssertEqual(controller.pollInterval, DockPace.fast)
        controller.pause(.locked, true)
        XCTAssertNil(controller.pollInterval)
        controller.pause(.asleep, true)
        controller.pause(.asleep, false)
        XCTAssertNil(controller.pollInterval, "экран включился, но ещё заблокирован")
        let before = reads
        controller.settings.autoHide.toggle()
        XCTAssertEqual(reads, before, "на паузе ничего не читаем")
        controller.pause(.locked, false)
        XCTAssertEqual(controller.pollInterval, DockPace.fast)
        controller.stop()
        controller.pause(.locked, false)
        XCTAssertNil(controller.pollInterval)
    }

    /// Заблокировали, а уведомления не было: ничего не читаем.
    func testLockWithoutNotification() throws {
        var reads = 0
        let controller = try controller(input: { 0 }, apps: DockAppList { reads += 1; return [] })
        controller.isScreenLocked = { true }
        controller.start()
        XCTAssertEqual(reads, 0)
        controller.stop()
    }

    /// В покое опрос сам становится редким, а от движения мыши и клавиш — снова частым.
    func testCalmsDown() async throws {
        var input: TimeInterval = 60
        let controller = try controller(input: { input }, apps: DockAppList { [] })
        controller.isScreenLocked = { false }
        controller.start()
        defer { controller.stop() }
        func wait(_ interval: TimeInterval, _ limit: TimeInterval) async throws {
            let end = Date(timeIntervalSinceNow: limit)
            while controller.pollInterval != interval, Date() < end { try await Task.sleep(nanoseconds: 50_000_000) }
            XCTAssertEqual(controller.pollInterval, interval)
        }
        try await wait(DockPace.slow, 8)
        input = 0
        try await wait(DockPace.fast, 3)
    }
}
