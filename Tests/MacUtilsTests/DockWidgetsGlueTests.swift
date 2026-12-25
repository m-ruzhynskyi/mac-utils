import Carbon.HIToolbox
import MUDock
@testable import MUMusic
import MUPCStatus
import XCTest
@testable import MacUtils
@testable import MUCore

@MainActor
final class DockWidgetsGlueTests: XCTestCase {
    private final class Probe: PCPortProbing, @unchecked Sendable {
        var hosts: [String] = []
        func probe(host: String, port: UInt16, timeout: TimeInterval) async -> Int? { hosts.append(host); return 12 }
    }

    func testCollectorCountsOnlyWhatIsShown() {
        let model = SystemMonitorModel()
        XCTAssertFalse(model.isSampling)
        model.watch("dock", [.cpu], period: 5)
        XCTAssertEqual(model.metrics, [.cpu])
        XCTAssertEqual(model.period, 5)
        XCTAssertNil(model.memory)
        XCTAssertFalse(model.isReady(.cpu))
        model.start()
        XCTAssertEqual(model.period, 1)
        XCTAssertNotNil(model.memory)
        model.stop()
        XCTAssertEqual(model.metrics, [.cpu])
        XCTAssertEqual(model.period, 5)
        model.watch("dock", [], period: 5)
        XCTAssertFalse(model.isSampling)
    }

    /// Сочетание занято, только пока Dock включён, и ни с чем не совпадает — ни с Mac Utils, ни с macOS.
    func testMiniWindowHotKeyLivesWithDock() {
        let center = HotKeyCenter()
        center.carbonRegister = { _, _ in (OSStatus(eventHotKeyExistsErr), nil) }
        let actions: [(HotKeyAction, AppAction)] = [(.dockMiniWindow, .dockMiniWindow), (.dockWatchArea, .dockWatchArea), (.dockRemoveArea, .dockRemoveArea)]
        for isOn in [false, true, false] {
            DockGlue.shared.syncHotKey(isOn: isOn, center: center)
            for (key, _) in actions { XCTAssertEqual(center.isRequested(id: key.hotKeyID), isOn) }
        }
        for (key, action) in actions {
            XCTAssertNil(HotKeyConflicts.system(key.defaultCombo))
            XCTAssertEqual(HotKeyAction.allCases.filter { $0.defaultCombo == key.defaultCombo }, [key])
            XCTAssertEqual(action.gate { $0 != "dock" }, .offerEnable("dock"))
        }
    }

    /// Плеер занят один раз и освобождается; до первого показа его вовсе нет.
    func testMusicHoldsPlayerOnlyWhileShown() {
        let player = NowPlaying()
        var made = 0
        let glue = DockMusicGlue(player: { made += 1; return player })
        glue.watch(.off) {}
        XCTAssertEqual(made, 0)
        glue.watch(.on) {}
        glue.watch(.on) {}
        XCTAssertEqual(player.users, 1)
        glue.watch(.idle) {}
        XCTAssertEqual(player.users, 0)
        glue.watch(.on) {}
        glue.watch(.off) {}
        glue.watch(.off) {}
        XCTAssertEqual(player.users, 0)
        // Вкладка «Музыка» открыта — её помощника виджет не останавливает.
        player.attach()
        glue.watch(.on) {}
        glue.watch(.off) {}
        XCTAssertEqual(player.users, 1)
        player.detach()
        player.stopIfUnused()
    }

    /// Только «Музыка» и Spotify: браузер, видео и мессенджеры для виджета — тишина.
    func testMusicStates() {
        let music = "com.apple.Music"
        func state(_ track: NowPlaying.Track?, last: NowPlaying.Track? = nil, running: [String] = [music]) -> MusicState { DockMusicGlue.state(track: track, last: last, running: running) }
        var track = NowPlaying.Track()
        (track.title, track.app, track.bundle, track.duration, track.playing) = ("Song", "Music", music, 100, true)
        XCTAssertEqual(state(track).kind, .playing)
        XCTAssertEqual(state(track).subtitle, "Music")
        (track.artist, track.playing) = ("Band", false)
        XCTAssertEqual(state(track).kind, .paused)
        XCTAssertEqual(state(track).subtitle, "Band")
        XCTAssertEqual(state(nil, last: track).kind, .last)
        XCTAssertEqual(state(nil), MusicState())
        // Прошлый плеер закрыт: «продолжить» запустило бы его.
        XCTAssertEqual(state(nil, last: track, running: ["com.spotify.client"]), MusicState())
        for bundle in ["com.apple.Safari", "ru.keepcoder.Telegram", ""] {
            track.bundle = bundle
            XCTAssertEqual(state(track), MusicState(), bundle)
            XCTAssertEqual(state(nil, last: track), MusicState(), bundle)
        }
        track.bundle = "com.spotify.client"
        XCTAssertEqual(state(track, running: ["com.spotify.client"]).kind, .paused)
    }

    /// Клик показывает окно открытого плеера; закрытый не запускается.
    func testMusicNeverLaunchesPlayer() {
        var running: [String] = [], shown: [String] = []
        let player = NowPlaying(), glue = DockMusicGlue(running: { running }, show: { shown.append($0) }, player: { player })
        XCTAssertFalse(glue.isRunning)
        glue.press()
        XCTAssertEqual(shown, [])
        running = ["com.spotify.client"]
        XCTAssertTrue(glue.isRunning)
        if glue.state.kind == .empty { glue.press(); XCTAssertEqual(shown, ["com.spotify.client"]) }
    }

    /// Плитка приходит и уходит по сообщениям macOS о своих плеерах, а не о любых программах.
    func testMusicWatchesOnlyPlayers() async {
        var changes = 0
        let glue = DockMusicGlue(running: { [] }, show: { _ in })
        glue.watchPlayer { changes += 1 }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(changes, 0)
    }

    func testInternetIsPingedOnlyWhenChosen() async {
        let probe = Probe(), glue = DockWidgetsGlue(stats: SystemMonitorModel(), tasks: TaskManagerModel(), probe: probe)
        glue.watch([.uptime], period: 2) {}
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(probe.hosts.isEmpty)
        let done = expectation(description: "ping")
        glue.watch([.internetPing], period: 2) { done.fulfill() }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(probe.hosts, [DockWidgetsGlue.internetHost])
        XCTAssertNotNil(glue.value(.internetPing))
        // Панель спряталась и выехала: значение на месте, раньше срока не подключаемся.
        glue.watch([], period: 2) {}
        XCTAssertNotNil(glue.value(.internetPing))
        glue.watch([.internetPing], period: 2) {}
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(probe.hosts.count, 1)
        glue.watch([], period: 2) {}
        let now = Date()
        XCTAssertEqual(DockWidgetsGlue.internetPause(last: nil, now: now), 0)
        XCTAssertEqual(DockWidgetsGlue.internetPause(last: now.addingTimeInterval(-4), now: now), 6, accuracy: 0.01)
        XCTAssertEqual(DockWidgetsGlue.internetPause(last: now.addingTimeInterval(-40), now: now), 0)
    }

    /// Функция «ПК» выключена: монитор ПК не запущен, вечного «…» на панели нет.
    func testPCReadingsNeedRunningMonitor() throws {
        let name = "DockWidgetsGlueTests.\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("192.0.2.1", forKey: PCStatusPrefs.address)
        let pc = PCStatusMonitor(probe: Probe(), network: nil, moonlight: { _ in nil }, defaults: defaults)
        XCTAssertNotNil(pc.target)
        let glue = DockWidgetsGlue(stats: SystemMonitorModel(), tasks: TaskManagerModel(), pc: pc, probe: Probe())
        XCTAssertFalse(glue.isAvailable(.pcPing))
        XCTAssertFalse(glue.isAvailable(.pcPower))
    }

    /// После паузы процессор не становится «—».
    func testCollectorKeepsLastValueAfterPause() async throws {
        let model = SystemMonitorModel()
        model.watch("dock", [.cpu], period: 5)
        try await Task.sleep(for: .milliseconds(300))
        model.tick()
        XCTAssertTrue(model.isReady(.cpu))
        model.watch("dock", [], period: 5)
        model.watch("dock", [.cpu], period: 5)
        XCTAssertTrue(model.isReady(.cpu))
        model.watch("dock", [], period: 5)
    }

    /// Доля — в целых процентах: невидимые сотые не заставляют плитку перерисовываться.
    func testShareIsRoundedToShownPercent() throws {
        let stats = SystemMonitorModel(), glue = DockWidgetsGlue(stats: stats, tasks: TaskManagerModel(), probe: Probe())
        stats.watch("dock", [.memory], period: 5)
        defer { stats.watch("dock", [], period: 5) }
        let share = try XCTUnwrap(glue.value(.memory)?.fraction) * 100
        XCTAssertEqual(share, share.rounded(), accuracy: 0.000_001)
    }

    func testTopAppsSkipUnknownAndIdle() {
        func row(_ name: String, _ cpu: Double, known: Bool = true) -> ProcessRow { ProcessRow(pid: pid_t(cpu) + 1, name: name, isApp: true, user: "u", cpu: cpu, memory: 0, statsKnown: known) }
        XCTAssertEqual(DockWidgetsGlue.top([row("A", 5), row("B", 80), row("C", 0), row("D", 90, known: false), row("E", 10), row("F", 1)]).map(\.name), ["B", "E", "A"])
    }

    func testSensors() {
        XCTAssertTrue(ChipTemperature.isChip("PMU tdie1"))
        XCTAssertFalse(ChipTemperature.isChip("gas gauge battery"))
        XCTAssertEqual(ChipTemperature.average([0, 40, 60, 4000]), 50)
        XCTAssertNil(ChipTemperature.average([0]))
        XCTAssertEqual(SystemStats.gpuUsage(["Device Utilization %": 37]), 0.37)
        XCTAssertNil(SystemStats.gpuUsage([:]))
    }
}
