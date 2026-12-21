import Network
import XCTest
@testable import MUPCStatus

/// MOON-3: переходы состояний, разбор настроек Moonlight и Tailscale, команда «Подключить» (только строка),
/// монитор с поддельными проверками. Ни сети, ни Moonlight, ни Tailscale тесты не трогают.
final class PCStatusTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    /// Проверки раз в 10 с, как в настоящем цикле, с `from` по `to` включительно; события — подряд.
    private func run(_ m: inout PCStatusMachine, _ probe: PCProbe, from: TimeInterval, to: TimeInterval) -> [PCEvent] {
        var events: [PCEvent] = []
        var t = from
        while t <= to { events += m.update(probe, now: at(t)); t += 10 }
        return events
    }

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

    func testSunshineDownWithLinkAnnouncedAfterThirtySeconds() {
        var m = PCStatusMachine(now: t0)
        _ = m.update(PCProbe(sunshine: true, link: true), now: at(0))
        XCTAssertEqual(m.update(PCProbe(sunshine: false, link: true), now: at(10)), [])
        XCTAssertEqual(m.state, .sunshineDown, "жёлтая точка — сразу")
        XCTAssertEqual(m.update(PCProbe(sunshine: false, link: true), now: at(30)), [])
        XCTAssertEqual(m.update(PCProbe(sunshine: false, link: true), now: at(40)), [.sunshineDown], "MU Link надёжен — окно через 30 с")
        XCTAssertEqual(m.update(PCProbe(sunshine: false, link: true), now: at(50)), [], "одно окно")
        // Sunshine поднялся — снова в сети, без окна «вернулся» (ПК не пропадал).
        XCTAssertEqual(m.update(PCProbe(sunshine: true, link: true), now: at(60)), [])
        XCTAssertEqual(m.state, .online)
    }

    /// Свет пропал: Sunshine остановился, а `Online` пира в Tailscale ещё 90 с «в сети». Первое окно — «пропал».
    func testPowerLossWithLaggingTailscaleShowsGoneFirst() {
        var m = PCStatusMachine(now: t0)
        _ = m.update(PCProbe(sunshine: true), now: at(0))
        var events: [PCEvent] = []
        var t: TimeInterval = 10
        while t <= 90 { events += m.update(PCProbe(sunshine: false, tailscale: true), now: at(t)); t += 10 }
        XCTAssertEqual(m.state, .sunshineDown)
        while t <= 200 { events += m.update(PCProbe(sunshine: false, tailscale: false), now: at(t)); t += 10 }
        XCTAssertEqual(events, [.gone(lastHeard: at(90))], "без «Sunshine не отвечает» перед «пропал»")
        // Только Tailscale: окно «Sunshine» — через 150 с.
        var n = PCStatusMachine(now: t0)
        var out: [PCEvent] = []
        for k in 0...16 { out += n.update(PCProbe(sunshine: false, tailscale: true), now: at(Double(k) * 10)) }
        XCTAssertEqual(out, [.sunshineDown])
        XCTAssertEqual(PCStatusMachine.sunshineGraceTailscaleOnly, 150)
    }

    func testCheckAfterLongGapWithoutWakeIsSleepNotSilence() {
        var m = PCStatusMachine(now: t0)
        _ = m.update(PCProbe(sunshine: true), now: at(0))
        _ = m.update(PCProbe(sunshine: true), now: at(10))
        // Проверка через 8 ч без wake() (тёмное пробуждение, проверка раньше didWake) — событий нет.
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(8 * 3600)), [])
        XCTAssertEqual(m.state, .checking)
        m.wake(now: at(8 * 3600 + 2))
        XCTAssertEqual(m.update(PCProbe(sunshine: true), now: at(8 * 3600 + 5)), [], "и «снова в сети» тоже нет")
        XCTAssertEqual(m.state, .online)
        // ПК действительно выключили во время сна — «пропал» через 60 с после пробуждения.
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(9 * 3600)), [])
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(9 * 3600 + 10)), [])
        var t = 9.0 * 3600 + 20, events: [PCEvent] = []
        while t <= 9 * 3600 + 80 { events += m.update(PCProbe(sunshine: false, tailscale: false), now: at(t)); t += 10 }
        XCTAssertEqual(events, [.gone(lastHeard: at(8 * 3600 + 5))])
    }

    func testTailscaleOffOrNoInternetOnMacIsNotGone() {
        var m = PCStatusMachine(now: t0)
        _ = m.update(PCProbe(sunshine: true), now: at(0))
        var events: [PCEvent] = []
        for k in 1...20 { events += m.update(PCProbe(sunshine: false, macTailscaleOff: true), now: at(Double(k) * 10)) }
        XCTAssertEqual(events, [])
        XCTAssertEqual(m.state, .tailscaleOff)
        XCTAssertEqual(m.update(PCProbe(sunshine: true), now: at(210)), [], "включили Tailscale — в сети, без «вернулся»")
        XCTAssertEqual(m.state, .online)
    }

    func testPCOffAtLaunchIsSilentAndBackHasNoDuration() {
        var m = PCStatusMachine(now: t0)
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(10)), [])
        XCTAssertEqual(m.state, .checking)
        XCTAssertEqual(run(&m, PCProbe(sunshine: false, tailscale: false), from: 20, to: 490), [], "с запуска не видели — без окна")
        XCTAssertEqual(m.state, .gone)
        XCTAssertEqual(m.update(PCProbe(sunshine: true), now: at(500)), [.back(away: nil)], "сколько не было — неизвестно")
    }

    func testNoInternetOnMacIsNotGone() {
        var m = PCStatusMachine(now: t0)
        _ = m.update(PCProbe(sunshine: true), now: at(0))
        XCTAssertEqual(run(&m, PCProbe(macOnline: false, sunshine: false), from: 10, to: 600), [], "10 мин без сети — не «пропал»")
        XCTAssertEqual(m.state, .macOffline)
        // Сеть вернулась, ПК ещё не ответил — сначала проверка, отсчёт 60 с заново.
        XCTAssertEqual(run(&m, PCProbe(sunshine: false, tailscale: false), from: 610, to: 660), [])
        XCTAssertEqual(m.state, .checking, "60 с с возврата сети ещё не прошли — проверяем")
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(680)), [.gone(lastHeard: at(0))])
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
        XCTAssertEqual(run(&m, PCProbe(sunshine: false, tailscale: false), from: 20 * 3600 + 10, to: 20 * 3600 + 60), [])
        XCTAssertEqual(m.update(PCProbe(sunshine: false, tailscale: false), now: at(20 * 3600 + 70)), [.gone(lastHeard: at(8 * 3600 + 15))])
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

    /// pc-row-fix1: адреса одного хоста Moonlight — один ПК (имя Tailscale и IP); сравнение нормализованное; только
    /// разрешённые ключи.
    func testMoonlightAliasesAndNormalizedHosts() {
        let prefs = FakePrefs([
            "hosts.size": NSNumber(value: 2),
            "hosts.1.manualaddress": "ptah.tail1234.ts.net", "hosts.1.localaddress": "100.64.0.7:47989", "hosts.1.certificate": "SECRET",
            "hosts.2.localaddress": "192.168.1.20",
        ])
        XCTAssertEqual(MoonlightPrefs.aliases(of: "PTAH.tail1234.ts.net.", read: prefs.reader), ["PTAH.tail1234.ts.net.", "100.64.0.7"])
        XCTAssertEqual(MoonlightPrefs.aliases(of: "100.64.0.7", read: prefs.reader), ["100.64.0.7", "ptah.tail1234.ts.net"])
        XCTAssertEqual(MoonlightPrefs.aliases(of: "10.0.0.1", read: prefs.reader), ["10.0.0.1"], "Moonlight не знает — только сам адрес")
        XCTAssertTrue(MoonlightPrefs.knows("192.168.1.20", read: prefs.reader))
        XCTAssertTrue(MoonlightPrefs.knows("100.64.0.7", read: prefs.reader))
        XCTAssertFalse(MoonlightPrefs.knows("100.64.0.8", read: prefs.reader))
        for key in prefs.read {
            let last = String(key.split(separator: ".").last ?? "")
            XCTAssertTrue(key == "hosts.size" || MoonlightPrefs.hostKeys.contains(last), "лишний ключ \(key)")
        }

        XCTAssertTrue(PCTarget.sameHost("Ptah.Tail1234.ts.net.", "ptah.tail1234.ts.net"))
        XCTAssertTrue(PCTarget.sameHost("100.64.0.7:47989", "100.64.0.7"))
        XCTAssertTrue(PCTarget.sameHost("[fd7a:115c:a1e0::7]:3389", "FD7A:115C:A1E0::7"))
        XCTAssertFalse(PCTarget.sameHost("100.64.0.7", "100.64.0.70"))
        XCTAssertFalse(PCTarget.matches(nil, any: ["100.64.0.7"]))
        XCTAssertFalse(PCTarget.matches("  ", any: [""]), "пустой адрес ни с чем не совпадает")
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
        let auto = MoonlightPreset(id: "a", name: "a", width: 2560, height: 1664, fps: 60, bitrate: MoonlightPreset.autoBitrate)
        XCTAssertEqual(auto.summary, "2560×1664 · 60 к/с · авто")
        XCTAssertTrue(auto.isValid)
        XCTAssertEqual(MoonlightCommand.openArguments(host: "pc", preset: auto)?.contains("--bitrate"), false, "«авто» — Moonlight считает сам")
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

    func testTailscaleReportBackendAndSelf() {
        let running = Data("""
        {"BackendState":"Running","Self":{"Online":true,"TailscaleIPs":["100.64.0.1"]},
         "Peer":{"a":{"HostName":"pc","TailscaleIPs":["100.110.229.14"],"Online":true}}}
        """.utf8)
        XCTAssertEqual(TailscaleStatus.report(json: running, address: "100.110.229.14"),
                       TailscaleStatus.Report(running: true, selfOnline: true, peerOnline: true))
        let stopped = Data(#"{"BackendState":"Stopped","Self":{"Online":false},"Peer":null}"#.utf8)
        XCTAssertEqual(TailscaleStatus.report(json: stopped, address: "100.110.229.14"),
                       TailscaleStatus.Report(running: false, selfOnline: false, peerOnline: nil))
        let noInternet = Data(#"{"BackendState":"Running","Self":{"Online":false},"Peer":{"a":{"TailscaleIPs":["100.110.229.14"],"Online":false}}}"#.utf8)
        XCTAssertEqual(TailscaleStatus.report(json: noInternet, address: "100.110.229.14")?.selfOnline, false)
        XCTAssertEqual(TailscaleStatus.report(json: Data(#"{"BackendState":"NeedsLogin"}"#.utf8), address: "x")?.running, false)
        XCTAssertNil(TailscaleStatus.report(json: Data("{}".utf8), address: "x"))
        XCTAssertNil(TailscaleStatus.report(json: Data("не json".utf8), address: "x"))
        XCTAssertTrue(TailscaleStatus.isLocalAddress("192.168.1.20"))
        XCTAssertTrue(TailscaleStatus.isLocalAddress("10.0.0.5"))
        XCTAssertTrue(TailscaleStatus.isLocalAddress("desktop.local"))
        XCTAssertFalse(TailscaleStatus.isLocalAddress("100.110.229.14"))
        XCTAssertFalse(TailscaleStatus.isLocalAddress("fd7a:115c:a1e0::5"))
        XCTAssertFalse(TailscaleStatus.isLocalAddress("desktop-pc"), "имя MagicDNS — через Tailscale")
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
        var running = true
        var selfOnline: Bool? = true
        var asked = 0
        func status(address: String) async -> TailscaleStatus.Report? {
            asked += 1
            return TailscaleStatus.Report(running: running, selfOnline: selfOnline, peerOnline: online)
        }
    }

    private final class Clock: @unchecked Sendable { var now: Date; init(_ d: Date) { now = d } }

    private func defaults() -> UserDefaults {
        let name = "pc-status-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    /// Ревью #243: после пробуждения Mac «В сети меньше минуты» рядом с «работает 3 ч 12 мин» читалось как противоречие.
    @MainActor
    func testOnlineDurationOnlyWhenComingOnlineWasSeen() async {
        let prefs = FakePrefs(["hosts.size": NSNumber(value: 1), "hosts.1.manualaddress": "100.110.229.14"])
        let probe = FakeProbe(), tailscale = FakeTailscale(), clock = Clock(t0)
        let monitor = PCStatusMonitor(probe: probe, tailscale: tailscale, network: nil, moonlight: prefs.reader, defaults: defaults(),
                                      now: { clock.now })
        probe.answer = 18
        monitor.noteLink(PCLinkSnapshot(online: true, pingMs: 12, uptime: 3 * 3600 + 720, host: "100.110.229.14"))
        await monitor.check()
        XCTAssertEqual(monitor.headline, "В сети", "после запуска начала не видели")

        clock.now = at(3600)
        monitor.wake()
        await monitor.check()
        XCTAssertEqual(monitor.state, .online)
        XCTAssertEqual(monitor.headline, "В сети", "после пробуждения")
        XCTAssertTrue(monitor.detail.contains("работает 3 ч 12 мин"), monitor.detail)

        // Пропал и вернулся на глазах — длительность настоящая.
        probe.answer = nil
        tailscale.online = false
        monitor.noteLink(PCLinkSnapshot(online: false, host: "100.110.229.14"))
        for t in stride(from: 3610.0, through: 3690, by: 10) { clock.now = at(t); await monitor.check() }
        XCTAssertEqual(monitor.state, .gone)
        probe.answer = 18
        clock.now = at(3700)
        await monitor.check()
        XCTAssertEqual(monitor.headline, "В сети меньше минуты")
        for t in stride(from: 3710.0, through: 3820, by: 10) { clock.now = at(t); await monitor.check() }
        XCTAssertEqual(monitor.headline, "В сети 2 мин")

        // «Sunshine не отвечает» → в сети — тоже виденный переход; следующее пробуждение его забывает.
        probe.answer = nil
        tailscale.online = true
        clock.now = at(3830)
        await monitor.check()
        XCTAssertEqual(monitor.state, .sunshineDown)
        probe.answer = 18
        clock.now = at(3840)
        await monitor.check()
        XCTAssertEqual(monitor.headline, "В сети меньше минуты")
        clock.now = at(9000)
        await monitor.check() // большой разрыв — Mac спал без `didWake`
        XCTAssertEqual(monitor.headline, "В сети")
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
        for t in stride(from: 10.0, through: 70, by: 10) { clock.now = at(t); await monitor.check() }
        XCTAssertEqual(monitor.state, .gone)
        XCTAssertEqual(events, [.gone(lastHeard: t0)])
        XCTAssertGreaterThan(tailscale.asked, 0)
        XCTAssertNil(monitor.pingMs)

        // Tailscale на Mac выключен — «Tailscale на Mac выключен», не «пропал»; Wi-Fi без интернета — «Нет интернета на Mac».
        tailscale.running = false
        await monitor.check()
        XCTAssertEqual(monitor.state, .tailscaleOff)
        XCTAssertEqual(monitor.lastProbe?.macTailscaleOff, true)
        tailscale.running = true
        tailscale.selfOnline = false
        clock.now = at(80)
        await monitor.check()
        XCTAssertEqual(monitor.state, .macOffline)
        XCTAssertEqual(events, [.gone(lastHeard: t0)], "новых окон нет")
        tailscale.selfOnline = true

        // Вручную заданный адрес важнее Moonlight; смена адреса — проверка заново.
        d.set("10.0.0.5", forKey: PCStatusPrefs.address)
        monitor.settingsChanged()
        // MU Link — о ПК 100.110.229.14, а проверяем 10.0.0.5: имя «Офис» и имя Moonlight того хоста не подмешиваются.
        XCTAssertEqual(monitor.target, PCTarget(host: "10.0.0.5", name: "ПК", source: .manual))
        XCTAssertEqual(monitor.state, .checking)
        // Домашний адрес: выключенный Tailscale на Mac его не касается.
        tailscale.running = false
        clock.now = at(85)
        await monitor.check()
        XCTAssertEqual(monitor.lastProbe?.macTailscaleOff, false)
        tailscale.running = true
        // Своё имя без MU Link; с MU Link — имя оттуда.
        d.set("Домашний", forKey: PCStatusPrefs.name)
        monitor.noteLink(PCLinkSnapshot())
        XCTAssertEqual(monitor.target?.name, "Домашний")
        monitor.noteLink(PCLinkSnapshot(host: "100.110.229.14", name: "Офис"))
        XCTAssertEqual(monitor.target?.name, "Домашний", "MU Link о другом адресе — имя не его")
        monitor.noteLink(PCLinkSnapshot(host: "10.0.0.5", name: "Дом"))
        XCTAssertEqual(monitor.target?.name, "Дом", "MU Link о том же адресе — имя оттуда")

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

    /// pc-row-fix2: у владельца адрес основного ПК — из Moonlight (ptah), а MU Link первого ПК — «PC» с другим адресом.
    /// Имя, пинг, аптайм и «на связи» — только от MU Link того же ПК (или его другого адреса в Moonlight).
    @MainActor
    func testLinkOfAnotherPCIsNotMixedIntoTarget() async {
        let prefs = FakePrefs(["hosts.size": NSNumber(value: 1), "hosts.1.manualaddress": "100.83.27.65",
                               "hosts.1.localaddress": "192.168.1.7", "hosts.1.customname": "ptah"])
        let probe = FakeProbe(), logs = LogBox()
        let monitor = PCStatusMonitor(probe: probe, tailscale: FakeTailscale(), network: nil, moonlight: prefs.reader, defaults: defaults(),
                                      log: { logs.lines.append($0) })
        probe.answer = 25
        monitor.noteLink(PCLinkSnapshot(online: true, pingMs: 9, uptime: 120, power: "от сети", host: "100.110.229.14", name: "PC"))
        await monitor.check()
        XCTAssertEqual(monitor.target, PCTarget(host: "100.83.27.65", name: "ptah", source: .moonlight))
        XCTAssertEqual(monitor.pingMs, 25, "пинг — порта ptah, а не MU Link «PC»")
        XCTAssertEqual(monitor.detail, "пинг 25 мс", "аптайм и ДБЖ «PC» не про ptah")
        XCTAssertEqual(monitor.lastProbe?.link, false, "«PC» на связи — не значит ptah на связи")
        XCTAssertFalse(monitor.linkMatches("100.83.27.65"))
        // pc-row-fix3 LOW-1: отброшенные сведения видны в журнале — один раз, без адресов.
        let ignored = logs.lines.filter { $0.contains("MU Link о другом адресе") }
        XCTAssertEqual(ignored.count, 1, "\(logs.lines)")
        XCTAssertFalse(logs.lines.contains { $0.contains("100.") || $0.contains("192.168") }, "адресов в журнале нет")

        // MU Link самого ptah — по другому его адресу в Moonlight (LAN) — его имя, пинг и аптайм.
        monitor.noteLink(PCLinkSnapshot(online: true, pingMs: 14, uptime: 600, host: "192.168.1.7", name: "ptah-office"))
        await monitor.check()
        XCTAssertEqual(monitor.target?.name, "ptah-office")
        XCTAssertEqual(monitor.pingMs, 14)
        XCTAssertEqual(monitor.detail, "пинг 14 мс · работает 10 мин")
        XCTAssertEqual(monitor.lastProbe?.link, true)
        XCTAssertEqual(logs.lines.filter { $0.contains("MU Link о том же ПК") }.count, 1)
    }

    private final class LogBox: @unchecked Sendable { var lines: [String] = [] }

    /// Тест 321925a: нажатие на чип пресета при ПК на связи сразу открывает стрим с ним; ПК не на связи — только выбор.
    @MainActor
    func testPresetChipLaunchesOnlyWhenPCIsReachable() async {
        let prefs = FakePrefs(["hosts.size": NSNumber(value: 1), "hosts.1.manualaddress": "100.110.229.14"])
        let probe = FakeProbe(), tailscale = FakeTailscale(), clock = Clock(t0)
        let monitor = PCStatusMonitor(probe: probe, tailscale: tailscale, network: nil, moonlight: prefs.reader, defaults: defaults(), now: { clock.now })
        var launched: [MoonlightPreset] = []
        probe.answer = 18
        await monitor.check()
        XCTAssertTrue(monitor.state.canConnect)
        let weak = monitor.presets.first { $0.id == MoonlightPreset.weakID }!
        PCPresetChips.tap(weak, monitor: monitor) { launched.append($0) }
        XCTAssertEqual(monitor.selectedPreset.id, weak.id)
        XCTAssertEqual(launched, [weak], "ПК на связи — чип сразу открывает стрим с этим пресетом")

        // ПК пропал: чип только выбирает.
        probe.answer = nil
        tailscale.online = false
        // Проверки каждые 10 с: большой разрыв машина считает сном Mac.
        for t in stride(from: 10.0, through: 70, by: 10) { clock.now = t0.addingTimeInterval(t); await monitor.check() }
        XCTAssertEqual(monitor.state, .gone)
        XCTAssertFalse(monitor.state.canConnect)
        let work = monitor.presets.first { $0.id == MoonlightPreset.workID }!
        PCPresetChips.tap(work, monitor: monitor) { launched.append($0) }
        XCTAssertEqual(monitor.selectedPreset.id, work.id)
        XCTAssertEqual(launched, [weak], "ПК не на связи — без запуска")

        // Адреса нет — тоже только выбор.
        let empty = PCStatusMonitor(probe: probe, tailscale: tailscale, network: nil, moonlight: FakePrefs([:]).reader, defaults: defaults())
        PCPresetChips.tap(weak, monitor: empty) { launched.append($0) }
        XCTAssertEqual(empty.selectedPreset.id, weak.id)
        XCTAssertEqual(launched.count, 1)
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
            "Tailscale: работает, Mac в сети, пир ПК в сети",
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
