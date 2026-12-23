import AppKit
import XCTest
@testable import MUDock

/// Системный Dock: только подмена, настоящие настройки Mac не читаются и не меняются.
@MainActor
final class SystemDockTests: XCTestCase {
    @MainActor
    private final class Fake {
        var autohide = false, isAllowed = true, writes: [Bool] = [], asks: [Bool] = [], fails = false
        /// Запись принята, но видна не сразу.
        var lags = false
        var onAsk: () -> Void = {}
        var access: SystemDockAccess {
            SystemDockAccess(autohide: { self.autohide },
                             permission: { ask in self.asks.append(ask); self.onAsk(); return self.isAllowed },
                             setAutohide: { value in
                                 self.writes.append(value)
                                 if self.fails { return false }
                                 if !self.lags { self.autohide = value }
                                 return true
                             })
        }
    }

    private let suite = "system-dock-tests-\(UUID().uuidString)"
    private var defaults: UserDefaults!
    private let fake = Fake()

    override func setUp() { defaults = UserDefaults(suiteName: suite) }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func dock() -> SystemDock { SystemDock(access: fake.access, defaults: defaults) }

    func testHideRemembersAndRestores() async {
        let dock = dock()
        let outcome = await dock.hide(ask: true)
        XCTAssertEqual(outcome, .hidden)
        XCTAssertTrue(fake.autohide)
        XCTAssertEqual(dock.before, false)
        dock.restore()
        XCTAssertFalse(fake.autohide)
        XCTAssertNil(dock.before)
        XCTAssertEqual(fake.writes, [true, false])
    }

    /// Автоскрытие уже включено: ничего не меняем, разрешения не просим, при выключении оно остаётся.
    func testAlreadyHidden() async {
        fake.autohide = true
        let dock = dock()
        let outcome = await dock.hide(ask: true)
        XCTAssertEqual(outcome, .hidden)
        XCTAssertFalse(dock.needsRestore)
        dock.restore()
        XCTAssertTrue(fake.autohide)
        XCTAssertTrue(fake.writes.isEmpty && fake.asks.isEmpty)
    }

    func testDenied() async {
        fake.isAllowed = false
        let dock = dock()
        let outcome = await dock.hide(ask: true)
        XCTAssertEqual(outcome, .problem)
        XCTAssertEqual(dock.problem, .denied)
        XCTAssertNil(dock.before)
        XCTAssertTrue(fake.writes.isEmpty)
        XCTAssertFalse(dock.isActive)
    }

    func testFailedWriteLeavesNoRecord() async {
        fake.fails = true
        let dock = dock()
        let outcome = await dock.hide(ask: true)
        XCTAssertEqual(outcome, .problem)
        XCTAssertEqual(dock.problem, .failed)
        XCTAssertNil(dock.before)
    }

    /// Упали спрятанными: следующий запуск продолжает и помнит, как было до первого раза; либо возвращает.
    func testCrashContinuesOrRestores() async {
        _ = await dock().hide(ask: true)
        let next = dock()
        let outcome = await next.hide(ask: false)
        XCTAssertEqual(outcome, .hidden)
        XCTAssertEqual(next.before, false)
        let another = dock()
        another.restore()
        XCTAssertFalse(fake.autohide)
        XCTAssertNil(another.before)
    }

    /// Упали, а человек выключил автоскрытие сам: не прячем снова и не пишем поверх.
    func testUserChoiceAfterCrashStays() async {
        _ = await dock().hide(ask: true)
        fake.autohide = false
        fake.writes = []
        let next = dock()
        let outcome = await next.hide(ask: false)
        XCTAssertEqual(outcome, .declined)
        XCTAssertNil(next.before)
        XCTAssertTrue(fake.writes.isEmpty)
    }

    func testUserChoiceWhileHiddenStays() async {
        let dock = dock()
        _ = await dock.hide(ask: true)
        XCTAssertTrue(dock.check())
        fake.autohide = false
        XCTAssertFalse(dock.check())
        fake.autohide = true
        dock.restore()
        XCTAssertTrue(fake.autohide, "включил обратно сам — его значение")
        XCTAssertEqual(fake.writes, [true])
    }

    /// Запись видна не сразу: это не решение человека.
    func testSlowWriteIsNotUserChoice() async {
        fake.lags = true
        let dock = dock()
        _ = await dock.hide(ask: true)
        XCTAssertTrue(dock.check())
        dock.restore()
        XCTAssertEqual(fake.writes, [true, false])
    }

    func testFailedRestoreKeepsRecord() async {
        let dock = dock()
        _ = await dock.hide(ask: true)
        fake.fails = true
        dock.restore()
        XCTAssertEqual(dock.problem, .failed)
        XCTAssertTrue(dock.needsRestore)
        fake.fails = false
        dock.restore()
        XCTAssertFalse(fake.autohide)
        XCTAssertNil(dock.before)
    }

    /// Выключили и сразу включили, а macOS ещё отдаёт старое «включено»: за выбор человека это не считаем.
    func testQuickRestartWithStaleValue() async {
        let dock = dock()
        _ = await dock.hide(ask: true)
        fake.lags = true
        dock.restore()
        XCTAssertTrue(fake.autohide, "запись ещё не видна")
        fake.lags = false
        let outcome = await dock.hide(ask: false)
        XCTAssertEqual(outcome, .hidden)
        XCTAssertEqual(dock.before, false, "есть что вернуть")
        XCTAssertEqual(fake.writes, [true, false, true])
        dock.restore()
        XCTAssertFalse(fake.autohide)
    }

    /// Осталась запись после неудачного возврата, автоскрытие выключил человек. Новое согласие важнее старой записи.
    func testConsentBeatsOldRecord() async {
        defaults.set(false, forKey: SystemDock.key)
        let controller = DockController(store: DockSettingsStore(defaults), trash: DockTrash(state: { .empty }, open: {}, recycle: { _ in }), system: dock())
        controller.isScreenLocked = { false }
        controller.start()
        await settle()
        controller.setHidesSystemDock(true)
        await settle()
        XCTAssertTrue(fake.autohide)
        XCTAssertTrue(controller.settings.hidesSystemDock)
        controller.stop()
    }

    /// Передумал, пока macOS спрашивала разрешение.
    func testCancelledWhileAsking() async {
        let dock = dock()
        fake.onAsk = { dock.restore() }
        let outcome = await dock.hide(ask: true)
        XCTAssertEqual(outcome, .superseded)
        XCTAssertTrue(fake.writes.isEmpty)
        XCTAssertFalse(dock.isActive)
    }

    /// Контроллер: согласие прячет, остановка возвращает, выбор остаётся; следующий запуск не спрашивает.
    func testControllerLifecycle() async throws {
        let controller = DockController(store: DockSettingsStore(defaults), trash: DockTrash(state: { .empty }, open: {}, recycle: { _ in }),
                                        system: dock())
        XCTAssertFalse(controller.settings.hidesSystemDock, "без согласия ничего не меняем")
        controller.start()
        await settle()
        XCTAssertTrue(fake.writes.isEmpty && fake.asks.isEmpty)
        controller.setHidesSystemDock(true)
        await settle()
        XCTAssertTrue(fake.autohide && controller.canRestoreSystemDock)
        controller.stop()
        XCTAssertFalse(fake.autohide)
        XCTAssertTrue(controller.settings.hidesSystemDock)
        controller.start()
        await settle()
        XCTAssertTrue(fake.autohide)
        XCTAssertEqual(fake.asks, [true, false], "запрос macOS — только при согласии")
        controller.restoreSystemDock()
        XCTAssertFalse(fake.autohide)
        XCTAssertFalse(controller.settings.hidesSystemDock)
        controller.stop()
    }

    /// Dock выключен — системный не трогаем, что бы ни меняли в настройках.
    func testStoppedControllerDoesNothing() async {
        let controller = DockController(store: DockSettingsStore(defaults), trash: DockTrash(state: { .empty }, open: {}, recycle: { _ in }), system: dock())
        func check(_ note: String) async {
            controller.setHidesSystemDock(true)
            controller.settings.placements["M"] = .left
            controller.settings.autoHide.toggle()
            await settle()
            XCTAssertTrue(fake.writes.isEmpty && fake.asks.isEmpty && !fake.autohide, note)
            XCTAssertFalse(controller.isRunning, note)
            XCTAssertTrue(controller.windowNumbers.isEmpty, note)
        }
        await check("ещё не включали")
        controller.setHidesSystemDock(false)
        controller.start()
        controller.stop()
        await check("включили и выключили")
    }

    /// При входе в систему System Events ещё не готов: три попытки с паузой, потом тишина.
    func testRetry() {
        var retry = DockSystemRetry(since: 100)
        XCTAssertFalse(retry.isDue(105))
        XCTAssertTrue(retry.isDue(110))
        XCTAssertFalse(retry.isDue(111))
        XCTAssertTrue(retry.isDue(121))
        XCTAssertTrue(retry.isDue(140))
        XCTAssertFalse(retry.isDue(1000))
    }

    /// Отказ в разрешении: выключатель возвращается, причина видна.
    func testControllerDenied() async {
        fake.isAllowed = false
        let controller = DockController(store: DockSettingsStore(defaults), trash: DockTrash(state: { .empty }, open: {}, recycle: { _ in }),
                                        system: dock())
        controller.start()
        controller.setHidesSystemDock(true)
        await settle()
        XCTAssertFalse(controller.settings.hidesSystemDock)
        XCTAssertEqual(controller.systemProblem, .denied)
        controller.stop()
    }

    func testGuardedDisplays() {
        func state(_ id: CGDirectDisplayID, covered: Bool = false, _ placement: DockPlacement = .bottom) -> DockPanelState {
            DockPanelState(displayID: id, items: [], isCovered: covered, placement: placement)
        }
        let states = [state(1), state(2, covered: true), state(3, .left)]
        XCTAssertEqual(DockEdgeKeeper.guarded(states + [state(4, .right)], isStreamFront: false), [1, 3, 4], "край панели не важен")
        XCTAssertTrue(DockEdgeKeeper.guarded(states, isStreamFront: true).isEmpty)
        // «Нет» — панели на мониторе не бывает, охранять нечего.
        var settings = DockSettings()
        settings.placements = ["M": .left, "S": .none]
        let displays = [DockDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), uuid: "M"),
                        DockDisplay(id: 2, frame: CGRect(x: 1000, y: 0, width: 1000, height: 800), uuid: "S")]
        XCTAssertEqual(DockEdgeKeeper.guarded(DockComposer.panels(windows: [], apps: [], displays: displays, settings: settings), isStreamFront: false), [1])
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    /// Вырез камеры: полноэкранное окно начинается ниже верха экрана; просто развёрнутое стоит так же, но край охраняется.
    func testFullScreenUnderNotch() {
        let app = DockApp(pid: 1, name: "A"), frame = CGRect(x: 0, y: 0, width: 1710, height: 1107)
        let window = DockWindow(id: 1, pid: 1, frame: CGRect(x: 0, y: 38, width: 1710, height: 1069))
        func covered(_ isFullScreen: Bool) -> Bool {
            DockComposer.panels(windows: [window], apps: [app], displays: [DockDisplay(id: 1, frame: frame, isFullScreenSpace: isFullScreen)])[0].isCovered
        }
        XCTAssertTrue(covered(true))
        XCTAssertFalse(covered(false))
    }

    /// Во время трансляции выбор окна прозрачен, пока его не уберут из картинки; дальше окно то же самое.
    func testPickerIsVeiledWhileLive() {
        let picker = DockPicker()
        var done: (@MainActor () -> Void)?, asked = 0
        picker.veil = DockVeil(isLive: { true }, hideFromViewers: { done = $0; asked += 1 })
        func open() {
            picker.open(DockPicker.Target(display: 1, pid: 1),
                        model: DockPickerModel(appName: "A", icon: NSImage(), cards: [DockCard(id: 1, title: "a")], showsImages: false),
                        anchor: .zero, placement: .bottom, visible: CGRect(x: 0, y: 0, width: 1000, height: 700), isHover: true, choose: { _ in })
        }
        open()
        XCTAssertEqual(picker.alpha, 0)
        done?()
        XCTAssertEqual(picker.alpha, 1)
        picker.close()
        open()
        XCTAssertEqual(picker.alpha, 1)
        XCTAssertEqual(asked, 1)
        picker.close()
    }
}
