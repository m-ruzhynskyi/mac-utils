import AppKit
import IOSurface
import XCTest
@testable import MUDock

@MainActor
final class WidgetCenterTests: XCTestCase {
    private final class Capture: MiniWindowCapture {
        var plans: [MiniWindowPlan]
        var isStopped = false
        let frame: MiniWindowSystem.Frame
        let stopped: @MainActor (Bool) -> Void
        init(_ plan: MiniWindowPlan, _ frame: @escaping MiniWindowSystem.Frame, _ stopped: @escaping @MainActor (Bool) -> Void) { plans = [plan]; self.frame = frame; self.stopped = stopped }
        func update(_ plan: MiniWindowPlan) async { plans.append(plan) }
        func stop() async { isStopped = true }
    }

    private final class Source: MonitorSource {
        var watched: (Set<MonitorReading>, Int) = ([], 0)
        var changed: @MainActor () -> Void = {}
        var topWatched = false
        var opened = 0
        var hidden: Set<MonitorReading> = [.pcPing, .pcPower, .temperature]
        var top: [MonitorTopApp] = []
        func isAvailable(_ reading: MonitorReading) -> Bool { !hidden.contains(reading) }
        func watch(_ readings: Set<MonitorReading>, period: Int, onChange: @escaping @MainActor () -> Void) { watched = (readings, period); changed = onChange }
        func value(_ reading: MonitorReading) -> MonitorValue? { MonitorValue("50 %", fraction: 0.5) }
        func watchTop(_ isOn: Bool) { topWatched = isOn }
        func openTaskManager() { opened += 1 }
    }

    private final class Music: MusicSource {
        var state = MusicState(kind: .playing, title: "Song", subtitle: "Band", duration: 200, elapsed: 20, receivedAt: Date())
        var artwork: NSImage?
        var modes: [MusicModel.Mode] = []
        var changed: @MainActor () -> Void = {}
        var pressed = 0
        var isRunning = true { didSet { playerChanged() } }
        var playerChanged: @MainActor () -> Void = {}
        func watchPlayer(_ onChange: @escaping @MainActor () -> Void) { playerChanged = onChange }
        func watch(_ mode: MusicModel.Mode, onChange: @escaping @MainActor () -> Void) { modes.append(mode); changed = onChange }
        func press() { pressed += 1 }
        func previous() {}
        func next() {}
        func seek(to seconds: Double) {}
    }

    private var now: TimeInterval = 100
    private var windows: [DockWidgetWindow] = []
    private var captures: [Capture] = []
    private var asked = 0
    private var canCapture = true
    private var isAway = false
    private var frontPID: pid_t?
    private var pressedAt: TimeInterval = 0
    private var areas = [PopoutPlace.Area(key: "a", frame: CGRect(x: 0, y: 0, width: 1000, height: 700)), PopoutPlace.Area(key: "b", frame: CGRect(x: 1000, y: 100, width: 800, height: 600))]
    private var homes: [CGWindowID: CGRect] = [:]
    private var parkFailure: DockParking.Failure?
    private var isRunning = true
    private var shown: [CGWindowID] = []
    private var edited: [UUID?] = []
    private var listed = 0
    private var redrawn = 0
    /// nil — панель на каждом экране.
    private var panels: [CGDirectDisplayID]?
    private var concealed: Set<CGWindowID> = []
    private var isPanelAway = false
    private var displays = [DockDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1400, height: 900)), DockDisplay(id: 2, frame: CGRect(x: 1400, y: 0, width: 1400, height: 900))]
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "MUDockTests.widgets.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        windows = [window(1)]
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func window(_ id: CGWindowID, pid: pid_t = 10, title: String = "Build", x: CGFloat = 0, isOnScreen: Bool = true) -> DockWidgetWindow {
        DockWidgetWindow(id: id, pid: pid, bundleID: "com.example.build", appName: "Build", title: title, frame: CGRect(x: x, y: 0, width: 800, height: 400), isOnScreen: isOnScreen)
    }

    private func center() -> DockWidgetsCenter {
        var system = MiniWindowSystem()
        system.windows = { _ in self.listed += 1; return self.windows }
        system.onScreen = { self.windows.filter(\.isOnScreen).map { ($0.id, $0.frame) } }
        system.canCapture = { self.canCapture }
        system.requestCapture = { self.asked += 1 }
        system.areas = { self.areas }
        system.sincePress = { self.now - self.pressedAt }
        system.frontPID = { self.frontPID }
        system.isAway = { self.isAway }
        system.now = { self.now }
        system.show = { self.shown.append($0.id) }
        system.displays = { self.displays }
        system.concealed = { self.concealed }
        system.isPanelAway = { self.isPanelAway }
        system.panels = { self.panels ?? self.displays.map(\.id) }
        system.displayKey = { "D\($0)" }
        system.capture = { _, plan, frame, stopped in
            let capture = Capture(plan, frame, stopped)
            self.captures.append(capture)
            return capture
        }
        let center = DockWidgetsCenter(store: DockWidgetStore(defaults), system: system)
        center.isDockRunning = { self.isRunning }
        center.veil = { DockVeil() }
        center.changed = { self.redrawn += 1 }
        center.noteWindows = {}
        center.openEditor = { self.edited.append($0) }
        center.editorNumber = { 0 }
        return center
    }

    private func strip(_ center: DockWidgetsCenter, isShown: Bool = true) -> DockWidgetStrip {
        let size = DockController.shared.settings.iconSize.points
        let length = center.layout(on: 1, iconSize: size, isVertical: false, hasTrash: true).length
        let frame = CGRect(x: 100, y: 0, width: length, height: 70)
        return DockWidgetStrip(display: 1, frame: frame, panel: frame, visible: CGRect(x: 0, y: 0, width: 1400, height: 900), placement: .bottom, isShown: isShown)
    }

    private func surface() throws -> IOSurface {
        try XCTUnwrap(IOSurface(properties: [.width: 4, .height: 4, .bytesPerElement: 4, .pixelFormat: UInt32(0x42475241)]))
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    // MARK: Мини-окно

    func testNothingHappensWithoutWidgets() async {
        let center = center()
        center.update([], cursor: .zero)
        center.tick()
        await settle()
        XCTAssertTrue(center.span(display: 1, placement: .bottom, iconSize: 48, hasTrash: true).isEmpty)
        XCTAssertEqual([listed, asked, captures.count], [0, 0, 0])
        XCTAssertTrue(center.windowNumbers.isEmpty)
    }

    /// Разрешение просим только по клику «Добавить мини-окно».
    func testPermissionIsAskedOnlyWhenAdding() async {
        canCapture = false
        let center = center(), editor = WidgetsEditorModel(center: center)
        XCTAssertNotNil(center.add(window(1)))
        center.update([strip(center)], cursor: .zero)
        center.tick()
        XCTAssertEqual(center.tiles.values.first?.status, .denied)
        editor.select(center.settings.windows[0].id)
        XCTAssertEqual(asked, 0)
        editor.add()
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(editor.needsPermission)
        XCTAssertEqual(captures.count, 0)
    }

    func testCaptureRunsOnlyWhileTileIsVisible() async throws {
        let center = center()
        center.add(window(1))
        center.update([strip(center)], cursor: .zero)
        await settle()
        let capture = try XCTUnwrap(captures.first)
        XCTAssertEqual(capture.plans[0].fps, 1)
        now += 1
        center.update([strip(center, isShown: false)], cursor: .zero)
        await settle()
        XCTAssertTrue(capture.isStopped)
        now += 1
        center.update([strip(center)], cursor: .zero)
        await settle()
        XCTAssertEqual(captures.count, 2)
        isAway = true
        center.tick()
        await settle()
        XCTAssertTrue(captures[1].isStopped)
    }

    func testClosedWindowTurnsGrayAndReplacementKeepsTile() async throws {
        let center = center()
        windows = [window(1), window(2)]
        let id = try XCTUnwrap(center.add(window(1)))
        center.update([strip(center)], cursor: .zero)
        await settle()
        windows = [window(2)]
        for _ in 0..<MiniWindowTile.missesForClosed { now += 1; center.tick() }
        await settle()
        XCTAssertEqual(center.tiles[id]?.status, .missing)
        XCTAssertTrue(captures[0].isStopped)
        center.click(.tile(id), on: 1)
        XCTAssertEqual(edited, [id])
        XCTAssertEqual(center.add(window(2), replacing: id), id)
        now += 1
        center.tick()
        await settle()
        XCTAssertEqual(center.tiles[id]?.window?.id, 2)
        XCTAssertEqual(center.settings.windows.count, 1)
    }

    func testPausedWhenWindowIsElsewhere() async throws {
        let center = center()
        let id = try XCTUnwrap(center.add(window(1)))
        center.update([strip(center)], cursor: .zero)
        await settle()
        captures[0].frame(try surface(), [0])
        XCTAssertEqual(center.tiles[id]?.status, .live)
        windows = [window(1, isOnScreen: false)]
        now += 4
        center.tick()
        XCTAssertEqual(center.tiles[id]?.status, .paused)
        XCTAssertNotNil(center.tiles[id]?.picture.surface)
    }

    func testRestartedAppIsRememberedInSettings() async throws {
        let center = center()
        center.add(window(1))
        windows = [window(9, pid: 77)]
        center.update([strip(center)], cursor: .zero)
        await settle()
        XCTAssertEqual(center.settings.windows[0].windowID, 9)
        XCTAssertEqual(DockWidgetStore(defaults).load().windows[0].pid, 77)
        XCTAssertEqual(captures.count, 1)
    }

    /// Заголовок со счётчиком меняется каждую секунду: панель из-за него не перестраиваем, в настройки пишем редко.
    func testTitleChangeDoesNotRebuildPanel() async throws {
        let center = center()
        let id = try XCTUnwrap(center.add(window(1)))
        center.update([strip(center)], cursor: .zero)
        now += DockWidgetsCenter.titlePeriod
        windows = [window(1, title: "Build 1")]
        center.tick()
        XCTAssertEqual(center.settings.windows[0].title, "Build 1")
        let before = redrawn
        for second in 2...6 { now += 1; windows = [window(1, title: "Build \(second)")]; center.tick() }
        XCTAssertEqual(redrawn, before)
        XCTAssertEqual(center.tiles[id]?.config.title, "Build 6")
        XCTAssertEqual(DockWidgetStore(defaults).load().windows[0].title, "Build 1")
        // Правка настроек свежий заголовок не возвращает назад.
        center.settings.windows[0].size = .large
        XCTAssertEqual(center.tiles[id]?.config.title, "Build 6")
        now += DockWidgetsCenter.titlePeriod
        center.tick()
        XCTAssertEqual(DockWidgetStore(defaults).load().windows[0].title, "Build 6")
        await settle()
        XCTAssertEqual(captures.count, 1)
    }

    private func watchPrint(_ value: UInt8) -> [UInt8] { [UInt8](repeating: value, count: WatchPrint.columns * WatchPrint.rows * 3) }

    /// Плитка следит, первые секунды прошли; `watch` — захват области.
    private func watching(_ center: DockWidgetsCenter, isShown: Bool = true) async throws -> (id: UUID, watch: Capture) {
        let id = try XCTUnwrap(center.add(window(1)))
        center.settings.windows[0].signal = .changed
        center.settings.windows[0].watch = CGRect(x: 0, y: 0, width: 0.25, height: 0.25)
        center.update([strip(center, isShown: isShown)], cursor: .zero)
        await settle()
        let watch = try XCTUnwrap(captures.last { $0.plans[0].isWatch })
        watch.frame(try surface(), watchPrint(10))
        pass(10, center)
        return (id, watch)
    }

    private func pass(_ seconds: Int, _ center: DockWidgetsCenter) { for _ in 0..<seconds { now += 1; center.tick() } }

    /// Следим и при спрятанной панели: картинку не снимаем, у края — метка; панель выехала — метки нет, а красное осталось.
    func testWatchesBehindHiddenPanel() async throws {
        let center = center()
        let (id, watch) = try await watching(center, isShown: false)
        XCTAssertTrue(center.needsTimer)
        XCTAssertTrue(captures.allSatisfy { $0.plans[0].isWatch }, "картинку никто не видит")
        XCTAssertEqual(watch.plans[0].source, CGRect(x: 0, y: 0, width: 200, height: 100))
        watch.frame(try surface(), watchPrint(90))
        pass(1, center)
        XCTAssertEqual(center.markedDisplays, [])
        pass(3, center)
        XCTAssertTrue(try XCTUnwrap(center.tiles[id]).hasDot)
        XCTAssertEqual(center.markedDisplays, [1])
        center.update([strip(center)], cursor: .zero)
        XCTAssertEqual(center.markedDisplays, [])
        XCTAssertTrue(try XCTUnwrap(center.tiles[id]).hasDot)
        // Экран заблокирован — не следим.
        isAway = true
        center.tick()
        await settle()
        XCTAssertTrue(watch.isStopped)
    }

    func testCanWatchOnlyVisiblePanel() async throws {
        let center = center()
        _ = try await watching(center)
        center.settings.windows[0].watchesHidden = false
        center.update([strip(center, isShown: false)], cursor: .zero)
        await settle()
        XCTAssertFalse(center.needsTimer)
        XCTAssertTrue(captures.allSatisfy(\.isStopped))
    }

    func testRedStaysUntilClickAndClickOpensWindow() async throws {
        let center = center()
        let (id, watch) = try await watching(center)
        watch.frame(try surface(), watchPrint(90))
        pass(3, center)
        watch.frame(try surface(), watchPrint(10))
        pass(5, center)
        XCTAssertTrue(try XCTUnwrap(center.tiles[id]).hasDot)
        center.click(.tile(id), on: 1)
        XCTAssertFalse(try XCTUnwrap(center.tiles[id]).hasDot)
        XCTAssertEqual(shown, [1])
        // Та же перемена после просмотра — снова новость.
        watch.frame(try surface(), watchPrint(90))
        pass(3, center)
        XCTAssertTrue(try XCTUnwrap(center.tiles[id]).hasDot)
        center.reset(id)
        XCTAssertFalse(try XCTUnwrap(center.tiles[id]).hasDot)
        XCTAssertEqual(shown, [1])
    }

    /// Человек сам перешёл в окно — красное гаснет; другое окно той же программы не считается.
    func testGoingToWindowClearsRed() async throws {
        let center = center()
        let (id, watch) = try await watching(center)
        watch.frame(try surface(), watchPrint(90))
        pass(3, center)
        windows = [window(2, title: "Other"), window(1)]
        frontPID = 10
        pass(1, center)
        XCTAssertTrue(try XCTUnwrap(center.tiles[id]).hasDot)
        windows = [window(1), window(2, title: "Other")]
        pass(1, center)
        XCTAssertFalse(try XCTUnwrap(center.tiles[id]).hasDot)
        watch.frame(try surface(), watchPrint(200))
        pass(5, center)
        XCTAssertFalse(try XCTUnwrap(center.tiles[id]).hasDot, "пока он в окне")
    }

    /// Программа закрывает окно звонка и открывает новое: плитка подхватывает его сама и краснеет.
    func testReopenedWindowIsPickedUpAndRed() async throws {
        let center = center()
        let (id, watch) = try await watching(center), tile = try XCTUnwrap(center.tiles[id])
        captures.first { !$0.plans[0].isWatch }?.frame(try surface(), [1])
        let area = center.settings.windows[0].watch
        windows = []
        pass(MiniWindowTile.missesForClosed, center)
        await settle()
        XCTAssertEqual(tile.status, .missing)
        XCTAssertFalse(tile.hasDot, "закрылось — ещё не новость")
        XCTAssertNil(tile.picture.surface)
        XCTAssertNil(tile.window)
        XCTAssertEqual(tile.name, "Build", "вместо заголовка — имя программы")
        XCTAssertTrue(watch.isStopped)
        // Звонок: окно само вышло вперёд, человека рядом нет.
        (windows, frontPID) = ([window(31, title: "Incoming call")], 10)
        pass(1, center)
        await settle()
        XCTAssertEqual(tile.window?.id, 31)
        XCTAssertEqual(center.settings.windows[0].windowID, 31)
        XCTAssertEqual(center.settings.windows[0].watch, area)
        pass(5, center)
        XCTAssertTrue(tile.hasDot)
        // Не ответили, окно закрылось: красное остаётся, картинки и заголовка нет.
        windows = []
        pass(MiniWindowTile.missesForClosed, center)
        XCTAssertEqual(tile.status, .missing)
        XCTAssertTrue(tile.hasDot)
        XCTAssertEqual(tile.name, "Build")
        center.click(.tile(id), on: 1)
        XCTAssertFalse(tile.hasDot)
        XCTAssertEqual(edited, [], "первый клик — «видел»")
        // Снова звонок, и на этот раз человек щёлкнул в нём.
        windows = [window(32, title: "Incoming call")]
        pass(1, center)
        XCTAssertTrue(tile.hasDot)
        pressedAt = now + 0.5
        pass(1, center)
        XCTAssertFalse(tile.hasDot)
    }

    /// Окно сменилось быстрее, чем плитка успела посереть.
    func testInstantReplacementIsRedToo() async throws {
        let center = center()
        let (id, _) = try await watching(center)
        captures.first { !$0.plans[0].isWatch }?.frame(try surface(), [1])
        XCTAssertNotNil(center.tiles[id]?.picture.surface)
        windows = [window(31, title: "Incoming call")]
        pass(1, center)
        XCTAssertNil(center.tiles[id]?.picture.surface, "кадр прежнего окна")
        XCTAssertEqual(center.tiles[id]?.window?.id, 31)
        XCTAssertTrue(try XCTUnwrap(center.tiles[id]).hasDot)
    }

    /// Mac Utils запустили, когда программа уже открыта: красной плитка не начинает.
    func testFirstMatchIsNotNews() async throws {
        let first = center()
        first.add(window(1))
        first.settings.windows[0].signal = .changed
        windows = [window(9, pid: 77)]
        let center = center()
        center.update([strip(center)], cursor: .zero)
        XCTAssertEqual(center.settings.windows[0].windowID, 9)
        XCTAssertFalse(try XCTUnwrap(center.tiles.values.first).hasDot)
    }

    func testIgnoredPlaceIsRemembered() async throws {
        let center = center()
        let (id, watch) = try await watching(center)
        var print = watchPrint(10)
        print[0] = 200
        watch.frame(try surface(), print)
        pass(3, center)
        center.ignorePlace(id)
        XCTAssertEqual(center.settings.windows[0].ignored, [0, 1, WatchPrint.columns, WatchPrint.columns + 1])
        XCTAssertFalse(try XCTUnwrap(center.tiles[id]).hasDot)
    }

    // MARK: Убранное окно

    private func connectParking(_ center: DockWidgetsCenter) {
        center.parking.homes = { self.homes }
        center.parking.park = { id, _ in
            if self.parkFailure == nil { self.homes[id] = CGRect(x: 0, y: 0, width: 800, height: 400) }
            return self.parkFailure
        }
        center.parking.unpark = { self.homes[$0] = nil }
    }

    func testParkedWindowReturnsWithoutTile() async throws {
        let center = center()
        connectParking(center)
        func park() async throws -> UUID {
            isRunning = true
            now += 1
            let id = try XCTUnwrap(center.settings.windows.first?.id ?? center.add(window(1)))
            center.update([strip(center)], cursor: .zero)
            await center.park(id)
            XCTAssertTrue(center.isParked(id))
            XCTAssertTrue(try XCTUnwrap(center.tiles[id]).isParked)
            return id
        }
        // Плитку убрали.
        center.remove(try await park())
        XCTAssertEqual(homes, [:])
        // Dock выключили.
        _ = try await park()
        isRunning = false
        center.update([], cursor: .zero)
        XCTAssertEqual(homes, [:])
        // Забрали «Запись экрана»: показать окно больше нечем.
        _ = try await park()
        canCapture = false
        center.tick()
        XCTAssertEqual(homes, [:])
        canCapture = true
        // Попросили сами.
        let id = try await park()
        center.unpark(id)
        XCTAssertFalse(center.isParked(id))
        XCTAssertFalse(try XCTUnwrap(center.tiles[id]).isParked)
    }

    /// Программу забрал «Скрытый экран»: убранное окно остаётся невидимым, а не выходит на монитор, который видят зрители.
    func testConcealedWindowStaysParked() async throws {
        let center = center()
        connectParking(center)
        var asked: [CGWindowID] = []
        center.parking.unpark = { asked.append($0); self.homes[$0] = nil }
        let id = try XCTUnwrap(center.add(window(1)))
        center.update([strip(center)], cursor: .zero)
        await center.park(id)
        (windows, concealed) = ([], [1])
        pass(5, center)
        XCTAssertEqual(center.tiles[id]?.status, .concealed)
        XCTAssertEqual(asked, [])
        XCTAssertTrue(center.isParked(id))
        // Звонок кончился: плитка снова показывает убранное окно.
        (windows, concealed) = ([window(1)], [])
        pass(1, center)
        XCTAssertTrue(try XCTUnwrap(center.tiles[id]).isParked)
        XCTAssertEqual(asked, [])
    }

    // MARK: Область для слежения

    func testPickedAreaMakesWatchingTile() throws {
        let center = center()
        var frame: CGRect?, answer: (@MainActor (CGRect?) -> Void)?
        center.askArea = { frame = $0; answer = $1 }
        // Esc — ничего не изменилось.
        XCTAssertNil(center.requestArea(.window(1, 10)))
        XCTAssertEqual(frame, window(1).frame)
        answer?(nil)
        XCTAssertTrue(center.settings.windows.isEmpty)
        // Обвели — плитка сама, показывает это место и следит за ним.
        let area = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4), other = CGRect(x: 0.5, y: 0.5, width: 0.2, height: 0.2)
        XCTAssertNil(center.requestArea(.window(1, 10)))
        answer?(area)
        let tile = try XCTUnwrap(center.settings.windows.first)
        XCTAssertEqual(tile.crop, area)
        XCTAssertEqual(tile.watched, area)
        XCTAssertEqual(tile.signal, .changed)
        XCTAssertEqual(tile.display, "D1")
        XCTAssertEqual(tile.size, .large)
        XCTAssertTrue(tile.isSmooth && tile.isArea)
        // Длина плитки — по пропорциям области: 240×160.
        XCTAssertEqual(try XCTUnwrap(tile.aspect), 1.5, accuracy: 0.001)
        // Ещё раз — та же плитка, новое место.
        center.settings.windows[0].ignored = [1]
        center.settings.windows[0].size = .small
        XCTAssertNil(center.requestArea(.window(1, 10)))
        answer?(other)
        XCTAssertEqual(center.settings.windows.count, 1)
        XCTAssertEqual(center.settings.windows[0].crop, other)
        XCTAssertEqual(center.settings.windows[0].watched, other)
        XCTAssertEqual(center.settings.windows[0].ignored, [])
        XCTAssertEqual(center.settings.windows[0].size, .small, "размер выбрал человек")
    }

    /// Убирающее сочетание: плитка активного окна, иначе последняя; обычные мини-окна не трогает.
    func testRemovesWatchedArea() {
        windows = [window(1), window(2, pid: 11), window(3, pid: 12)]
        let center = center()
        XCTAssertEqual(center.removeArea(.none), .noArea)
        for id in [CGWindowID(1), 2, 3] { center.add(window(id, pid: pid_t(9 + id))) }
        XCTAssertEqual(center.removeArea(.window(3, 12)), .noArea)
        for index in 0..<2 { center.settings.windows[index].signal = .changed }
        XCTAssertEqual(center.removeArea(.window(1, 10)), .unwatched)
        XCTAssertEqual(center.settings.windows.map(\.windowID), [2, 3])
        // Активна другая программа. Сигнал потом выключили — это всё ещё обведённая область.
        center.settings.windows[0].isArea = true
        center.settings.windows[0].signal = .none
        // Окно было убрано с экрана — сначала возвращается.
        homes = [2: .zero]
        var log: [String] = []
        center.parking.homes = { self.homes }
        center.parking.unpark = { self.homes[$0] = nil; log.append("вернули, плиток \(center.settings.windows.count)") }
        XCTAssertEqual(center.removeArea(.window(3, 12)), .unwatched)
        XCTAssertEqual(log, ["вернули, плиток 2"])
        XCTAssertEqual(center.settings.windows.map(\.windowID), [3])
        XCTAssertEqual(center.removeArea(.none), .noArea)
        isRunning = false
        XCTAssertEqual(center.removeArea(.none), .off)
    }

    /// «Увеличить»: маленькая область — большое окно, плитка на месте; размер запоминается, второй клик закрывает.
    func testZoomIsLargeAndRemembersSize() async throws {
        let center = center(), id = try XCTUnwrap(center.add(windows[0]))
        center.update(id) { ($0.click, $0.crop) = (.zoom, CGRect(x: 0, y: 0, width: 0.1, height: 0.1)) }
        center.update([strip(center)], cursor: .zero)
        await settle()
        center.click(.tile(id), on: 1)
        await settle()
        let popout = try XCTUnwrap(center.popout(id))
        XCTAssertEqual(center.zoomed, id)
        XCTAssertFalse(center.out.contains(id))
        XCTAssertEqual(popout.pictureSize, CGSize(width: 500, height: 250), "область 80×40 — на пол-экрана")
        XCTAssertGreaterThanOrEqual(popout.panel.frame.minY, 70, "плитку не закрывает")
        // Захват — не мельче самой области в Retina.
        let plan = try XCTUnwrap(captures.last?.plans.last), scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        XCTAssertEqual(plan.source.size, CGSize(width: 80, height: 40))
        XCTAssertEqual(plan.width, Int(80 * scale))
        let bigger = CGRect(x: 100, y: 200, width: 700, height: 390)
        popout.panel.placed("a", bigger)
        center.click(.tile(id), on: 1)
        XCTAssertNil(center.popout(id))
        XCTAssertNil(center.zoomed)
        center.click(.tile(id), on: 1)
        XCTAssertEqual(center.popout(id)?.panel.frame, bigger)
        // «Вытащить» из увеличенной — то же окно остаётся, плитка уходит из Dock.
        center.pull(id)
        XCTAssertNil(center.zoomed)
        XCTAssertTrue(center.out.contains(id))
        XCTAssertNotNil(center.popout(id))
        center.putBack(id)
        center.click(.tile(id), on: 1)
        center.remove(id)
        XCTAssertNil(center.zoomed)
        XCTAssertEqual(center.shownPopouts, 0)
    }

    /// «Показывать» не обведено — на плитке то, за чем следим, и каждый кадр «Плавно» доходит до картинки.
    func testTileShowsWatchedArea() async throws {
        let center = center(), id = try XCTUnwrap(center.add(window(1))), area = CGRect(x: 0.5, y: 0.5, width: 0.25, height: 0.1)
        center.settings.windows[0].isSmooth = true
        center.settings.windows[0].signal = .changed
        center.update([strip(center)], cursor: .zero)
        await settle()
        center.settings.windows[0].watch = area
        center.tick()
        await settle()
        let tile = try XCTUnwrap(center.tiles[id]), shown = try XCTUnwrap(captures.first { $0.plans.last?.isWatch == false })
        XCTAssertEqual(shown.plans.last?.source, CGRect(x: 400, y: 200, width: 200, height: 40))
        XCTAssertEqual(shown.plans.last?.fps, 15)
        XCTAssertEqual(center.aspect(tile), 5, accuracy: 0.001)
        for _ in 0..<3 {
            let next = try surface()
            shown.frame(next, watchPrint(10))
            XCTAssertTrue(tile.picture.surface === next)
        }
        // Обвели и «Показывать» — видно его.
        center.settings.windows[0].crop = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        center.tick()
        await settle()
        XCTAssertEqual(shown.plans.last?.source, CGRect(x: 0, y: 0, width: 400, height: 200))
        // Не следим — всё окно, как раньше.
        center.settings.windows[0].crop = MiniWindowConfig.whole
        center.settings.windows[0].signal = .none
        XCTAssertEqual(center.settings.windows[0].shown, MiniWindowConfig.whole)
    }

    func testAreaIsNotAskedInVain() {
        let center = center()
        connectParking(center)
        center.askArea = { _, _ in XCTFail("рамке здесь не место") }
        XCTAssertEqual(center.requestArea(.none), .noWindow)
        XCTAssertEqual(center.requestArea(.own), .ownWindow)
        XCTAssertEqual(center.requestArea(.window(9, 10)), .unavailable)
        homes = [1: .zero]
        XCTAssertEqual(center.requestArea(.window(1, 10)), .unavailable)
        homes = [:]
        canCapture = false
        XCTAssertEqual(center.requestArea(.window(1, 10)), .noPermission)
        canCapture = true
        panels = []
        XCTAssertEqual(center.requestArea(.window(1, 10)), .noPanel)
        panels = nil
        for id in 2...4 { center.add(window(CGWindowID(id), title: "\(id)")) }
        windows = (1...4).map { window($0, title: "\($0)") }
        XCTAssertEqual(center.requestArea(.window(1, 10)), .full)
        isRunning = false
        XCTAssertEqual(center.requestArea(.window(1, 10)), .off)
    }

    func testAreaFromMouse() throws {
        let size = CGSize(width: 1000, height: 500), whole = MiniWindowConfig.whole
        XCTAssertNil(MiniWindowCrop.area(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 12, y: 11), in: size))
        // В любую сторону и за край окна.
        XCTAssertEqual(MiniWindowCrop.area(from: CGPoint(x: 600, y: 400), to: CGPoint(x: -50, y: 100), in: size), CGRect(x: 0, y: 0.2, width: 0.6, height: 0.6000000000000001))
        let small = try XCTUnwrap(MiniWindowCrop.area(from: CGPoint(x: 995, y: 495), to: CGPoint(x: 1000, y: 500), in: size))
        XCTAssertEqual(small.width, MiniWindowCrop.minSide)
        XCTAssertTrue(whole.insetBy(dx: -0.001, dy: -0.001).contains(small))
        let view = WatchAreaView(frame: CGRect(origin: .zero, size: size))
        var picked: [CGRect] = []
        view.onPick = { picked.append($0) }
        view.press(CGPoint(x: 100, y: 100))
        view.release(CGPoint(x: 100, y: 100))
        XCTAssertEqual(picked, [])
        view.press(CGPoint(x: 100, y: 100))
        view.drag(CGPoint(x: 300, y: 300))
        view.release(CGPoint(x: 500, y: 350))
        XCTAssertEqual(picked, [CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.49999999999999994)])
    }

    func testParkingFailureOffersAccess() async throws {
        let center = center()
        connectParking(center)
        parkFailure = .noAccess
        let id = try XCTUnwrap(center.add(window(1)))
        center.update([strip(center)], cursor: .zero)
        await center.park(id)
        XCTAssertFalse(center.isParked(id))
        XCTAssertNotNil(WidgetNotice.Message(DockParking.Failure.noAccess).button)
        XCTAssertNil(WidgetNotice.Message(DockParking.Failure.notHere).button)
    }

    func testFailedCaptureIsRetriedLater() async {
        let center = center()
        center.add(window(1))
        center.update([strip(center)], cursor: .zero)
        await settle()
        captures[0].stopped(false)
        now += 1
        center.tick()
        await settle()
        XCTAssertEqual(captures.count, 1)
        now += MiniWindowTile.retryAfter
        center.tick()
        await settle()
        XCTAssertEqual(captures.count, 2)
    }

    /// Окно закрыли: кадра и заголовка больше нет нигде, в вытащенном окне тоже.
    func testClosedWindowLeavesNoPicture() async throws {
        let center = center()
        windows = [window(1), window(2, title: "Other")]
        let id = try XCTUnwrap(center.add(window(1)))
        center.update([strip(center)], cursor: .zero)
        await settle()
        captures[0].frame(try surface(), [0])
        let tile = try XCTUnwrap(center.tiles[id])
        XCTAssertEqual(tile.name, "Build")
        windows = [window(2, title: "Other")]
        center.tick()
        XCTAssertNotNil(tile.picture.surface, "список окон на миг бывает неполным")
        for _ in 0..<MiniWindowTile.missesForClosed { now += 1; center.tick() }
        XCTAssertEqual(tile.status, .missing)
        XCTAssertNil(tile.picture.surface)
        XCTAssertEqual(tile.name, tile.config.appName)
        windows = [window(1, title: "Secret")]
        center.tick()
        await settle()
        captures[1].frame(try surface(), [0])
        XCTAssertEqual(tile.name, "Secret")
        canCapture = false
        center.tick()
        XCTAssertEqual(tile.status, .denied)
        XCTAssertNil(tile.picture.surface)
        XCTAssertEqual(tile.name, tile.config.appName)
    }

    /// Окно ушло на «Скрытый экран» (D9): захват и кадр исчезают с первого же опроса.
    func testConcealedWindowStopsAtOnce() async throws {
        let center = center()
        let id = try XCTUnwrap(center.add(window(1, title: "Secret")))
        center.update([strip(center)], cursor: .zero)
        await settle()
        captures[0].frame(try surface(), [0])
        (windows, concealed) = ([], [1])
        center.tick()
        await settle()
        let tile = try XCTUnwrap(center.tiles[id])
        XCTAssertEqual(tile.status, .concealed)
        XCTAssertNil(tile.picture.surface)
        XCTAssertEqual(tile.name, "Build")
        XCTAssertTrue(captures[0].isStopped)
        (windows, concealed) = ([window(1, title: "Secret")], [])
        center.tick()
        await settle()
        XCTAssertEqual(captures.count, 2, "вернулось — показываем снова")
    }

    /// Показ остановил человек кнопкой macOS: сам он не возобновляется, только по клику.
    func testStoppedByUserWaitsForClick() async throws {
        let center = center()
        let id = try XCTUnwrap(center.add(window(1)))
        center.update([strip(center)], cursor: .zero)
        await settle()
        captures[0].stopped(true)
        XCTAssertEqual(center.tiles[id]?.status, .stopped)
        for _ in 0..<3 { now += MiniWindowTile.retryAfter + 1; center.tick() }
        center.update([strip(center, isShown: false)], cursor: .zero)
        center.update([strip(center)], cursor: .zero)
        await settle()
        XCTAssertEqual(captures.count, 1)
        XCTAssertEqual(center.tiles[id]?.status, .stopped)
        center.click(.tile(id), on: 1)
        await settle()
        XCTAssertEqual(captures.count, 2)
        XCTAssertEqual(center.tiles[id]?.status, .waiting)
        XCTAssertTrue(shown.isEmpty, "клик только продолжает показ")
    }

    /// Звонок на «Скрытом экране» убирает панель, а с ней и вытащенные окна; потом они возвращаются.
    func testPopoutsHideWithPanel() async throws {
        let center = center()
        let id = try XCTUnwrap(center.add(window(1)))
        center.update([strip(center)], cursor: .zero)
        center.pull(id)
        await settle()
        XCTAssertEqual(center.shownPopouts, 1)
        isPanelAway = true
        center.update([], cursor: .zero)
        await settle()
        XCTAssertEqual(center.shownPopouts, 0)
        XCTAssertTrue(captures.allSatisfy(\.isStopped))
        XCTAssertFalse(center.needsTimer)
        isPanelAway = false
        center.update([strip(center)], cursor: .zero)
        XCTAssertEqual(center.shownPopouts, 1)
        XCTAssertEqual(center.out, [id])
    }

    /// Вытащенное окно тянется мышью, помнит место на каждом экране и за экран не уходит.
    func testPopoutIsDragged() throws {
        windows = [DockWidgetWindow(id: 1, pid: 10, bundleID: "com.example.build", appName: "Build", title: "Build", frame: CGRect(x: 0, y: 0, width: 800, height: 500), isOnScreen: true)]
        let center = center()
        let id = try XCTUnwrap(center.add(window(1)))
        center.update([strip(center)], cursor: .zero)
        center.pull(id)
        var panel = try XCTUnwrap(center.popout(id)).panel, at = CGPoint.zero
        func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
            at = point
            panel.pointer = { _ in at }
            panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: point), modifierFlags: [], timestamp: 0,
                                                             windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        func drag(_ from: CGPoint, _ to: CGPoint) throws {
            try send(.leftMouseDown, from)
            try send(.leftMouseDragged, to)
            try send(.leftMouseUp, to)
        }
        panel.setFrame(CGRect(x: 100, y: 100, width: 320, height: 240), display: false)
        // Дрогнула рука — это клик, а не перетаскивание.
        try drag(CGPoint(x: 200, y: 200), CGPoint(x: 201, y: 201))
        XCTAssertEqual(panel.frame.origin, CGPoint(x: 100, y: 100))
        XCTAssertTrue(center.settings.popouts.isEmpty)
        // За картинку и за полосу с названием.
        try drag(CGPoint(x: 200, y: 250), CGPoint(x: 260, y: 300))
        XCTAssertEqual(panel.frame, CGRect(x: 160, y: 150, width: 320, height: 240))
        try drag(CGPoint(x: 200, y: 165), CGPoint(x: 210, y: 175))
        XCTAssertEqual(panel.frame.origin, CGPoint(x: 170, y: 160))
        XCTAssertTrue(shown.isEmpty, "кнопка с названием при перетаскивании не нажимается")
        // За край экрана — упирается.
        try drag(CGPoint(x: 300, y: 300), CGPoint(x: 5, y: 2))
        XCTAssertEqual(panel.frame.origin, .zero)
        // На другой экран.
        try drag(CGPoint(x: 100, y: 100), CGPoint(x: 1300, y: 400))
        XCTAssertEqual(panel.frame, CGRect(x: 1200, y: 300, width: 320, height: 240))
        // За угол: пропорции картинки прежние, левый верхний угол стоит.
        try drag(CGPoint(x: 1518, y: 302), CGPoint(x: 1598, y: 302))
        XCTAssertEqual(panel.frame, CGRect(x: 1200, y: 250, width: 400, height: 290))
        // Перестановка панель не перестраивает, но записана — для каждого экрана своя.
        XCTAssertEqual(DockWidgetStore(defaults).load().popouts[id.uuidString], ["a": CGRect(x: 0, y: 0, width: 320, height: 240), "b": CGRect(x: 200, y: 150, width: 400, height: 290)])

        // Вернули и вытащили снова у второго экрана — там же.
        center.putBack(id)
        XCTAssertNil(center.popout(id))
        center.pull(id)
        panel = try XCTUnwrap(center.popout(id)).panel
        XCTAssertTrue([CGRect(x: 0, y: 0, width: 320, height: 240), CGRect(x: 1200, y: 250, width: 400, height: 290)].contains(panel.frame), "\(panel.frame)")
        // Экран отключили: окно на оставшемся.
        panel.setFrame(CGRect(x: 1200, y: 250, width: 400, height: 290), display: false)
        areas.removeLast()
        center.update([strip(center)], cursor: .zero)
        XCTAssertEqual(panel.frame, CGRect(x: 600, y: 250, width: 400, height: 290))
    }

    /// Карточку, открытую кликом, закрывает клик по остальному Dock и своим окнам, но не по ней самой и не по виджету.
    func testStickyCardClosesOnOwnWindows() {
        let card = WidgetCard()
        XCTAssertTrue(card.isOutside(NSWindow(), isOnWidget: true))
        XCTAssertTrue(card.isOutside(nil, isOnWidget: false))
        XCTAssertTrue(card.isOutside(DockPanel(), isOnWidget: false))
        XCTAssertFalse(card.isOutside(DockPanel(), isOnWidget: true))
    }

    /// «Монитор» убрали с панели при открытой карточке: карточка и перебор процессов не остаются.
    func testRemovedMonitorClosesCard() {
        let center = center(), source = Source()
        center.monitor.source = source
        center.settings.monitor.readings = [.cpu]
        center.update([strip(center)], cursor: .zero)
        center.click(.monitor, on: 1)
        XCTAssertTrue(source.topWatched)
        center.settings.monitor.readings = []
        XCTAssertFalse(source.topWatched)
        XCTAssertNil(center.busyDisplay)
    }

    /// Программу перезапустили, пока панель была спрятана: сочетание узнаёт плитку, а не добавляет вторую.
    func testHotKeyKnowsRestartedApp() {
        let center = center()
        XCTAssertEqual(center.toggle(.window(1, 10)), .added)
        windows = [window(8, pid: 20)]
        XCTAssertEqual(center.toggle(.window(8, 20)), .removed)
        XCTAssertTrue(center.settings.windows.isEmpty)
        // Другое окно той же работающей программы — своя плитка.
        windows = [window(8, pid: 20), window(9, pid: 20)]
        XCTAssertEqual(center.toggle(.window(8, 20)), .added)
        XCTAssertEqual(center.toggle(.window(9, 20)), .added)
        XCTAssertEqual(center.settings.windows.count, 2)
    }

    func testPulledTileLeavesPanelAndReturns() throws {
        let center = center()
        let id = try XCTUnwrap(center.add(window(1)))
        center.update([strip(center)], cursor: .zero)
        center.pull(id)
        XCTAssertEqual(center.out, [id])
        XCTAssertTrue(center.span(display: 1, placement: .bottom, iconSize: 48, hasTrash: true).isEmpty)
        XCTAssertNotNil(center.target(center.settings.windows[0]))
        // Обвели другую область — у вытащенного окна её пропорции.
        center.tick()
        center.settings.windows[0].signal = .changed
        center.settings.windows[0].watch = CGRect(x: 0, y: 0, width: 0.5, height: 0.25)
        center.update([strip(center)], cursor: .zero)
        let picture = try XCTUnwrap(center.popout(id)).pictureSize
        XCTAssertEqual(picture.width / picture.height, 4, accuracy: 0.05)
        center.putBack(id)
        XCTAssertTrue(center.out.isEmpty)
        XCTAssertFalse(center.span(display: 1, placement: .bottom, iconSize: 48, hasTrash: true).isEmpty)
        center.pull(id)
        isRunning = false
        center.update([], cursor: .zero)
        XCTAssertTrue(center.out.isEmpty)
    }

    func testNoMoreThanThree() {
        let center = center()
        for id in 1...4 { center.add(window(CGWindowID(id))) }
        XCTAssertEqual(center.settings.windows.count, 3)
    }

    // MARK: Сочетание

    func testHotKeyAddsToPanelOfWindowsScreenAndRemoves() {
        let center = center()
        windows = [window(5, x: 1500)]
        XCTAssertEqual(center.toggle(.window(5, 10)), .added)
        XCTAssertEqual(center.settings.windows.map(\.display), ["D2"])
        XCTAssertTrue(center.span(display: 1, placement: .bottom, iconSize: 48, hasTrash: true).isEmpty)
        XCTAssertFalse(center.span(display: 2, placement: .bottom, iconSize: 48, hasTrash: true).isEmpty)
        // Экран отключили — плитка на главном, а не пропала.
        displays.removeLast()
        XCTAssertFalse(center.span(display: 1, placement: .bottom, iconSize: 48, hasTrash: true).isEmpty)
        XCTAssertEqual(center.toggle(.window(5, 10)), .removed)
        XCTAssertTrue(center.settings.windows.isEmpty)
    }

    /// На экране плитки панели нет («нет» или одна панель на всех): плитка на первой панели, а не пропала.
    func testTileOfScreenWithoutPanelIsNotLost() {
        let center = center()
        windows = [window(5, x: 1500)]
        panels = [1]
        XCTAssertEqual(center.toggle(.window(5, 10)), .added)
        XCTAssertFalse(center.span(display: 1, placement: .bottom, iconSize: 48, hasTrash: true).isEmpty)
        panels = [1, 2]
        XCTAssertTrue(center.span(display: 1, placement: .bottom, iconSize: 48, hasTrash: true).isEmpty)
        XCTAssertFalse(center.span(display: 2, placement: .bottom, iconSize: 48, hasTrash: true).isEmpty)
        XCTAssertEqual(center.toggle(.window(5, 10)), .removed)
        panels = []
        XCTAssertEqual(center.toggle(.window(5, 10)), .noPanel)
        XCTAssertTrue(center.settings.windows.isEmpty)
    }

    /// Dock выключили при полном наборе виджетов и открытой настройке: не работает ничего.
    func testNothingWorksWhenDockIsOff() async throws {
        let center = center(), source = Source(), music = Music()
        (center.monitor.source, center.music.source) = (source, music)
        let id = try XCTUnwrap(center.add(windows[0]))
        center.settings.monitor.readings = [.cpu, .internetPing]
        center.settings.music = true
        center.watchForEditor(true)
        center.update([strip(center)], cursor: .zero)
        await settle()
        center.pull(id)
        await settle()
        center.click(.monitor, on: 1)
        XCTAssertFalse(source.watched.0.isEmpty)
        isRunning = false
        center.update([], cursor: .zero)
        center.tick()
        await settle()
        XCTAssertFalse(captures.isEmpty)
        XCTAssertTrue(captures.allSatisfy(\.isStopped))
        XCTAssertTrue(source.watched.0.isEmpty)
        XCTAssertFalse(source.topWatched)
        XCTAssertEqual(music.modes.last, .off)
        XCTAssertNil(center.busyDisplay)
        XCTAssertTrue(center.out.isEmpty)
    }

    /// Свой таймер — только пока на виджеты можно смотреть: панель спрятана или экран заблокирован — стоит.
    func testTimerRestsWhenNothingIsVisible() async throws {
        let center = center()
        XCTAssertFalse(center.needsTimer)
        let id = try XCTUnwrap(center.add(windows[0]))
        XCTAssertFalse(center.needsTimer)
        center.update([strip(center)], cursor: .zero)
        XCTAssertTrue(center.needsTimer)
        center.update([strip(center, isShown: false)], cursor: .zero)
        XCTAssertFalse(center.needsTimer)
        // Вытащенное окно видно и без панели.
        center.pull(id)
        XCTAssertTrue(center.needsTimer)
        isAway = true
        XCTAssertFalse(center.needsTimer)
        center.tick()
        await settle()
        XCTAssertTrue(captures.allSatisfy(\.isStopped))
        isAway = false
        center.update([strip(center)], cursor: .zero)
        XCTAssertTrue(center.needsTimer)
        isRunning = false
        XCTAssertFalse(center.needsTimer)
    }

    /// Плитку, которую видно только на другой панели, эта не захватывает.
    func testTileOfOtherScreenIsNotCapturedHere() async {
        let center = center()
        windows = [window(5, x: 1500)]
        XCTAssertEqual(center.toggle(.window(5, 10)), .added)
        center.update([strip(center)], cursor: .zero)
        await settle()
        XCTAssertTrue(captures.isEmpty)
    }

    func testHotKeyExplainsWhyNot() {
        let center = center()
        XCTAssertEqual(center.toggle(.none), .noWindow)
        XCTAssertEqual(center.toggle(.own), .ownWindow)
        XCTAssertEqual(center.toggle(.window(77, 10)), .unavailable)
        canCapture = false
        XCTAssertEqual(center.toggle(.window(1, 10)), .noPermission)
        XCTAssertEqual(asked, 0)
        XCTAssertTrue(center.settings.windows.isEmpty)
        canCapture = true
        windows = (1...4).map { window(CGWindowID($0)) }
        for id in 1...3 { XCTAssertEqual(center.toggle(.window(CGWindowID(id), 10)), .added) }
        XCTAssertEqual(center.toggle(.window(4, 10)), .full)
        // Убрать можно и без разрешения, и когда места нет.
        canCapture = false
        XCTAssertEqual(center.toggle(.window(2, 10)), .removed)
        isRunning = false
        XCTAssertEqual(center.toggle(.window(1, 10)), .off)
    }

    /// Сообщения: у проблем, которые решает человек, есть кнопка.
    func testNoticeButtons() {
        XCTAssertNotNil(WidgetNotice.Message(.noPermission).button)
        XCTAssertNotNil(WidgetNotice.Message(.full).button)
        XCTAssertNil(WidgetNotice.Message(.added).button)
        XCTAssertFalse(WidgetNotice.Message(.removed).isProblem)
    }

    // MARK: Положение панели

    private func side(_ center: DockWidgetsCenter, _ placement: DockPlacement) -> DockWidgetStrip {
        let length = center.layout(on: 1, iconSize: DockController.shared.settings.iconSize.points, isVertical: true, hasTrash: true).length
        let panel = CGRect(x: placement == .left ? 8 : 1324, y: 150, width: 68, height: length + 100)
        return DockWidgetStrip(display: 1, frame: CGRect(x: panel.minX, y: 180, width: 68, height: length), panel: panel,
                               visible: CGRect(x: 0, y: 0, width: 1400, height: 900), placement: placement, isShown: true)
    }

    /// Сбоку карточки открываются внутрь экрана, и ни одна не вылезает за край.
    func testCardsOpenInsideFromSides() throws {
        let center = center(), source = Source(), music = Music()
        (center.monitor.source, center.music.source) = (source, music)
        let id = try XCTUnwrap(center.add(windows[0]))
        center.settings.monitor.readings = [.cpu, .memory, .download]
        center.settings.music = true
        for placement in [DockPlacement.left, .right] {
            let strip = side(center, placement)
            center.update([strip], cursor: .zero)
            for element in [WidgetLayout.Element.tile(id), .monitor] {
                center.click(element, on: 1)
                if element == .tile(id), center.busyDisplay == nil { continue }
                let frame = center.cardFrame
                XCTAssertTrue(strip.visible.contains(frame), "\(placement) \(element) \(frame)")
                XCTAssertTrue(placement == .left ? frame.minX >= strip.panel.maxX : frame.maxX <= strip.panel.minX, "\(placement) \(element) \(frame)")
                center.closeCard()
            }
        }
    }

    /// Положение сменили на ходу: карточка закрылась, захват тот же; панели нет — всё остановлено.
    func testPlacementChangesOnTheFly() async throws {
        let center = center(), source = Source(), music = Music()
        (center.monitor.source, center.music.source) = (source, music)
        XCTAssertNotNil(center.add(windows[0]))
        center.settings.monitor.readings = [.cpu]
        center.settings.music = true
        center.update([strip(center)], cursor: .zero)
        await settle()
        XCTAssertEqual(captures.count, 1)
        center.click(.monitor, on: 1)
        XCTAssertEqual(center.busyDisplay, 1)
        for placement in [DockPlacement.left, .right] {
            center.update([side(center, placement)], cursor: .zero)
            XCTAssertNil(center.busyDisplay)
            now += 2
            center.tick()
            await settle()
        }
        XCTAssertEqual(captures.count, 1)
        XCTAssertFalse(source.watched.0.isEmpty)
        // «Нет»: полосы на экране больше нет.
        center.update([], cursor: .zero)
        await settle()
        XCTAssertTrue(captures.allSatisfy(\.isStopped))
        XCTAssertTrue(source.watched.0.isEmpty)
        XCTAssertEqual(music.modes.last, .idle)
    }

    // MARK: Музыка

    /// Помощник не нужен, пока виджета нет или Dock выключен.
    func testMusicWorksOnlyOnVisiblePanel() {
        let center = center(), source = Music()
        center.music.source = source
        center.update([strip(center)], cursor: .zero)
        center.tick()
        XCTAssertEqual(source.modes, [])
        XCTAssertTrue(center.span(display: 1, placement: .bottom, iconSize: 48, hasTrash: true).isEmpty)
        center.settings.music = true
        XCTAssertEqual(center.layout(on: 1, iconSize: 48, isVertical: true, hasTrash: true).places.map(\.length), [48])
        center.update([strip(center)], cursor: .zero)
        XCTAssertEqual(source.modes, [.on])
        XCTAssertEqual(center.music.state.title, "Song")
        center.update([strip(center, isShown: false)], cursor: .zero)
        XCTAssertEqual(source.modes, [.on, .idle])
        center.update([strip(center)], cursor: .zero)
        isAway = true
        center.tick()
        isAway = false
        center.tick()
        XCTAssertEqual(source.modes, [.on, .idle, .on, .idle, .on])
        isRunning = false
        center.update([], cursor: .zero)
        XCTAssertEqual(source.modes.last, .off)
        isRunning = true
        center.update([strip(center)], cursor: .zero)
        center.settings.music = false
        XCTAssertEqual(source.modes.suffix(2), [.on, .off])
    }

    /// Плеер закрыт — места на панели нет, помощник стоит; открыли — плитка появилась сама.
    func testMusicHidesWithClosedPlayer() throws {
        let center = center(), source = Music()
        source.isRunning = false
        center.music.source = source
        center.settings.music = true
        XCTAssertTrue(center.span(display: 1, placement: .bottom, iconSize: 48, hasTrash: true).isEmpty)
        center.update([strip(center)], cursor: .zero)
        XCTAssertEqual(source.modes, [])
        XCTAssertFalse(center.needsTimer)
        let before = redrawn
        source.isRunning = true
        XCTAssertGreaterThan(redrawn, before)
        XCTAssertEqual(source.modes, [.on])
        let strip = strip(center), place = try XCTUnwrap(center.layout(on: 1, iconSize: 48, isVertical: false, hasTrash: true).places.first)
        for _ in 0..<5 { center.update([strip], cursor: CGPoint(x: strip.frame.minX + place.start + 5, y: strip.frame.midY)); now += 0.5 }
        XCTAssertEqual(center.busyDisplay, 1)
        source.isRunning = false
        XCTAssertNil(center.busyDisplay)
        XCTAssertEqual(source.modes.last, .off)
        XCTAssertEqual(center.music.state, MusicState())
        XCTAssertTrue(center.span(display: 1, placement: .bottom, iconSize: 48, hasTrash: true).isEmpty)
        XCTAssertTrue(center.settings.music, "выключатель не трогаем")
    }

    /// Клик — пауза; карточка от наведения остаётся и сменяется, когда трек кончился.
    func testMusicClickAndCard() throws {
        let center = center(), source = Music()
        center.music.source = source
        center.settings.music = true
        let strip = strip(center), place = try XCTUnwrap(center.layout(on: 1, iconSize: 48, isVertical: false, hasTrash: true).places.first)
        let over = CGPoint(x: strip.frame.minX + place.start + 5, y: strip.frame.midY)
        center.update([strip], cursor: .zero)
        XCTAssertNil(center.busyDisplay)
        for _ in 0..<5 { center.update([strip], cursor: over); now += 0.5 }
        XCTAssertEqual(center.busyDisplay, 1)
        center.click(.music, on: 1)
        XCTAssertEqual(source.pressed, 1)
        XCTAssertEqual(center.busyDisplay, 1)
        source.state = MusicState(kind: .last, title: "Song")
        source.changed()
        XCTAssertEqual(center.busyDisplay, 1)
        center.settings.music = false
        XCTAssertNil(center.busyDisplay)
    }

    // MARK: Монитор

    func testMonitorCollectsOnlyChosenAndOnlyWhenVisible() {
        let center = center(), source = Source()
        center.monitor.source = source
        center.settings.monitor.readings = [.cpu, .pcPing]
        center.update([strip(center)], cursor: .zero)
        center.tick()
        XCTAssertEqual(source.watched.0, [.cpu])
        XCTAssertEqual(source.watched.1, 2)
        XCTAssertEqual(center.monitor.values[.cpu]?.text, "50 %")
        center.update([strip(center, isShown: false)], cursor: .zero)
        center.tick()
        XCTAssertTrue(source.watched.0.isEmpty)
    }

    /// Автоскрытие: числа переживают паузу, сбор начинается сразу с появлением панели.
    func testMonitorKeepsValuesWhilePanelIsHidden() {
        let center = center(), source = Source()
        center.monitor.source = source
        center.settings.monitor.readings = [.cpu]
        center.update([strip(center)], cursor: .zero)
        center.update([strip(center, isShown: false)], cursor: .zero)
        XCTAssertTrue(source.watched.0.isEmpty)
        XCTAssertNotNil(center.monitor.values[.cpu])
        center.update([strip(center)], cursor: .zero)
        XCTAssertEqual(source.watched.0, [.cpu])
    }

    func testMonitorClickOpensAndClosesTopApps() {
        let center = center(), source = Source()
        center.monitor.source = source
        center.settings.monitor.readings = [.cpu]
        center.update([strip(center)], cursor: .zero)
        center.click(.monitor, on: 1)
        XCTAssertTrue(source.topWatched)
        XCTAssertEqual(center.busyDisplay, 1)
        center.click(.monitor, on: 1)
        XCTAssertFalse(source.topWatched)
        XCTAssertNil(center.busyDisplay)
    }

    /// Открытый список показаний не должен сам подключаться к интернету.
    func testEditorDoesNotPingInternet() {
        let center = center(), source = Source()
        center.monitor.source = source
        center.watchForEditor(true)
        XCTAssertTrue(source.watched.0.contains(.cpu))
        XCTAssertFalse(source.watched.0.contains(.internetPing))
        XCTAssertFalse(source.watched.0.contains(.pcPing))
        center.watchForEditor(false)
        XCTAssertTrue(source.watched.0.isEmpty)
    }
}
