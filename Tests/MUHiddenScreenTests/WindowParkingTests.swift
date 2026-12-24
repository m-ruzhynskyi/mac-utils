import CoreGraphics
import XCTest
@testable import MUHiddenScreen

/// Окна, убранные мини-окном за край экрана: видна только полоска, и они всегда возвращаются. Чужих окон тесты не трогают.
@MainActor
final class WindowParkingTests: XCTestCase {
    private let main = CGRect(x: 0, y: 0, width: 1710, height: 1112), side = CGRect(x: -1135, y: 0, width: 1135, height: 789)
    private var screens: [CGRect] = []
    private var windows: [HiddenWindowInfo] = []
    private var stuck: Set<CGWindowID> = []
    /// Программа ставит окно левее, чем просили.
    private var shift: CGFloat = 0
    private var front: pid_t = 1
    private var focused: CGWindowID?
    private var activated: [pid_t] = []
    private var isLocked = false
    private var canMove = true
    private var now: TimeInterval = 0
    /// Окна, которых сейчас нет на экране: свёрнутые, спрятанные, на другом рабочем столе.
    private var away: Set<CGWindowID> = []
    private var secret: Set<String> = []
    private var handed: [CGWindowID: CGRect] = [:]
    private var saved: [ParkedWindow] = []
    private var isGuarded = false

    override func setUp() async throws {
        screens = [main, side]
        windows = [window(10, pid: 5, CGRect(x: 100, y: 80, width: 900, height: 700)), window(20, pid: 6, CGRect(x: 0, y: 40, width: 500, height: 400))]
    }

    private func window(_ id: CGWindowID, pid: pid_t, _ frame: CGRect) -> HiddenWindowInfo { HiddenWindowInfo(id: id, pid: pid, bundleID: "a.\(pid)", frame: frame, layer: 0) }
    private func frame(_ id: CGWindowID) -> CGRect? { windows.first { $0.id == id }?.frame }
    private func place(_ id: CGWindowID, _ frame: CGRect) { windows = windows.map { $0.id == id ? window(id, pid: $0.pid, frame) : $0 } }
    private func isTucked(_ id: CGWindowID) -> Bool { frame(id).map { ParkingRules.isTucked($0, physical: screens) } ?? false }

    private func parking() -> WindowParking {
        var system = ParkingSystem()
        system.physical = { self.screens }
        system.windows = { self.windows.filter { !self.away.contains($0.id) } }
        system.find = { id in self.windows.first { $0.id == id } }
        system.isSecret = { $0.map(self.secret.contains) ?? !self.secret.isEmpty }
        system.handOver = { self.handed[$0] = $1 }
        system.move = { window, origin, size in
            guard !self.stuck.contains(window.id), self.frame(window.id) != nil else { return false }
            self.place(window.id, CGRect(origin: CGPoint(x: origin.x - self.shift, y: origin.y), size: size))
            return true
        }
        system.focused = { _ in self.focused }
        system.front = { self.front }
        system.activate = { self.activated.append($0) }
        system.isLocked = { self.isLocked }
        system.canMove = { self.canMove }
        system.now = { self.now }
        system.usesTimer = false
        system.load = { self.saved }
        system.save = { self.saved = $0 }
        system.guardWindows = { self.isGuarded = $0 }
        return WindowParking(system: system)
    }

    func testParkAndReturnExactly() {
        let parking = parking(), home = frame(10)
        XCTAssertNil(parking.park(10, pid: 5))
        XCTAssertEqual(parking.homes, [10: home])
        XCTAssertEqual(frame(10), CGRect(x: 1709, y: 1052, width: 900, height: 700), "в углу видна полоска 1 pt")
        XCTAssertEqual(saved.map(\.id), [10])
        XCTAssertTrue(isGuarded)
        parking.check()
        XCTAssertEqual(parking.homes, [10: home])
        XCTAssertTrue(parking.unpark(10))
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(parking.homes, [:])
        XCTAssertEqual(saved, [])
        XCTAssertFalse(isGuarded)
    }

    /// На соседний монитор окно не выходит, где бы тот ни стоял.
    func testSpotsNeverReachOtherDisplay() {
        let size = CGSize(width: 900, height: 700), right = CGRect(x: 1710, y: 0, width: 1920, height: 1080), below = CGRect(x: 0, y: 1112, width: 1710, height: 900)
        for screens in [[main], [main, side], [main, side, right], [main, below], [main, right, below]] {
            for home in screens {
                let spots = ParkingRules.spots(for: CGRect(origin: home.origin, size: size), physical: screens)
                XCTAssertFalse(spots.isEmpty, "\(screens)")
                for spot in spots { XCTAssertTrue(ParkingRules.isTucked(CGRect(origin: spot, size: size), physical: screens)) }
            }
        }
        XCTAssertFalse(ParkingRules.isTucked(CGRect(x: 1700, y: 1052, width: 900, height: 700), physical: [main]))
    }

    /// Два окна не закрывают полоски друг друга, а закрытая другим окном полоска переезжает.
    func testStripStaysVisible() {
        let parking = parking()
        _ = parking.park(10, pid: 5)
        _ = parking.park(20, pid: 6)
        XCTAssertNotEqual(frame(10)?.minX, frame(20)?.minX)
        XCTAssertTrue(isTucked(10) && isTucked(20))
        windows.insert(window(30, pid: 7, main), at: 0)
        parking.check()
        for id in [CGWindowID(10), 20] {
            XCTAssertFalse(ParkingRules.isCovered(frame(id) ?? .zero, by: [main], physical: screens))
            XCTAssertTrue(isTucked(id))
        }
        XCTAssertEqual(parking.homes.count, 2)
        // Закрыто всё — окно остаётся убранным и по углам не бегает.
        windows.insert(window(31, pid: 7, side), at: 0)
        let before = [frame(10), frame(20)]
        parking.check()
        XCTAssertEqual([frame(10), frame(20)], before)
    }

    func testFailuresLeaveWindowInPlace() {
        let parking = parking(), home = frame(10)
        canMove = false
        XCTAssertEqual(parking.park(10, pid: 5), .noAccess)
        canMove = true
        XCTAssertEqual(parking.park(99, pid: 5), .notHere)
        stuck = [10]
        XCTAssertEqual(parking.park(10, pid: 5), .notMoved)
        // Программа оставляет на экране больше полоски: так не прячем.
        (stuck, shift) = ([], 40)
        XCTAssertEqual(parking.park(10, pid: 5), .notMoved)
        shift = 0
        place(10, main)
        XCTAssertEqual(parking.park(10, pid: 5), .notHere, "на весь экран")
        place(10, home ?? .zero)
        secret = ["a.5"]
        XCTAssertEqual(parking.park(10, pid: 5), .notHere)
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(parking.homes, [:])
        XCTAssertEqual(saved, [])
        XCTAssertFalse(isGuarded)
    }

    /// Выход: всё на месте, сторож снят раньше. Не отдала программа — запись остаётся, и окно вернётся при следующем запуске.
    func testShutdownReturnsEverything() {
        let parking = parking(), homes = [frame(10), frame(20)]
        _ = parking.park(10, pid: 5)
        _ = parking.park(20, pid: 6)
        stuck = [20]
        parking.shutdown()
        XCTAssertEqual(frame(10), homes[0])
        XCTAssertEqual(saved.map(\.id), [20])
        XCTAssertFalse(isGuarded)
        parking.shutdown()
        XCTAssertEqual(saved.map(\.id), [20])
        stuck = []
        self.parking().recover()
        XCTAssertEqual(frame(20), homes[1])
        XCTAssertEqual(saved, [])
    }

    /// Упали: новый запуск возвращает окна по файлу. Экран заблокирован — после разблокировки.
    func testRecoversAfterCrash() {
        let home = frame(10)
        _ = parking().park(10, pid: 5)
        saved.append(ParkedWindow(id: 99, pid: 5, bundleID: "a.5", home: .zero))
        let next = parking()
        isLocked = true
        next.recover()
        XCTAssertTrue(isTucked(10))
        isLocked = false
        next.check()
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(next.homes, [:])
        XCTAssertEqual(saved, [])
    }

    func testFileKeepsPlaces() {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/parked.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let window = ParkedWindow(id: 10, pid: 5, bundleID: nil, home: main)
        XCTAssertEqual(ParkingFile.load(url), [])
        ParkingFile.save([window], to: url)
        XCTAssertEqual(ParkingFile.load(url), [window])
        ParkingFile.save([], to: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testMonitorsChanged() {
        let parking = parking(), home = frame(10)
        _ = parking.park(10, pid: 5)
        screens = [main]
        for _ in 0..<2 { parking.check() }
        XCTAssertTrue(isTucked(10), "миг перестройки")
        parking.check()
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(parking.homes, [:])
    }

    func testMonitorGoneReturnsToMain() {
        let parking = parking()
        place(10, CGRect(x: -1000, y: 80, width: 800, height: 600))
        _ = parking.park(10, pid: 5)
        XCTAssertTrue(isTucked(10))
        screens = [main]
        parking.unpark(10)
        XCTAssertTrue(main.contains(frame(10) ?? .zero))
    }

    /// Переход в убранное окно — просьба вернуть; другое окно той же программы — нет.
    func testGoingToWindowReturnsIt() {
        let parking = parking(), home = frame(10)
        (front, focused) = (5, 10)
        _ = parking.park(10, pid: 5)
        XCTAssertEqual(activated, [6], "клавиши не уходят в невидимое")
        parking.check()
        XCTAssertTrue(isTucked(10), "ещё не успели уйти")
        focused = 11
        parking.check()
        XCTAssertTrue(isTucked(10))
        focused = 10
        parking.check()
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(parking.homes, [:])
    }

    func testMovedAndClosedWindowsAreForgotten() {
        let parking = parking()
        _ = parking.park(10, pid: 5)
        _ = parking.park(20, pid: 6)
        windows.removeAll { $0.id == 20 }
        let own = CGRect(x: 300, y: 200, width: 900, height: 700)
        place(10, own)
        for _ in 0..<3 { parking.check() }
        XCTAssertEqual(parking.homes, [:])
        XCTAssertEqual(frame(10), own, "вернули сами — не двигаем")
    }

    // MARK: Звонок со «Скрытым экраном»

    /// Чем бы ни было вызвано возвращение, во время звонка тайное окно не трогаем, а после — на своём месте.
    func testSecretWindowWaitsForEndOfCall() {
        let parking = parking(), home = frame(10), hidden = CGRect(x: 1710, y: 1072, width: 900, height: 700)
        _ = parking.park(10, pid: 5)
        secret = ["a.5"]
        // «Скрытый экран» забрал его к себе.
        place(10, hidden)
        XCTAssertTrue(parking.isHeld(10))
        XCTAssertFalse(parking.unpark(10))
        front = 6
        parking.check()
        (front, focused) = (5, 10)
        parking.check()
        screens = [main]
        for _ in 0..<4 { parking.check() }
        XCTAssertEqual(frame(10), hidden)
        XCTAssertEqual(parking.homes, [10: home])
        secret = []
        parking.check()
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(parking.homes, [:])
    }

    /// Просьбы не было — после звонка окно снова в углу и остаётся убранным.
    func testWindowStaysParkedAfterCall() throws {
        let parking = parking()
        _ = parking.park(10, pid: 5)
        let corner = try XCTUnwrap(frame(10)), hidden = CGRect(x: 1710, y: 1072, width: 900, height: 700)
        secret = ["a.5"]
        place(10, hidden)
        for _ in 0..<5 { parking.check() }
        secret = []
        place(10, corner)
        for _ in 0..<5 { parking.check() }
        XCTAssertEqual(parking.homes.count, 1)
        XCTAssertEqual(frame(10), corner)
    }

    func testSecretWindowIsHandedOverOnQuit() {
        let parking = parking(), home = frame(10)
        _ = parking.park(10, pid: 5)
        secret = ["a.5"]
        let corner = frame(10)
        parking.shutdown()
        XCTAssertEqual(handed, [10: home ?? .zero])
        XCTAssertEqual(frame(10), corner)
        // «Скрытый экран» окно не вернул: следующий запуск поставит его на место.
        XCTAssertEqual(saved.map(\.id), [10])
        secret = []
        self.parking().recover()
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(saved, [])
    }

    /// Вернул — и человек уже подвинул окно: второй раз не двигаем.
    func testReturnedWindowIsLeftAlone() {
        let parking = parking(), own = CGRect(x: 300, y: 200, width: 900, height: 700)
        _ = parking.park(10, pid: 5)
        secret = ["a.5"]
        parking.shutdown()
        secret = []
        place(10, own)
        let next = self.parking()
        next.recover()
        XCTAssertEqual(frame(10), own)
        XCTAssertEqual(next.homes, [:])
        XCTAssertEqual(saved, [])
    }

    // MARK: Окна нет на экране

    /// Свернули, спрятали или перешли на другой рабочий стол: место не забыто. Свёрнутое двигается и так.
    func testAwayWindowKeepsItsHome() {
        let parking = parking(), home = frame(10)
        _ = parking.park(10, pid: 5)
        away = [10]
        now = ParkingRules.awayLimit * 2
        parking.check()
        XCTAssertEqual(parking.homes, [10: home])
        XCTAssertTrue(parking.unpark(10))
        XCTAssertEqual(frame(10), home)
    }

    /// После падения окно свёрнуто, спрятано или на другом рабочем столе: возвращаем и такое, а запись держим, пока не вышло.
    func testRecoversAwayWindow() {
        let home = frame(10)
        _ = parking().park(10, pid: 5)
        away = [10]
        parking().recover()
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(saved, [])

        away = []
        _ = parking().park(10, pid: 5)
        (away, stuck) = ([10], [10])
        let next = parking()
        next.recover()
        for _ in 0..<30 { now += ParkingRules.awayLimit; next.check() }
        XCTAssertEqual(saved.map(\.id), [10])
        // Долго не выходит — пробуем реже, но пробуем.
        stuck = []
        now += 1
        next.check()
        XCTAssertTrue(isTucked(10))
        now += ParkingRules.awayPause
        next.check()
        XCTAssertEqual(frame(10), home)
        XCTAssertEqual(saved, [])
    }

    /// Падения подряд: после двух запусков за пять минут сторож останавливается.
    func testRestartsAreLimited() throws {
        XCTAssertEqual(ParkingRules.recentRestarts("", now: 1000), [])
        XCTAssertEqual(ParkingRules.recentRestarts("600\n800\nмусор\n950\n", now: 1000), [800, 950])
        XCTAssertEqual(ParkingRules.restartLimit, 2)
        // Сам скрипт: пишет время запуска, а без убранных окон молчит. Программу здесь не открываем.
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), file = folder.appending(path: "parked.json"), log = folder.appending(path: "restarts.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertTrue(ParkingFile.script.contains("/usr/bin/open -g"))
        func run() throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", ParkingFile.script.replacingOccurrences(of: "/usr/bin/open -g", with: "/usr/bin/true"), "app", file.path, log.path]
            process.standardInput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
        }
        try run()
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))
        try Data().write(to: file)
        try run()
        XCTAssertEqual(ParkingRules.recentRestarts(try String(contentsOf: log, encoding: .utf8), now: Date().timeIntervalSince1970).count, 1)
    }

    /// Сейчас не сдвинуть — вернём, когда получится. Пока окно существует, не забываем.
    func testStuckWindowReturnsLater() {
        let parking = parking(), home = frame(10)
        _ = parking.park(10, pid: 5)
        _ = parking.park(20, pid: 6)
        (away, stuck) = ([20], [10, 20])
        XCTAssertFalse(parking.unpark(10))
        XCTAssertFalse(parking.unpark(20))
        parking.check()
        XCTAssertEqual(parking.homes.count, 2)
        stuck = [20]
        parking.check()
        XCTAssertEqual(frame(10), home)
        now = ParkingRules.awayLimit * 5
        parking.check()
        XCTAssertEqual(Array(parking.homes.keys), [20])
        windows.removeAll { $0.id == 20 }
        parking.check()
        XCTAssertEqual(parking.homes, [:])
    }
}
