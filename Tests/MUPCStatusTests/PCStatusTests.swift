import Network
import XCTest
@testable import MUPCStatus

/// MOON-3: переходы состояний, разбор настроек Moonlight и Tailscale, команда «Подключить» (только строка),
/// монитор с поддельными проверками. Ни сети, ни Moonlight, ни Tailscale тесты не трогают.
final class PCStatusTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    // MARK: - Переходы состояний

    func testOnlineThenGoneAfterSixtySecondsOfSilence() {
        var m = PCStatusMachine(now: t0)
        XCTAssertEqual(m.state, .checking)
        XCTAssertEqual(m.update(PCProbe(sunshine: true), now: at(0)), [])
        XCTAssertEqual(m.state, .online)
        XCTAssertEqual(m.since, at(0))
        // Одна-две пропущенные проверки — ещё «в сети».
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(30)), [])
        XCTAssertEqual(m.state, .online)
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(60)), [])
        XCTAssertEqual(m.state, .online)
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(70)), [.gone(lastHeard: at(0))])
        XCTAssertEqual(m.state, .gone)
        XCTAssertEqual(m.since, at(0), "нет с момента последнего ответа")
        XCTAssertEqual(m.update(PCProbe(sunshine: false), now: at(80)), [], "окно — один раз")
        // Вернулся через час.
        XCTAssertEqual(m.update(PCProbe(sunshine: true), now: at(3600)), [.back(away: 3600)])
        XCTAssertEqual(m.state, .online)
        XCTAssertEqual(m.since, at(3600))
    }

    func testSunshineDownWhenTailscaleOrLinkAliveAnnouncedAfterGrace() {
        var m = PCStatusMachine(now: t0)
        _ = m.update(PCProbe(sunshine: true), now: at(0))
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: true), now: at(10)), [])
        XCTAssertEqual(m.state, .sunshineDown, "жёлтая точка — сразу")
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: true), now: at(30)), [])
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: true), now: at(40)), [.sunshineDown], "окно — после 30 с")
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: true), now: at(200)), [], "одно окно")
        // Только MU Link жив (без Tailscale CLI) — тоже «Sunshine не отвечает», не «пропал».
        var n = PCStatusMachine(now: t0)
        _ = n.update(PCProbe(sunshine: false, tailscale: nil, link: true), now: at(100))
        XCTAssertEqual(n.state, .sunshineDown)
        // Sunshine поднялся — снова в сети, без окна «вернулся» (ПК не пропадал).
        XCTAssertEqual(m.update(PCProbe(sunshine: true), now: at(210)), [])
        XCTAssertEqual(m.state, .online)
    }

    func testPCOffAtLaunchIsSilentAndBackHasNoDuration() {
        var m = PCStatusMachine(now: t0)
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(10)), [])
        XCTAssertEqual(m.state, .checking)
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(61)), [], "с запуска не видели — без окна")
        XCTAssertEqual(m.state, .gone)
        XCTAssertEqual(m.update(PCProbe(sunshine: true), now: at(500)), [.back(away: nil)], "сколько не было — неизвестно")
    }

    func testNoInternetOnMacIsNotGone() {
        var m = PCStatusMachine(now: t0)
        _ = m.update(PCProbe(sunshine: true), now: at(0))
        XCTAssertEqual(m.update(PCProbe(macOnline: false, sunshine: false), now: at(10)), [])
        XCTAssertEqual(m.state, .macOffline)
        XCTAssertEqual(m.update(PCProbe(macOnline: false, sunshine: false), now: at(600)), [], "час без сети — не «пропал»")
        XCTAssertEqual(m.state, .macOffline)
        // Сеть вернулась, ПК ещё не ответил — сначала проверка, отсчёт 60 с заново.
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(610)), [])
        XCTAssertEqual(m.state, .checking, "60 с с возврата сети ещё не прошли — проверяем")
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(671)), [.gone(lastHeard: at(0))])
    }

    func testWakeChecksFirstAndSleepIsNotSilence() {
        var m = PCStatusMachine(now: t0)
        _ = m.update(PCProbe(sunshine: true), now: at(0))
        m.wake(now: at(8 * 3600))
        XCTAssertEqual(m.state, .checking, "после сна — сначала проверка")
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(8 * 3600 + 5)), [], "8 ч сна — не тишина ПК")
        XCTAssertEqual(m.state, .checking)
        XCTAssertEqual(m.update(PCProbe(sunshine: true), now: at(8 * 3600 + 15)), [], "ПК на месте — без окон")
        XCTAssertEqual(m.state, .online)
        // Проснулись, а ПК нет: окно через 60 с после пробуждения.
        m.wake(now: at(20 * 3600))
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(20 * 3600 + 30)), [])
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(20 * 3600 + 61)), [.gone(lastHeard: at(8 * 3600 + 15))])
    }

    func testDurationTexts() {
        XCTAssertEqual(pcDuration(30), "меньше минуты")
        XCTAssertEqual(pcDuration(5 * 60 + 10), "5 мин")
        XCTAssertEqual(pcDuration(3 * 3600 + 12 * 60), "3 ч 12 мин")
        XCTAssertEqual(pcDuration(2 * 86_400 + 4 * 3600 + 59), "2 дн 4 ч")
        XCTAssertEqual(pcDuration(-5), "меньше минуты")
    }

    // MARK: - Настройки Moonlight

    /// Словарь вместо CFPreferences; записывает, какие ключи читали.
    private final class FakePrefs: @unchecked Sendable {
        var values: [String: Any]
        var read: [String] = []
        init(_ values: [String: Any]) { self.values = values }
        var reader: MoonlightPrefs.Reader { { [self] key in read.append(key); return values[key] } }
    }

    func testMoonlightHostsPreferTailscaleAndReadOnlyAllowedKeys() {
        let prefs = FakePrefs([
            "hosts.size": NSNumber(value: 2),
            "hosts.1.localaddress": "192.168.1.20", "hosts.1.customname": "Ноутбук",
            "hosts.2.manualaddress": "100.110.229.14:47989", "hosts.2.customname": " Рабочий ПК ",
            "hosts.2.certificate": "SECRET", "hosts.2.key": "SECRET", "hosts.2.srvcert": "SECRET",
            "width": NSNumber(value: 2560), "height": NSNumber(value: 1664), "fps": NSNumber(value: 60), "bitrate": NSNumber(value: 25_000),
        ])
        XCTAssertEqual(MoonlightPrefs.hosts(read: prefs.reader).map(\.address), ["192.168.1.20", "100.110.229.14"])
        XCTAssertEqual(MoonlightPrefs.defaultHost(read: prefs.reader), MoonlightPrefs.Host(address: "100.110.229.14", name: "Рабочий ПК"))
        XCTAssertEqual(MoonlightPreset.work(read: prefs.reader).summary, "2560×1664 · 60 к/с · 25 Мбит/с")
        let allowed = MoonlightPrefs.hostKeys + MoonlightPrefs.streamKeys
        for key in prefs.read {
            XCTAssertFalse(key.hasSuffix("certificate") || key.hasSuffix(".key") || key.hasSuffix("srvcert"), "ключи пары не читаются: \(key)")
            let last = String(key.split(separator: ".").last ?? "")
            XCTAssertTrue(key == "hosts.size" || allowed.contains(last), "лишний ключ \(key)")
        }
        // Нет хостов — нет адреса; нет ключей стрима — «Работа» по умолчанию.
        XCTAssertNil(MoonlightPrefs.defaultHost(read: FakePrefs([:]).reader))
        XCTAssertEqual(MoonlightPreset.work(read: FakePrefs([:]).reader).summary, "2560×1664 · 60 к/с · 25 Мбит/с")
        XCTAssertEqual(MoonlightPrefs.stripPort("[fd7a:115c:a1e0::1]:47989"), "fd7a:115c:a1e0::1")
        XCTAssertTrue(MoonlightPrefs.isTailscale("fd7a:115c:a1e0::1"))
        XCTAssertFalse(MoonlightPrefs.isTailscale("100.128.0.1"))
    }

    // MARK: - «Подключить»

    func testConnectCommandArgumentsAndQuoting() throws {
        let work = MoonlightPreset(id: "work", name: "Работа", width: 2560, height: 1664, fps: 60, bitrate: 25_000)
        XCTAssertEqual(MoonlightCommand.openArguments(host: " 100.110.229.14 ", preset: work),
                       ["-a", "Moonlight", "--args", "stream", "100.110.229.14", "Desktop",
                        "--resolution", "2560x1664", "--fps", "60", "--bitrate", "25000"])
        var windowed = work
        windowed.displayMode = .borderless
        XCTAssertEqual(MoonlightCommand.openArguments(host: "desktop-pc", preset: windowed)?.suffix(2), ["--display-mode", "borderless"])
        // Хост не может сойти за флаг или вставить своё.
        for bad in ["", "-h", "--quit", "pc; rm -rf ~", "pc name", "pc\nx", "пк"] {
            XCTAssertNil(MoonlightCommand.openArguments(host: bad, preset: work), bad)
        }
        var broken = work
        broken.fps = 0
        XCTAssertNil(MoonlightCommand.openArguments(host: "pc", preset: broken))
        let line = MoonlightCommand.shellLine(try XCTUnwrap(MoonlightCommand.openArguments(host: "100.110.229.14", preset: work)))
        XCTAssertEqual(line, "open -a Moonlight --args stream 100.110.229.14 Desktop --resolution 2560x1664 --fps 60 --bitrate 25000")
        XCTAssertEqual(MoonlightCommand.quote("Рабочий стол"), "'Рабочий стол'")
        XCTAssertEqual(MoonlightCommand.quote("it's"), "'it'\\''s'")
        XCTAssertEqual(MoonlightPreset.weak.summary, "1920×1080 · 30 к/с · 8 Мбит/с")
        XCTAssertEqual(MoonlightPreset(id: "x", name: "x", width: 1920, height: 1080, fps: 60, bitrate: 12_500).summary,
                       "1920×1080 · 60 к/с · 12,5 Мбит/с")
    }

    // MARK: - Tailscale и сеть Mac

    func testTailscalePeerOnlineByAddressOrName() {
        let json = Data("""
        {"Self":{"HostName":"macbook","TailscaleIPs":["100.64.0.1"],"Online":true},
         "Peer":{"nodekey:a":{"HostName":"DESKTOP-PC","DNSName":"desktop-pc.tail1234.ts.net.","TailscaleIPs":["100.110.229.14","fd7a:115c:a1e0::5"],"Online":false},
                 "nodekey:b":{"HostName":"phone","DNSName":"phone.tail1234.ts.net.","TailscaleIPs":["100.90.1.2"],"Online":true}}}
        """.utf8)
        XCTAssertEqual(TailscaleStatus.peerOnline(json: json, address: "100.110.229.14"), false)
        XCTAssertEqual(TailscaleStatus.peerOnline(json: json, address: "FD7A:115C:A1E0::5"), false)
        XCTAssertEqual(TailscaleStatus.peerOnline(json: json, address: "desktop-pc"), false)
        XCTAssertEqual(TailscaleStatus.peerOnline(json: json, address: "desktop-pc.tail1234.ts.net"), false)
        XCTAssertEqual(TailscaleStatus.peerOnline(json: json, address: "100.90.1.2"), true)
        XCTAssertNil(TailscaleStatus.peerOnline(json: json, address: "100.64.0.1"), "сам Mac — не пир")
        XCTAssertNil(TailscaleStatus.peerOnline(json: json, address: "192.168.1.20"))
        XCTAssertNil(TailscaleStatus.peerOnline(json: Data("не json".utf8), address: "100.110.229.14"))
        XCTAssertNil(TailscaleStatus.peerOnline(json: Data("{}".utf8), address: "100.110.229.14"))
    }

    func testMacNetworkNeedsRealInterfaceNotOnlyTunnel() {
        XCTAssertTrue(MacNetworkMonitor.hasRealNetwork(status: .satisfied, interfaces: [.wifi, .other]))
        XCTAssertTrue(MacNetworkMonitor.hasRealNetwork(status: .satisfied, interfaces: [.wiredEthernet]))
        XCTAssertFalse(MacNetworkMonitor.hasRealNetwork(status: .satisfied, interfaces: [.other]), "только туннель Tailscale")
        XCTAssertFalse(MacNetworkMonitor.hasRealNetwork(status: .unsatisfied, interfaces: [.wifi]))
    }

    // MARK: - Монитор с поддельными проверками

    private final class FakeProbe: PCPortProbing, @unchecked Sendable {
        var answer: Int?
        var hosts: [String] = []
        func probe(host: String, port: UInt16, timeout: TimeInterval) async -> Int? {
            hosts.append("\(host):\(port)")
            return answer
        }
    }

    private final class FakeTailscale: TailscaleReading, @unchecked Sendable {
        var online: Bool?
        var asked = 0
        func peerOnline(address: String) async -> Bool? { asked += 1; return online }
    }

    private final class Clock: @unchecked Sendable { var now: Date; init(_ d: Date) { now = d } }

    private func defaults() -> UserDefaults {
        let name = "pc-status-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    @MainActor
    func testMonitorTargetOrderEventsAndPresets() async {
        let prefs = FakePrefs(["hosts.size": NSNumber(value: 1), "hosts.1.manualaddress": "100.110.229.14", "hosts.1.customname": "Рабочий ПК"])
        let probe = FakeProbe(), tailscale = FakeTailscale(), clock = Clock(t0), d = defaults()
        let monitor = PCStatusMonitor(probe: probe, tailscale: tailscale, network: nil, moonlight: prefs.reader, defaults: d, now: { clock.now })
        var events: [PCEvent] = []
        monitor.onEvent = { e, _ in events.append(e) }

        XCTAssertEqual(monitor.target, PCTarget(host: "100.110.229.14", name: "Рабочий ПК", source: .moonlight))
        probe.answer = 18
        await monitor.check()
        XCTAssertEqual(monitor.state, .online)
        XCTAssertEqual(probe.hosts, ["100.110.229.14:47989"])
        XCTAssertEqual(tailscale.asked, 0, "порт ответил — Tailscale не спрашиваем")
        XCTAssertEqual(monitor.pingMs, 18)
        XCTAssertEqual(monitor.pillText, "В сети")

        // MU Link: имя после «Переименовать», пинг и ДБЖ.
        monitor.noteLink(PCLinkSnapshot(online: true, pingMs: 12, uptime: 3 * 3600 + 720, power: "от сети", host: "100.110.229.14", name: "Офис"))
        await monitor.check()
        XCTAssertEqual(monitor.target?.name, "Офис")
        XCTAssertEqual(monitor.detail, "пинг 12 мс · работает 3 ч 12 мин · ДБЖ: от сети")

        // ПК пропал: порт и Tailscale молчат, MU Link отвалился.
        monitor.noteLink(PCLinkSnapshot(online: false, host: "100.110.229.14", name: "Офис"))
        probe.answer = nil
        tailscale.online = false
        clock.now = at(70)
        await monitor.check()
        XCTAssertEqual(monitor.state, .gone)
        XCTAssertEqual(events, [.gone(lastHeard: t0)])
        XCTAssertGreaterThan(tailscale.asked, 0)
        XCTAssertNil(monitor.pingMs)

        // Вручную заданный адрес важнее Moonlight; смена адреса — проверка заново.
        d.set("10.0.0.5", forKey: PCStatusPrefs.address)
        monitor.settingsChanged()
        XCTAssertEqual(monitor.target, PCTarget(host: "10.0.0.5", name: "Офис", source: .manual))
        XCTAssertEqual(monitor.state, .checking)

        // Пресеты: «Работа», «Слабый интернет», «Свой»; выбор сохраняется.
        XCTAssertEqual(monitor.presets.map(\.id), ["work", "weak", "custom"])
        monitor.select(.weak)
        XCTAssertEqual(monitor.selectedPreset, .weak)
        XCTAssertEqual(monitor.connectArguments()?.contains("8000"), true)
        PCStatusPrefs.saveCustom(MoonlightPreset(id: "x", name: "", width: 3440, height: 1440, fps: 100, bitrate: 40_000, displayMode: .fullscreen), in: d)
        XCTAssertEqual(PCStatusPrefs.custom(in: d).name, "Свой")
        XCTAssertEqual(PCStatusPrefs.custom(in: d).id, "custom")
        XCTAssertEqual(PCStatusPrefs.custom(in: d).displayMode, .fullscreen)
    }

    @MainActor
    func testMonitorFallsBackToLinkHostAndNoAddress() async {
        let monitor = PCStatusMonitor(probe: FakeProbe(), tailscale: FakeTailscale(), network: nil, moonlight: FakePrefs([:]).reader, defaults: defaults())
        XCTAssertNil(monitor.target)
        XCTAssertEqual(monitor.state, .noAddress)
        await monitor.check()
        XCTAssertEqual(monitor.state, .noAddress)
        XCTAssertNil(monitor.connectArguments())
        monitor.noteLink(PCLinkSnapshot(online: true, host: "100.110.229.14", name: nil))
        XCTAssertEqual(monitor.target, PCTarget(host: "100.110.229.14", name: "ПК", source: .link))
    }

    @MainActor
    func testSelfTestLogsCommandWithoutRunning() async {
        let prefs = FakePrefs(["hosts.size": NSNumber(value: 1), "hosts.1.manualaddress": "100.110.229.14"])
        let probe = FakeProbe(), tailscale = FakeTailscale()
        probe.answer = 21
        tailscale.online = true
        let monitor = PCStatusMonitor(probe: probe, tailscale: tailscale, network: nil, moonlight: prefs.reader, defaults: defaults())
        var logged: [String] = []
        let report = await PCStatusSelfTest.run(monitor: monitor, probe: probe, tailscale: tailscale, macOnline: true) { logged.append($0) }
        XCTAssertEqual(report.lines, [
            "ПК «ПК», адрес 100.110.229.14 (из настроек Moonlight)",
            "сеть Mac: есть",
            "порт 47989: отвечает, 21 мс",
            "Tailscale: пир в сети",
            "«Подключить» (Работа): open -a Moonlight --args stream 100.110.229.14 Desktop --resolution 2560x1664 --fps 60 --bitrate 25000 — не запускаю",
        ])
        XCTAssertEqual(logged.count, report.lines.count)
        let empty = PCStatusMonitor(probe: probe, tailscale: tailscale, network: nil, moonlight: FakePrefs([:]).reader, defaults: defaults())
        let none = await PCStatusSelfTest.run(monitor: empty, probe: probe, tailscale: tailscale, macOnline: true) { _ in }
        XCTAssertNil(none.command)
    }

    // MARK: - Окна и значок

    func testNoticeTextsAndIconRules() {
        let gone = PCNotice.text(.gone(lastHeard: Date()), name: "Рабочий ПК", tailscaleKnown: true)
        XCTAssertEqual(gone.title, "Рабочий ПК пропал — похоже, нет света")
        XCTAssertTrue(gone.detail?.hasPrefix("Молчат и ПК, и его Tailscale с ") == true)
        XCTAssertFalse(gone.offersConnect)
        XCTAssertTrue(PCNotice.text(.gone(lastHeard: Date()), name: "ПК", tailscaleKnown: false).detail?.hasPrefix("ПК не отвечает с ") == true)
        let back = PCNotice.text(.back(away: 3 * 3600 + 23 * 60), name: "Рабочий ПК", tailscaleKnown: true)
        XCTAssertEqual(back.title, "Рабочий ПК снова в сети")
        XCTAssertEqual(back.detail, "Не было 3 ч 23 мин")
        XCTAssertTrue(back.offersConnect)
        XCTAssertNil(PCNotice.text(.back(away: nil), name: "ПК", tailscaleKnown: true).detail)
        XCTAssertEqual(PCNotice.text(.sunshineDown, name: "ПК", tailscaleKnown: true).title, "Sunshine на ПК не отвечает")

        XCTAssertFalse(PCStatusItem.shouldShow(iconOn: true, state: .noAddress), "нет ПК — нет значка")
        XCTAssertFalse(PCStatusItem.shouldShow(iconOn: false, state: .online))
        XCTAssertTrue(PCStatusItem.shouldShow(iconOn: true, state: .gone))
        XCTAssertEqual(PCStatusItem.dotColor(.online), .systemGreen)
        XCTAssertEqual(PCStatusItem.dotColor(.sunshineDown), .systemYellow)
        XCTAssertEqual(PCStatusItem.dotColor(.gone), .systemGray)
        XCTAssertTrue(PCState.online.canConnect)
        XCTAssertFalse(PCState.gone.canConnect)
    }
}
