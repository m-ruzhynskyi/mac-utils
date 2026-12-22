import AppKit
import SwiftUI
import XCTest
import MUCore
import MUL10n
@testable import MacUtils
@testable import MUDesign
@testable import MUPCRemote
@testable import MUPCStatus
@testable import MUPower

/// Снимки панели значка ПК: демо-данные, без сети, окна за пределами экрана. Только с `MU_POWER_SNAPSHOTS=<папка>`.
@MainActor
final class PowerPanelSnapshotTests: XCTestCase {
    private final class DemoProbe: PCPortProbing, @unchecked Sendable {
        var ms: Int? = 18
        func probe(host: String, port: UInt16, timeout: TimeInterval) async -> Int? { ms }
    }
    private final class DemoTailscale: TailscaleReading, @unchecked Sendable {
        func status(address: String) async -> TailscaleStatus.Report? { .init(running: true, selfOnline: true, peerOnline: false) }
    }
    private final class Clock: @unchecked Sendable { var now = Date() }

    func testPanel() async throws {
        guard let path = ProcessInfo.processInfo.environment["MU_POWER_SNAPSHOTS"], !path.isEmpty else {
            throw XCTSkip("Задайте MU_POWER_SNAPSHOTS=<папка>")
        }
        let savedLanguage = MUL10n.language
        defer { MUL10n.language = savedLanguage }
        // Языки, этап 6a: MU_SNAPSHOT_LANG=uk|en — те же снимки на другом языке.
        if let code = ProcessInfo.processInfo.environment["MU_SNAPSHOT_LANG"], let language = AppLanguage(rawValue: code) { MUL10n.language = language }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suiteName = "mac-utils.power-snapshots"
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }
        _ = NSApplication.shared

        let on = await monitor(online: true, suite: suite), gone = await monitor(online: false, suite: suite)
        let actions = PCStatusActions(connect: { _ in }, openSettings: {}, connectTitle: "Рабочий стол ПК", connectKey: "⌃⌥⌘W")
        let ac = PowerUPS(name: "Рабочий ПК", onBattery: false, percent: 100)
        // Блок ДБЖ — только состояние (#244: Mac Utils не говорит, кто выключит ПК).
        let battery = PowerUPS(name: "Рабочий ПК", onBattery: true, percent: 64, minutesLeft: 18, onBatterySec: 2820)
        let states: [(String, PowerService, PCStatusMonitor)] = [
            ("normal", demo(suite, hour: 17.5, power: .on, ups: ac), on),
            ("off", demo(suite, hour: 18.78, power: .off, ups: battery), on),
            ("pc-gone", demo(suite, hour: 17.5, power: .on,
                             ups: PowerUPS(name: "Рабочий ПК", onBattery: nil, note: "ПК не в сети · последние данные ДБЖ в 16:40 (заряд 100 %)")), gone),
            ("no-pi", demo(suite, hour: 17.5, power: .on, ups: ac, silentSince: 16.1), on),
        ]
        for (name, service, monitor) in states {
            for dark in [false, true] {
                let view = PCPanelView(power: service, monitor: monitor, actions: actions, openLightSettings: {}, expanded: name == "off",
                                       tab: .light)
                    .background(Color.dsBg)
                try render(view, dark: dark, suite: suite, to: folder.appendingPathComponent("panel-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
        // Вкладка «ПК» (winapp-hidden-1212): одна карточка на ПК, у ПК из Moonlight — монитор Moonlight и «Moonlight ▾».
        let pcStates: [(String, PowerService, PCStatusMonitor, Bool)] = [
            ("normal", states[0].1, on, true),
            ("pc-gone", states[2].1, gone, false),
        ]
        for (name, service, monitor, online) in pcStates {
            for dark in [false, true] {
                let view = PCPanelView(power: service, monitor: monitor, actions: actions, openLightSettings: {},
                                       remote: remote(online: online, suite: suite), tab: .pc,
                                       clock: { Self.today.addingTimeInterval(17.5 * 3600) })
                    .background(Color.dsBg)
                try render(view, dark: dark, suite: suite, to: folder.appendingPathComponent("panel-tab-pc-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
        // pc-row-desk-1221: как у владельца — «PC» (основной в списке) и «ptah» (тот, что в Moonlight). «До» — как в
        // прошлой версии: у «PC» только RDP (без `connectPC`); «после» — «Рабочий стол» у каждого, при RDP недоступен — главный.
        var rowActions = actions
        rowActions.connectPC = { _, _ in }
        for (name, rdp) in [("rdp", true), ("nordp", false)] {
            for (when, acts) in [("before", actions), ("after", rowActions)] {
                let view = PCPanelView(power: states[0].1, monitor: on, actions: acts, openLightSettings: {},
                                       remote: ownerPCs(rdp: rdp, suite: suite), tab: .pc,
                                       clock: { Self.today.addingTimeInterval(17.5 * 3600) })
                    .background(Color.dsBg)
                try render(view, dark: true, suite: suite, to: folder.appendingPathComponent("pc-row-\(when)-\(name).png"))
            }
        }
        // Параметры → «Windows-ПК» → группа «Windows App» (настройка включена).
        suite.set(true, forKey: Pref.windowsAppHidden)
        for dark in [false, true] {
            let group = VStack(alignment: .leading, spacing: DS.Space.s) { WindowsAppSettingsGroup() }
                .padding(DS.Space.l).frame(width: 640, alignment: .leading).background(Color.dsBg)
            try render(group, dark: dark, suite: suite, to: folder.appendingPathComponent("settings-windows-app-\(dark ? "dark" : "light").png"))
        }
    }

    /// Скрин владельца: «PC» — первый, на связи MU Link, RDP есть или нет; «ptah» — в Moonlight (тот же адрес), RDP есть.
    private func ownerPCs(rdp: Bool, suite: UserDefaults) -> PCRemoteModel {
        let model = PCRemoteModel(defaults: suite)
        let pc = PCRemoteInfo(id: "main", name: "PC", host: "100.64.0.9", appName: "MU Station", link: .online, rdpPort: rdp,
                              uptime: 120, power: .ac)
        let ptah = PCRemoteInfo(id: "pc-2", name: "ptah", host: "100.101.102.103", appName: "MU Station", link: .online, rdpPort: true,
                                uptime: 120, power: .ac)
        model.pcs = [pc, ptah]
        model.hotKeyKeys = { ["⌃", "⌥", "⌘", "R"] }
        return model
    }

    /// Два ПК: «Рабочий ПК» — тот, что в Moonlight (тот же адрес), и «Ноутбук» без связи, его можно разбудить.
    private func remote(online: Bool, suite: UserDefaults) -> PCRemoteModel {
        let now = Self.today.addingTimeInterval(17.5 * 3600)
        let model = PCRemoteModel(defaults: suite)
        var work = PCRemoteInfo(id: "main", name: "Рабочий ПК", host: "100.101.102.103", appName: "MU Station",
                                link: online ? .online : .offline(since: now.addingTimeInterval(-50 * 60)), rdpPort: online,
                                uptime: online ? 3 * 3600 + 720 : nil, power: online ? .ac : .battery(percent: 100),
                                statusAt: now.addingTimeInterval(online ? 0 : -50 * 60))
        if online { work.events = [.init(.updated(app: "MU Station", version: "1.5.0"), at: now.addingTimeInterval(-40 * 60))] }
        let laptop = PCRemoteInfo(id: "pc-2", name: "Ноутбук", host: "192.168.1.20", appName: "MU Station",
                                link: .offline(since: nil), rdpPort: false, wake: .ready)
        model.pcs = [work, laptop]
        model.hotKeyKeys = { ["⌃", "⌥", "⌘", "R"] }
        return model
    }

    /// Часы монитора — того же дня, что и демо-свет: ПК в сети с 14:18 или пропал в 16:40, на часах 17:30.
    private func monitor(online: Bool, suite: UserDefaults) async -> PCStatusMonitor {
        let prefs: [String: Any] = ["hosts.size": NSNumber(value: 1), "hosts.1.manualaddress": "100.101.102.103",
                                    "hosts.1.customname": "Рабочий ПК", "width": NSNumber(value: 2560), "height": NSNumber(value: 1664),
                                    "fps": NSNumber(value: 60), "bitrate": NSNumber(value: 25_000)]
        let probe = DemoProbe(), clock = Clock(), day = Self.today
        clock.now = day.addingTimeInterval(16.66 * 3600)
        let m = PCStatusMonitor(probe: probe, tailscale: DemoTailscale(), network: nil, moonlight: { prefs[$0] }, defaults: suite,
                                now: { clock.now })
        await m.check()
        m.noteLink(PCLinkSnapshot(online: true, pingMs: 18, uptime: 3 * 3600 + 720, host: "100.101.102.103"))
        await settle(m)
        if online {
            if MUL10n.language == .ru { XCTAssertEqual(m.headline, "В сети") }
        } else {
            m.noteLink(PCLinkSnapshot(online: false, host: "100.101.102.103"))
            probe.ms = nil
            // «Пропал» — после нескольких молчащих проверок подряд.
            for _ in 0..<8 {
                clock.now = clock.now.addingTimeInterval(10)
                await settle(m)
            }
            XCTAssertEqual(m.state, .gone)
            clock.now = day.addingTimeInterval(17.5 * 3600)
        }
        return m
    }

    private func settle(_ monitor: PCStatusMonitor) async {
        try? await Task.sleep(nanoseconds: 20_000_000)
        await monitor.check()
    }

    private static var demoCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3600)!
        return calendar
    }
    private static var today: Date { demoCalendar.startOfDay(for: Date()) }

    /// Выдуманный день: отключения 04–07, 11–14, 18–21 и 22–00.
    private func demo(_ suite: UserDefaults, hour: Double, power: PowerState, ups: PowerUPS, silentSince: Double? = nil) -> PowerService {
        let calendar = Self.demoCalendar, start = Self.today
        func t(_ h: Double) -> Date { start.addingTimeInterval(h * 3600) }
        let now = t(hour)
        final class Box: @unchecked Sendable { var now = Date() }
        let box = Box()
        box.now = t(11.2)
        suite.removeObject(forKey: PowerPrefs.upsLog) // у каждого состояния свои события
        let service = PowerService(transport: Silent(), tokens: NoToken(), defaults: suite, calendar: calendar, clock: { box.now })
        service.ups = PowerUPS(name: ups.name, onBattery: false)
        service.ups = PowerUPS(name: ups.name, onBattery: true)
        box.now = t(14.3)
        service.ups = PowerUPS(name: ups.name, onBattery: false)
        box.now = now
        service.ups = ups
        let heard = silentSince.map(t) ?? now
        let since = power == .on ? t(14.3) : t(18)
        let status = PowerStatus(now: heard, power: power, since: since, lastCheckAt: heard,
                                 sensors: [.init(kind: "lamp", online: power == .on), .init(kind: "router", online: true)], group: "2.1")
        let days = [PowerSchedule.Day(date: "d0", dayStart: start, status: "applies"),
                    PowerSchedule.Day(date: "d1", dayStart: t(24), status: "applies")]
        let planned: [(Double, Double)] = [(4, 7), (11, 14), (18, 21), (22, 24), (32, 35), (39, 42)]
        var outages = [PowerSpan(start: t(4.1), end: t(7.15)), PowerSpan(start: t(11.2), end: t(14.3))]
        for (day, hours) in [(1, 3.0), (2, 9.2), (3, 5.7), (5, 6.0), (6, 8.5)] {
            outages.append(PowerSpan(start: t(-24 * Double(day) + 8), end: t(-24 * Double(day) + 8 + hours)))
        }
        if power == .off { outages.append(PowerSpan(start: t(18), end: nil)) }
        let history = PowerHistory(from: t(-200), trackingSince: t(-200), outages: outages, gaps: [PowerSpan(start: t(-96), end: t(-72))])
        service.show(reading: PowerReading(status: status, receivedAt: heard),
                     schedule: PowerSchedule(group: "2.1", days: days, outages: planned.map { PowerSpan(start: t($0.0), end: t($0.1)) }),
                     history: history, failure: silentSince == nil ? nil : .piSilent)
        return service
    }

    private struct Silent: PowerTransport {
        func get(_ path: String, endpoint: PowerEndpoint, token: String, headers: [String: String]) async throws -> PowerResponse {
            throw PowerHTTPError.closed
        }
        func events(endpoint: PowerEndpoint, token: String, lastID: String?) -> AsyncThrowingStream<PowerSSE.Event, Error> {
            AsyncThrowingStream { $0.finish() }
        }
    }
    private struct NoToken: PowerTokenStore {
        func load() -> String? { nil }
        func save(_ token: String) throws {}
    }

    private func render<V: View>(_ view: V, dark: Bool, suite: UserDefaults, to url: URL) throws {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let host = NSHostingView(rootView: view.defaultAppStorage(suite).environment(\.controlActiveState, .key))
        host.appearance = appearance
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        // Окно за пределами экрана: пользователь его не видит.
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = appearance
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }
}
