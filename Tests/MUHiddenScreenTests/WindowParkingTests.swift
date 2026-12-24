import CoreGraphics
import XCTest
@testable import MUHiddenScreen

/// Окна, убранные мини-окном: всегда возвращаются. Ни дисплеев, ни чужих окон тесты не трогают.
@MainActor
final class WindowParkingTests: XCTestCase {
    private final class Host: DisplayHosting {
        let name = "test"
        var size = CGSize.zero
        var isClosed = false
        var ready: ((Result<CGDirectDisplayID, Error>) -> Void)?
        var lost: (() -> Void)?
        let fails: Bool
        init(fails: Bool) { self.fails = fails }
        func open(size: CGSize, apps: [String], onReady: @escaping (Result<CGDirectDisplayID, Error>) -> Void, onLost: @escaping () -> Void) {
            self.size = size
            XCTAssertEqual(apps, [], "помощник при падении Mac Utils не должен прятать программы")
            lost = onLost
            onReady(fails ? .failure(DisplayHostError.helperMissing) : .success(77))
        }
        func update(apps: [String]) {}
        func close(hiding: Bool) { isClosed = true; XCTAssertFalse(hiding) }
    }

    private let main = CGRect(x: 0, y: 0, width: 1710, height: 1112), side = CGRect(x: -1135, y: 0, width: 1135, height: 789)
    private let hidden = CGRect(x: 1710, y: 1072, width: 1710, height: 1112)
    private var screens: [CGRect] = []
    private var windows: [HiddenWindowInfo] = []
    private var hosts: [Host] = []
    private var fails = false
    private var stuck: Set<CGWindowID> = []
    private var front: pid_t = 1
    private var focused: CGWindowID?
    private var activated: [pid_t] = []
    private var pointer = CGPoint(x: 5, y: 5)
    private var isLocked = false
    private var canMove = true
    private var now: TimeInterval = 0
    /// Окна, которых сейчас нет на экране: свёрнутые, спрятанные, на другом рабочем столе.
    private var away: Set<CGWindowID> = []
    private var secret: Set<String> = []
    private var concealed: [pid_t] = []
    /// Все места, где окно побывало.
    private var path: [CGWindowID: [CGRect]] = [:]

    override func setUp() async throws {
        screens = [main, side]
        windows = [window(10, pid: 5, CGRect(x: 100, y: 80, width: 900, height: 700)), window(20, pid: 6, CGRect(x: 0, y: 40, width: 500, height: 400))]
    }

    private func window(_ id: CGWindowID, pid: pid_t, _ frame: CGRect) -> HiddenWindowInfo { HiddenWindowInfo(id: id, pid: pid, bundleID: "a.\(pid)", frame: frame, layer: 0) }
    private func frame(_ id: CGWindowID) -> CGRect? { windows.first { $0.id == id }?.frame }

    private func parking() -> WindowParking {
        var system = ParkingSystem()
        system.host = { let host = Host(fails: self.fails); self.hosts.append(host); return host }
        system.settle = { _ in self.hidden }
        system.physical = { self.screens }
        system.windows = { self.windows.filter { !self.away.contains($0.id) } }
        system.find = { id in self.windows.first { $0.id == id } }
        system.bounds = { _ in self.hidden }
        system.isSecret = { $0.map(self.secret.contains) ?? !self.secret.isEmpty }
        system.hide = { pid in self.concealed.append(pid); self.away.formUnion(self.windows.filter { $0.pid == pid }.map(\.id)) }
        system.move = { window, origin, size in
            guard !self.stuck.contains(window.id), let index = self.windows.firstIndex(where: { $0.id == window.id }) else { return false }
            self.windows[index].frame = CGRect(origin: origin, size: size)
            self.path[window.id, default: []].append(self.windows[index].frame)
            return true
        }
        system.focused = { _ in self.focused }
        system.front = { self.front }
        system.activate = { self.activated.append($0) }
        system.pointer = { self.pointer }
        system.warp = { self.pointer = $0 }
        system.isLocked = { self.isLocked }
        system.canMove = { self.canMove }
        system.now = { self.now }
        system.usesTimer = false
        return WindowParking(system: system)
    }

    func testParkAndReturnExactly() async {
        let parking = parking(), home = frame(10)
        let failure = await parking.park(10, pid: 5)
        XCTAssertNil(failure)
        XCTAssertEqual(parking.homes, [10: home])
        XCTAssertTrue(hidden.contains(frame(10) ?? .zero), "на настоящих экранах не осталось ни полоски")
        XCTAssertEqual(hosts[0].size, main.size)
        XCTAssertTrue(parking.unpark(10))
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(parking.homes, [:])
    }

    /// Дисплей не создаётся заново при каждом «убрать»: экран не мигает. Долго не нужен — снимается.
    func testDisplayStaysWarmThenGoes() async {
        let parking = parking()
        _ = await parking.park(10, pid: 5)
        parking.unpark(10)
        _ = await parking.park(20, pid: 6)
        parking.unpark(20)
        XCTAssertEqual(hosts.count, 1)
        parking.check()
        XCTAssertFalse(hosts[0].isClosed)
        now = ParkingRules.idleLimit
        parking.check()
        XCTAssertTrue(hosts[0].isClosed)
        XCTAssertFalse(parking.isOpen)
    }

    func testShutdownReturnsEverything() async {
        let parking = parking(), homes = [frame(10), frame(20)]
        _ = await parking.park(10, pid: 5)
        _ = await parking.park(20, pid: 6)
        parking.shutdown()
        XCTAssertEqual([frame(10), frame(20)], homes)
        XCTAssertTrue(hosts[0].isClosed)
    }

    /// Помощник умер или macOS сняла дисплей: окна она уже перенесла куда придётся, ставим точно.
    func testLostDisplayReturnsWindows() async {
        let parking = parking(), home = frame(10)
        var changes = 0
        _ = await parking.park(10, pid: 5)
        parking.onChange = { changes += 1 }
        windows[0].frame.origin = CGPoint(x: 700, y: 300)
        hosts[0].lost?()
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(parking.homes, [:])
        XCTAssertGreaterThan(changes, 0)
    }

    /// Окно само не вернулось — снимаем дисплей, и его возвращает macOS.
    func testStuckWindowReleasesDisplay() async {
        let parking = parking()
        _ = await parking.park(10, pid: 5)
        stuck = [10]
        XCTAssertFalse(parking.unpark(10))
        XCTAssertTrue(hosts[0].isClosed)
    }

    func testFailuresLeaveWindowInPlace() async {
        let parking = parking(), home = frame(10)
        canMove = false
        var failure = await parking.park(10, pid: 5)
        XCTAssertEqual(failure, .noAccess)
        canMove = true
        failure = await parking.park(99, pid: 5)
        XCTAssertEqual(failure, .notHere)
        XCTAssertEqual(hosts.count, 0, "дисплей зря не создаём")
        fails = true
        failure = await parking.park(10, pid: 5)
        XCTAssertEqual(failure, .display)
        fails = false
        stuck = [10]
        failure = await parking.park(10, pid: 5)
        XCTAssertEqual(failure, .notMoved)
        stuck = []
        windows[0].frame = main
        failure = await parking.park(10, pid: 5)
        XCTAssertEqual(failure, .notHere, "полноэкранное")
        windows[0].frame = home ?? .zero
        XCTAssertEqual(parking.homes, [:])
    }

    /// Монитор, где стояло окно, отключили: возвращаем на главный, а не в пустоту.
    func testMonitorGone() async {
        windows[0].frame = CGRect(x: -1000, y: 50, width: 600, height: 400)
        let parking = parking()
        _ = await parking.park(10, pid: 5)
        screens = [main]
        parking.check()
        parking.check()
        XCTAssertEqual(parking.homes.count, 1, "миг перестройки — ещё не смена мониторов")
        parking.check()
        XCTAssertEqual(parking.homes, [:])
        XCTAssertTrue(main.contains(frame(10)?.origin ?? .zero))
        XCTAssertTrue(hosts[0].isClosed)
    }

    func testLockedScreenIsLeftAlone() async {
        let parking = parking()
        _ = await parking.park(10, pid: 5)
        isLocked = true
        windows = []
        screens = []
        for _ in 0..<5 { parking.check() }
        XCTAssertEqual(parking.homes.count, 1)
    }

    /// Человек сам перешёл в убранное окно (⌘Tab): возвращаем. Сразу после «убрать» — нет: сначала он должен из него уйти.
    func testGoingToWindowReturnsIt() async {
        let parking = parking(), home = frame(10)
        (front, focused) = (5, 10)
        _ = await parking.park(10, pid: 5)
        XCTAssertEqual(activated, [6], "клавиши не уходят в невидимое окно")
        parking.check()
        XCTAssertEqual(parking.homes.count, 1)
        front = 6
        parking.check()
        front = 5
        parking.check()
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(parking.homes, [:])
    }

    /// Впереди другое окно той же программы: убранное остаётся.
    func testOtherWindowOfSameAppDoesNotReturnIt() async {
        let parking = parking()
        _ = await parking.park(10, pid: 5)
        (front, focused) = (5, 11)
        parking.check()
        parking.check()
        XCTAssertEqual(parking.homes.count, 1)
    }

    /// Программа открыла рядом новое окно: на невидимом дисплее его не оставляем.
    func testStrayWindowComesBack() async {
        let parking = parking()
        _ = await parking.park(10, pid: 5)
        windows.append(window(30, pid: 5, CGRect(x: hidden.minX + 50, y: hidden.minY + 50, width: 300, height: 200)))
        parking.check()
        XCTAssertTrue(main.contains(frame(30) ?? .zero))
        XCTAssertEqual(Array(parking.homes.keys), [10])
    }

    func testClosedWindowIsForgotten() async {
        let parking = parking()
        _ = await parking.park(10, pid: 5)
        windows.removeAll { $0.id == 10 }
        parking.check()
        XCTAssertEqual(parking.homes, [:])
    }

    // MARK: Звонок со «Скрытым экраном»

    private func wasOnRealScreen(_ id: CGWindowID) -> Bool { (path[id] ?? []).contains { place in screens.contains { $0.intersects(place) } } }

    /// Чем бы ни было вызвано возвращение, во время звонка тайное окно на настоящий монитор не выходит, а после — на своём месте.
    func testSecretWindowWaitsForEndOfCall() async {
        let parking = parking(), home = frame(10)
        _ = await parking.park(10, pid: 5)
        secret = ["a.5"]
        XCTAssertTrue(parking.isHeld(10))
        XCTAssertFalse(parking.unpark(10))
        // Человек сам перешёл в окно.
        front = 6
        parking.check()
        (front, focused) = (5, 10)
        parking.check()
        // Подключили монитор.
        screens = [main]
        for _ in 0..<4 { parking.check() }
        XCTAssertFalse(wasOnRealScreen(10))
        XCTAssertEqual(parking.homes, [10: home])
        XCTAssertFalse(hosts[0].isClosed)
        secret = []
        parking.check()
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(parking.homes, [:])
    }

    /// Обычное окно рядом с тайным возвращается, тайное — нет.
    func testMonitorsChangedDuringCall() async {
        let parking = parking(), home = frame(20)
        _ = await parking.park(10, pid: 5)
        _ = await parking.park(20, pid: 6)
        secret = ["a.5"]
        screens = [main]
        for _ in 0..<3 { parking.check() }
        XCTAssertEqual(frame(20), home)
        XCTAssertEqual(Array(parking.homes.keys), [10])
        XCTAssertFalse(wasOnRealScreen(10))
    }

    /// Дисплея не станет, а звонок идёт: программу прячем целиком до того, как macOS выложит её окна.
    func testSecretAppIsHiddenWhenDisplayGoes() async {
        for isLost in [false, true] {
            (away, concealed, secret, path) = ([], [], [], [:])
            let parking = parking(), home = frame(20)
            _ = await parking.park(10, pid: 5)
            _ = await parking.park(20, pid: 6)
            secret = ["a.5"]
            if isLost { hosts.last?.lost?() } else { parking.shutdown() }
            XCTAssertEqual(concealed, [5])
            XCTAssertFalse(wasOnRealScreen(10))
            XCTAssertEqual(frame(20), home)
            XCTAssertFalse(parking.isOpen)
            windows[0].frame = CGRect(x: 100, y: 80, width: 900, height: 700)
        }
    }

    /// Новое окно тайной программы на невидимом дисплее остаётся там, и дисплей из-за него не снимаем.
    func testSecretStrayStays() async {
        let parking = parking()
        _ = await parking.park(20, pid: 6)
        windows.append(window(30, pid: 5, CGRect(x: hidden.minX + 50, y: hidden.minY + 50, width: 300, height: 200)))
        secret = ["a.5"]
        parking.unpark(20)
        now = ParkingRules.idleLimit * 2
        parking.check()
        XCTAssertFalse(wasOnRealScreen(30))
        XCTAssertFalse(hosts[0].isClosed)
        secret = []
        parking.check()
        XCTAssertTrue(main.contains(frame(30) ?? .zero))
    }

    func testSecretWindowIsNotParked() async {
        let parking = parking()
        secret = ["a.5"]
        let failure = await parking.park(10, pid: 5)
        XCTAssertEqual(failure, .notHere)
        XCTAssertEqual(hosts.count, 0)
    }

    // MARK: Окна нет на экране

    /// Свернули, спрятали или перешли на другой рабочий стол: место не забыто.
    func testAwayWindowKeepsItsHome() async {
        let parking = parking(), home = frame(10)
        _ = await parking.park(10, pid: 5)
        away = [10]
        now = ParkingRules.idleLimit * 2
        parking.check()
        XCTAssertEqual(parking.homes, [10: home])
        // Свёрнутое двигается и так.
        XCTAssertTrue(parking.unpark(10))
        XCTAssertEqual(frame(10), home)
    }

    /// Сейчас не сдвинуть — вернём, когда появится.
    func testAwayWindowReturnsLater() async {
        let parking = parking(), home = frame(10)
        _ = await parking.park(10, pid: 5)
        (away, stuck) = ([10], [10])
        XCTAssertFalse(parking.unpark(10))
        XCTAssertFalse(hosts[0].isClosed, "дисплей из-за него не снимаем")
        parking.check()
        XCTAssertEqual(parking.homes, [10: home])
        (away, stuck) = ([], [])
        parking.check()
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(parking.homes, [:])
    }

    /// Закрытое окно, которое программа держит в памяти, дисплей навсегда не занимает.
    func testWindowKeptInMemoryIsForgotten() async {
        let parking = parking()
        _ = await parking.park(10, pid: 5)
        (away, stuck) = ([10], [10])
        parking.unpark(10)
        parking.check()
        now = ParkingRules.idleLimit
        parking.check()
        XCTAssertEqual(parking.homes, [:])
        now *= 2
        parking.check()
        XCTAssertTrue(hosts[0].isClosed)
    }

    /// Одно не вернулось — остальные ставим на их места до того, как снять дисплей.
    func testOthersReturnWhenOneIsStuck() async {
        let parking = parking(), home = frame(20)
        _ = await parking.park(10, pid: 5)
        _ = await parking.park(20, pid: 6)
        stuck = [10]
        XCTAssertFalse(parking.unpark(10))
        XCTAssertEqual(frame(20), home)
        XCTAssertTrue(hosts[0].isClosed)
        XCTAssertEqual(parking.homes, [:])
    }

    func testFloatingStrayComesBack() async {
        let parking = parking()
        _ = await parking.park(10, pid: 5)
        var panel = window(30, pid: 5, CGRect(x: hidden.minX + 50, y: hidden.minY + 50, width: 300, height: 200))
        panel.layer = 3
        windows.append(panel)
        parking.check()
        XCTAssertTrue(main.contains(frame(30) ?? .zero))
    }

    func testPointerIsKeptOut() async {
        let parking = parking()
        _ = await parking.park(10, pid: 5)
        pointer = CGPoint(x: hidden.minX + 10, y: hidden.minY + 10)
        parking.guardPointer()
        XCTAssertTrue(main.contains(pointer))
    }

    func testSizeCoversWindowAndItsScreen() {
        XCTAssertEqual(ParkingRules.displaySize(for: CGRect(x: 0, y: 0, width: 2000, height: 500), physical: [main]), CGSize(width: 2000, height: 1112))
        XCTAssertEqual(ParkingRules.displaySize(for: CGRect(x: -900, y: 0, width: 400, height: 300), physical: [main, side]), CGSize(width: 1135, height: 789))
    }

    func testTwoOwnDisplaysDoNotOverlap() {
        let size = CGSize(width: 1440, height: 900), first = CGRect(origin: HiddenScreenGeometry.cornerOrigin(size: size, beside: [main]), size: size)
        let second = CGRect(origin: HiddenScreenGeometry.cornerOrigin(size: size, beside: [main], others: [first]), size: size)
        XCTAssertFalse(first.intersects(second))
        XCTAssertGreaterThan(HiddenScreenGeometry.sharedEdgeLength(first, second), 0)
    }
}
