import XCTest
import SwiftUI
@testable import MacUtils
import MULink
import MUPCRemote

/// «Питание ПК» в приложении (MU Link §6.8): команда только к ПК с "power-ctl", ответ ПК → строка, обрыв после команды —
/// без тревог, «выключен с этого Mac» переживает перезапуск. ПК — двойник на 127.0.0.1, настоящий ПК не трогаем.
@MainActor
final class PCRemotePowerTests: XCTestCase {
    private var toasts: [String] = []
    private var suite: UserDefaults!
    private let id = "test-pc"

    override func setUp() async throws {
        try await super.setUp()
        suite = UserDefaults(suiteName: "PCRemotePowerTests-\(UUID().uuidString)")
        PCRemotePower.defaults = suite
        PCRemotePower.forget(id)
        PCRemotePower.refresh = {}
        PCRemotePower.name = { _ in "Мини-ПК" }
        toasts = []
        PCRemotePower.toast = { [weak self] title, _, _, _, _ in self?.toasts.append(title) }
    }

    override func tearDown() async throws {
        PCRemotePower.forget(id)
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
                                commandTimeout: 0.3, log: { _ in })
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
        XCTAssertFalse(PCRemotePower.expectsOffline)
        try await until("ПК принял") { PCRemotePower.state(id)?.phase == .accepted }
        XCTAssertEqual(twin.core.powerCommands, [.shutdown(force: false)])
        XCTAssertTrue(PCRemotePower.expectsOffline, "«пропал — похоже, нет света» молчит")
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
        XCTAssertFalse(PCRemotePower.expectsOffline)
        twin.core.powerError = "win-5"
        PCRemotePower.send(id, .shutdown, force: false, client: client)
        try await until("код Windows") { PCRemotePower.state(id)?.phase == .failed(.windows(code: 5)) }
    }

    func testOldStationGetsNoCommand() async throws {
        let (twin, client) = try await onlineClient(caps: LinkPCCore.defaultCaps)
        PCRemotePower.send(id, .shutdown, force: false, client: client)
        try await until("unsupported") { PCRemotePower.state(id)?.phase == .failed(.unsupported) }
        XCTAssertTrue(twin.core.powerCommands.isEmpty)
    }

    func testPersistedOffLoadsAfterRestart() throws {
        let s = PCPowerState(action: .shutdown, force: false, phase: .off, sentAt: Date(), changedAt: Date())
        suite.set(try JSONEncoder().encode(s), forKey: PCRemotePower.key + id)
        PCRemotePower.load([id])
        XCTAssertEqual(PCRemotePower.state(id), s)
        XCTAssertTrue(PCRemotePower.expectsOffline)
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
