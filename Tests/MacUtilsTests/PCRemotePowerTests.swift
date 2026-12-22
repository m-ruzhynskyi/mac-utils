import XCTest
import SwiftUI
@testable import MacUtils
import MULink
import MUPCPower
import MUPCRemote
import MUPCStatus

/// «Питание ПК» в приложении (MU Link §6.8): команда только к ПК с "power-ctl", ответ ПК → строка; обрыв после команды —
/// без тревог Moonlight и ДБЖ, но только об этом ПК и только недолго; «выключен с этого Mac» переживает перезапуск. ПК — двойник на 127.0.0.1, настоящий ПК не трогаем.
@MainActor
final class PCRemotePowerTests: XCTestCase {
    private var toasts: [String] = []
    private var suite: UserDefaults!
    private let id = "test-pc"
    private let other = "test-pc-2"

    override func setUp() async throws {
        try await super.setUp()
        suite = UserDefaults(suiteName: "PCRemotePowerTests-\(UUID().uuidString)")
        PCRemotePower.defaults = suite
        PCRemotePower.forget(id); PCRemotePower.forget(other)
        PCRemotePower.refresh = {}
        PCRemotePower.name = { _ in "Мини-ПК" }
        toasts = []
        PCRemotePower.toast = { [weak self] title, _, _, _, _ in self?.toasts.append(title) }
    }

    override func tearDown() async throws {
        PCRemotePower.forget(id); PCRemotePower.forget(other)
        PCRemotePower.defaults = .standard
        try await super.tearDown()
    }

    private func onlineClient(caps: [String]) async throws -> (LinkTwinServer, LinkClient) {
        let core = LinkPCCore(key: LinkKey(), name: "Мини-ПК", version: "1.5.0")
        core.caps = caps
        let twin = LinkTwinServer(core: core)
        try twin.start()
        addTeardownBlock { twin.stop() }
        let client = LinkClient(signer: LinkKey(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Тестовый Mac",
                                port: twin.port, retryDelays: [0.1, 0.2], pingInterval: 0.2, silenceTimeout: 1, handshakeTimeout: 2,
                                commandTimeout: 0.3, pairingNetwork: nil, log: { _ in })
        addTeardownBlock { client.stop() }
        client.start()
        let paired = await client.pair(host: "127.0.0.1", code: core.openPairing(code: "123456"))
        XCTAssertEqual(paired, .paired(pcName: "Мини-ПК"))
        try await until("на связи") { PCRemotePower.support(client) != nil }
        return (twin, client)
    }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(3)
        while Date() < end, !condition() { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(condition(), what)
    }

    func testSupportNeedsPowerCtl() async throws {
        let (_, old) = try await onlineClient(caps: LinkPCCore.defaultCaps + ["shutdown"])
        XCTAssertEqual(PCRemotePower.support(old), .needsUpdate, "\"shutdown\" ранних бет — не \"power-ctl\"")
        XCTAssertTrue(PCRemotePower.canLock(old))
        let (_, new) = try await onlineClient(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.powerCtl])
        XCTAssertEqual(PCRemotePower.support(new), .supported)
        let offline = LinkClient(signer: LinkKey(), storage: MemoryLinkPairStorage(), appVersion: "1", macName: "Mac", log: { _ in })
        XCTAssertNil(PCRemotePower.support(offline), "не на связи — кнопки ⏻ нет")
        XCTAssertFalse(PCRemotePower.canLock(offline))
    }

    func testShutdownAcceptedThenOffQuietAndPersistent() async throws {
        let (twin, client) = try await onlineClient(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.powerCtl])
        PCRemotePower.link(id, online: true)
        PCRemotePower.send(id, .shutdown, force: false, client: client)
        XCTAssertEqual(PCRemotePower.state(id)?.phase, .sending)
        try await until("ПК принял") { PCRemotePower.state(id)?.phase == .accepted }
        XCTAssertEqual(twin.core.powerCommands, [.shutdown(force: false)])
        XCTAssertTrue(PCRemotePower.quiet(id), "«пропал — похоже, нет света» об этом ПК молчит")
        XCTAssertFalse(PCRemotePower.quiet(other), "о другом ПК — нет")
        PCRemotePower.link(id, online: false)
        XCTAssertEqual(PCRemotePower.state(id)?.phase, .off)
        XCTAssertNotNil(suite.data(forKey: PCRemotePower.key + id), "«выключен с этого Mac» — в настройках")
        XCTAssertTrue(toasts.isEmpty)
        PCRemotePower.link(id, online: true)
        XCTAssertNil(PCRemotePower.state(id), "ПК вернулся — строка обычная")
        XCTAssertNil(suite.data(forKey: PCRemotePower.key + id))
    }

    func testRestartBackToast() async throws {
        let (_, client) = try await onlineClient(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.powerCtl])
        PCRemotePower.link(id, online: true)
        PCRemotePower.send(id, .restart, force: false, client: client)
        try await until("ПК принял") { PCRemotePower.state(id)?.phase == .accepted }
        PCRemotePower.link(id, online: false)
        XCTAssertEqual(PCRemotePower.state(id)?.phase, .goingDown)
        XCTAssertNil(suite.data(forKey: PCRemotePower.key + id), "перезагрузка не переживает перезапуск Mac Utils")
        PCRemotePower.link(id, online: true)
        guard case .back? = PCRemotePower.state(id)?.phase else { return XCTFail("ожидалось «перезагружен»") }
        XCTAssertEqual(toasts, ["«Мини-ПК» снова в сети"])
    }

    func testRefusalsShowInRowAndDoNotSilenceAlarms() async throws {
        let (twin, client) = try await onlineClient(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.powerCtl])
        twin.core.powerError = "disabled"
        PCRemotePower.send(id, .restart, force: false, client: client)
        try await until("отказ") { PCRemotePower.state(id)?.phase == .failed(.disabled) }
        XCTAssertFalse(PCRemotePower.quiet(id))
        XCTAssertFalse(PCRemotePower.silences(.gone(lastHeard: Date()), id: id), "отказ — «пропал» как обычно")
        twin.core.powerError = "win-5"
        PCRemotePower.send(id, .shutdown, force: false, client: client)
        try await until("код Windows") { PCRemotePower.state(id)?.phase == .failed(.windows(code: 5)) }
    }

    func testOldStationGetsNoCommand() async throws {
        let (twin, client) = try await onlineClient(caps: LinkPCCore.defaultCaps)
        PCRemotePower.send(id, .shutdown, force: false, client: client)
        XCTAssertEqual(PCRemotePower.state(id)?.phase, .failed(.unsupported), "старая MU Station — команда не уходит")
        XCTAssertTrue(twin.core.powerCommands.isEmpty)
    }

    func testPersistedOffLoadsAfterRestart() throws {
        let s = PCPowerState(action: .shutdown, force: false, phase: .off, sentAt: Date(), changedAt: Date())
        suite.set(try JSONEncoder().encode(s), forKey: PCRemotePower.key + id)
        PCRemotePower.load([id])
        XCTAssertEqual(PCRemotePower.state(id), s)
        XCTAssertTrue(PCRemotePower.quiet(id), "только что выключили и перезапустили Mac Utils — ещё молчим")
        XCTAssertFalse(PCRemotePower.quiet(id, now: Date().addingTimeInterval(PCPowerTracker.quietAfterDrop)), "но недолго")
    }

    func testPersistedOffOlderThanKeptIsDropped() throws {
        let long = Date().addingTimeInterval(-PCPowerTracker.keptShown - 60)
        let s = PCPowerState(action: .shutdown, force: false, phase: .off, sentAt: long, changedAt: long)
        suite.set(try JSONEncoder().encode(s), forKey: PCRemotePower.key + id)
        PCRemotePower.load([id])
        XCTAssertNil(PCRemotePower.state(id))
        XCTAssertNil(suite.data(forKey: PCRemotePower.key + id))
    }

    /// Тосты Moonlight (`PCStatusCenter.show`): молчат только об этом ПК и только пока он пропадает по нашей команде.
    func testMoonlightAlarmsSilencedOnlyForThisPCAndComeBack() async throws {
        let (_, client) = try await onlineClient(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.powerCtl])
        let gone = PCEvent.gone(lastHeard: Date()), back = PCEvent.back(away: 80)
        XCTAssertFalse(PCRemotePower.silences(gone, id: id), "без команды — тревоги как обычно")
        PCRemotePower.link(id, online: true)
        PCRemotePower.send(id, .restart, force: false, client: client)
        try await until("ПК принял") { PCRemotePower.state(id)?.phase == .accepted }
        PCRemotePower.link(id, online: false)
        XCTAssertTrue(PCRemotePower.silences(gone, id: id), "перезагружается — «пропал — похоже, нет света» молчит")
        XCTAssertTrue(PCRemotePower.silences(.sunshineDown, id: id))
        XCTAssertFalse(PCRemotePower.silences(gone, id: other), "другой ПК — тревога")
        XCTAssertFalse(PCRemotePower.silences(gone, id: id, now: Date().addingTimeInterval(PCPowerTracker.restartWait)),
                       "не вернулся за 5 мин — тревога снова")
        PCRemotePower.link(id, online: true)
        XCTAssertFalse(PCRemotePower.silences(gone, id: id), "вернулся — «пропал» сразу как обычно")
        XCTAssertTrue(PCRemotePower.silences(back, id: id), "«вернулся» от Moonlight не дублирует наш тост")
        XCTAssertFalse(PCRemotePower.silences(back, id: id, now: Date().addingTimeInterval(PCPowerTracker.returnQuiet)))
        XCTAssertFalse(PCRemotePower.quiet(id), "ДБЖ после возврата — тоже как обычно")
    }

    /// «Вероятно, выключился» от ДБЖ (`PCPowerService.update(nil)`): молчит при `quiet`, без него — один раз.
    func testUPSOffNoticeSilencedAndBack() {
        let t0 = Date()
        let battery = UPSSnapshot(reading: UPSReading(source: .battery, percent: 60, minutesLeft: 10, via: .viewpower),
                                  receivedAt: t0, online: true, pcName: "Мини-ПК", uptime: 100)
        var quiet = UPSNotifier()
        _ = quiet.step(battery, now: t0)
        let silent = PCPowerService.linkDrop(&quiet, last: battery, quiet: true, at: t0.addingTimeInterval(2))
        XCTAssertNil(silent.notice, "ПК выключили с Mac — без «вероятно, выключился»")
        XCTAssertFalse(silent.markOff, "и без «ПК выключился в …»")
        XCTAssertTrue(quiet.lostDuringOutage, "обрыв всё равно учтён")
        var loud = UPSNotifier()
        _ = loud.step(battery, now: t0)
        let alarm = PCPowerService.linkDrop(&loud, last: battery, quiet: false, at: t0.addingTimeInterval(2))
        XCTAssertEqual(alarm.notice?.title, "Мини-ПК не на связи — вероятно, выключился")
        XCTAssertTrue(alarm.markOff)
    }

    func testUPSQuietFollowsTrackerOfMainPCOnly() async throws {
        let (_, client) = try await onlineClient(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.powerCtl])
        PCRemotePower.link(other, online: true)
        PCRemotePower.send(other, .shutdown, force: false, client: client)
        try await until("ПК принял") { PCRemotePower.state(other)?.phase == .accepted }
        XCTAssertTrue(PCRemotePower.quiet(other))
        XCTAssertFalse(PCRemotePower.quiet(id), "выключили другой ПК — тревоги этого не глушатся")
    }

    /// Только что выключенный с Mac ПК (`.off`, тревоги молчат 3 мин) — через сохранённое состояние, без двойника.
    private func seedOff(_ pc: String) throws {
        let s = PCPowerState(action: .shutdown, force: false, phase: .off, sentAt: Date(), changedAt: Date())
        suite.set(try JSONEncoder().encode(s), forKey: PCRemotePower.key + pc)
        PCRemotePower.load([pc])
        XCTAssertTrue(PCRemotePower.quiet(pc))
    }

    /// Ревью 2, А: монитор Moonlight следит за ПК с адресом из Moonlight — молчит о нём, а не о первом ПК. В обе стороны.
    func testMoonlightMutesThePCMoonlightWatches() throws {
        let main = LinkRoster.mainID, office = other
        let saved = PCRemoteCenter.model.pcs
        defer { PCRemoteCenter.model.pcs = saved; PCRemotePower.forget(main) }
        PCRemoteCenter.model.pcs = [PCRemoteInfo(id: main, name: "Дом", host: "100.64.0.1", link: .online),
                                    PCRemoteInfo(id: office, name: "Офис", host: "100.64.0.2", link: .online)]
        let gone = PCEvent.gone(lastHeard: Date())
        let watchesOffice = PCTarget(host: "100.64.0.2", name: "Офис", source: .moonlight)
        let watchesHome = PCTarget(host: "100.64.0.1", name: "Дом", source: .moonlight)
        XCTAssertEqual(PCRemotePower.moonlightID(PCRemoteCenter.model.pcs, target: watchesOffice), office)
        XCTAssertEqual(PCRemotePower.moonlightID(PCRemoteCenter.model.pcs, target: PCTarget(host: "10.1.1.1", name: "?", source: .manual)), main,
                       "адреса Moonlight нет в списке — первый ПК, как в панели")
        // pc-row-fix3 LOW-3: в Moonlight «Офис» по имени, в MU Link — по IP: тот же ПК, как у монитора и панели.
        let byName = PCTarget(host: "office.tail1234.ts.net", name: "Офис", source: .moonlight)
        XCTAssertEqual(PCRemotePower.moonlightID(PCRemoteCenter.model.pcs, target: byName, aliases: { [$0, "100.64.0.2"] }), office)

        // Перезагружаем «Дом», Moonlight смотрит на «Офис»: «Офис пропал — похоже, нет света» — тревога.
        try seedOff(main)
        XCTAssertFalse(PCStatusCenter.muted(gone, target: watchesOffice), "пропал свет в офисе — не прячем")
        XCTAssertTrue(PCStatusCenter.muted(gone, target: watchesHome))
        PCRemotePower.forget(main)

        // Выключили «Офис», Moonlight смотрит на «Офис»: «пропал» — по нашей команде.
        try seedOff(office)
        XCTAssertTrue(PCStatusCenter.muted(gone, target: watchesOffice), "выключили офис с Mac — без ложной тревоги")
        XCTAssertFalse(PCStatusCenter.muted(gone, target: watchesHome))
    }

    /// Ревью 2, Д: `PCPowerService.update(nil)` спрашивает приложение, а приложение — о первом ПК (ДБЖ — от `LinkCenter.client`).
    func testUPSAsksAboutMainPC() throws {
        let service = PCPowerService.shared
        defer { service.quietLinkDrop = { false }; PCRemotePower.forget(LinkRoster.mainID) }
        var asked = 0
        service.quietLinkDrop = { asked += 1; return false }
        service.setForSnapshots(nil, now: Date())
        service.update(nil)
        XCTAssertEqual(asked, 1, "обрыв связи — служба ДБЖ спрашивает, наша ли это команда")

        PCRemotePower.installUPSQuiet(service)
        try seedOff(other)
        XCTAssertFalse(service.quietLinkDrop(), "выключили другой ПК — «вероятно, выключился» первого не глушится")
        try seedOff(LinkRoster.mainID)
        XCTAssertTrue(service.quietLinkDrop())
    }

    /// Тот же `UPSNotifier`: тихий обрыв после команды, свет вернулся, при следующей пропаже — снова «вероятно, выключился».
    func testUPSNoticeReturnsAfterQuietDrop() {
        let t0 = Date()
        func snap(_ source: UPSReading.Source, _ at: TimeInterval) -> UPSSnapshot {
            UPSSnapshot(reading: UPSReading(source: source, percent: 60, minutesLeft: 10, via: .viewpower),
                        receivedAt: t0.addingTimeInterval(at), online: true, pcName: "Мини-ПК", uptime: 100)
        }
        var n = UPSNotifier()
        _ = n.step(snap(.battery, 0), now: t0)
        XCTAssertNil(PCPowerService.linkDrop(&n, last: snap(.battery, 0), quiet: true, at: t0.addingTimeInterval(2)).notice)
        _ = n.step(snap(.ac, 600), now: t0.addingTimeInterval(600))
        _ = n.step(snap(.battery, 3600), now: t0.addingTimeInterval(3600))
        let later = PCPowerService.linkDrop(&n, last: snap(.battery, 3600), quiet: false, at: t0.addingTimeInterval(3602))
        XCTAssertEqual(later.notice?.title, "Мини-ПК не на связи — вероятно, выключился")
    }

    func testNotOnlineRejectsWithoutQuiet() {
        let offline = LinkClient(signer: LinkKey(), storage: MemoryLinkPairStorage(), appVersion: "1", macName: "Mac", log: { _ in })
        PCRemotePower.send(id, .shutdown, force: false, client: offline)
        XCTAssertEqual(PCRemotePower.state(id)?.phase, .failed(.notConnected))
        XCTAssertFalse(PCRemotePower.quiet(id))
    }

    func testReplyMapping() {
        XCTAssertEqual(PCRemotePower.reply(.done), .done)
        XCTAssertEqual(PCRemotePower.reply(.failed("busy")), .busy)
        XCTAssertEqual(PCRemotePower.reply(.failed("win-1190")), .windows(code: 1190))
        XCTAssertEqual(PCRemotePower.reply(.noAnswer), .noAnswer)
        XCTAssertEqual(PCRemotePower.reply(.notConnected), .notConnected)
        XCTAssertEqual(PCRemotePower.reply(.unsupported), .unsupported)
    }
}
