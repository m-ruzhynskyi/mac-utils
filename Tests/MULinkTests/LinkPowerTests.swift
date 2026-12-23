import XCTest
@testable import MULink

/// §6.8: перезагрузка, выключение и сон ПК по команде человека с Mac — только ПК с `"power-ctl"`.
final class LinkPowerTests: XCTestCase {
    private static let frames: [String: Any] = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/mu-link/vectors.json")
        let data = (try? Data(contentsOf: url)) ?? Data("{}".utf8)
        let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return all["frames"] as? [String: Any] ?? [:]
    }()

    private func frame(_ name: String) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: try XCTUnwrap(Self.frames[name], name)), as: UTF8.self)
    }

    func testVectorsDecodeAndEncodeTheSame() throws {
        XCTAssertEqual(try LinkCodec.decode(frame("restart")).message, .restart(force: false))
        XCTAssertEqual(try LinkCodec.decode(frame("shutdown")).message, .shutdown(force: false))
        XCTAssertEqual(try LinkCodec.decode(frame("shutdownForce")).message, .shutdown(force: true))
        XCTAssertEqual(try LinkCodec.decode(frame("sleep")).message, .sleep)
        XCTAssertEqual(try LinkCodec.decode(frame("ackDisabled")).message, .ack(ok: false, error: "disabled"))
        XCTAssertEqual(try LinkCodec.decode(frame("ackWinError")).message, .ack(ok: false, error: "win-5"))
        guard case .hello(let pc) = try LinkCodec.decode(frame("helloPcPower")).message else { return XCTFail("hello") }
        XCTAssertTrue(pc.caps.contains(LinkWire.Cap.powerCtl))
        guard case .hello(let old) = try LinkCodec.decode(frame("helloPcWol")).message else { return XCTFail("hello") }
        XCTAssertFalse(old.caps.contains(LinkWire.Cap.powerCtl), "прежний кадр не меняется")
        // Mac кодирует так же, как вектор: поля и значения совпадают.
        for (name, message) in [("restart", LinkMessage.restart(force: false)), ("shutdownForce", .shutdown(force: true)), ("sleep", .sleep)] {
            let id = try XCTUnwrap((Self.frames[name] as? [String: Any])?["id"] as? String)
            let ours = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(LinkCodec.encode(message, id: id).utf8)) as? NSDictionary)
            XCTAssertEqual(ours, try XCTUnwrap(Self.frames[name] as? NSDictionary), name)
        }
    }

    func testCommandsOnlyFromPairedMacAfterReady() throws {
        let core = LinkPCCore(key: LinkKey(), name: "ПК", version: "1")
        core.caps.append(LinkWire.Cap.powerCtl)
        var session = LinkPCSession(core: core)
        _ = session.handle(LinkCodec.encode(.hello(LinkHello(role: "mac", app: "Mac Utils", version: "1", pub: LinkKey().publicKey,
                                                             nonce: LinkCrypto.newNonce()))))
        for message in [LinkMessage.restart(force: false), .shutdown(force: true), .sleep] {
            let out = session.handle(LinkCodec.encode(message, id: "c1"))
            guard case .send(let text)? = out.first, case .error("not-paired", _, _) = try LinkCodec.decode(text).message else {
                return XCTFail("ожидался not-paired: \(out)")
            }
        }
        XCTAssertTrue(core.powerCommands.isEmpty)
    }

    // MARK: - Клиент против двойника ПК (127.0.0.1)

    @MainActor
    private func online(caps: [String]) async throws -> (LinkTwinServer, LinkClient) {
        let core = LinkPCCore(key: LinkKey(), name: "Рабочий ПК", version: "1.5.0")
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
        XCTAssertEqual(paired, .paired(pcName: "Рабочий ПК"))
        let end = Date().addingTimeInterval(3)
        while Date() < end, !client.capabilities.contains(LinkWire.Cap.lock) { try await Task.sleep(nanoseconds: 20_000_000) }
        return (twin, client)
    }

    @MainActor
    func testCommandsReachPCAndAckErrorsComeBack() async throws {
        let (twin, client) = try await online(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.powerCtl])
        XCTAssertTrue(client.canControlPower)
        let restart = await client.power(.restart(force: false))
        XCTAssertEqual(restart, .done)
        twin.core.powerError = "disabled"
        let off = await client.power(.shutdown(force: true))
        XCTAssertEqual(off, .failed("disabled"))
        twin.core.powerError = "win-5"
        let sleep = await client.power(.sleep)
        XCTAssertEqual(sleep, .failed("win-5"))
        XCTAssertEqual(twin.core.powerCommands, [.restart(force: false), .shutdown(force: true), .sleep])
    }

    /// MU Station до §6.8: `"power-ctl"` нет — Mac ничего не шлёт и сразу отвечает `.unsupported`.
    @MainActor
    func testOldStationGetsNothing() async throws {
        let (twin, client) = try await online(caps: LinkPCCore.defaultCaps + ["shutdown"])
        XCTAssertFalse(client.canControlPower, "\"shutdown\" ранних бет — не \"power-ctl\"")
        let result = await client.power(.shutdown(force: false))
        XCTAssertEqual(result, .unsupported)
        XCTAssertTrue(twin.core.powerCommands.isEmpty)
    }

    /// ПК не ответил — `.noAnswer` после двойного тайм-аута команды, а не обычного.
    @MainActor
    func testSilentPCIsNoAnswerAfterDoubleTimeout() async throws {
        let (twin, client) = try await online(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.powerCtl])
        twin.core.ignoresPower = true
        let start = Date()
        let result = await client.power(.restart(force: false))
        XCTAssertEqual(result, .noAnswer)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.55, "power ждёт 2 × commandTimeout")
    }

    func testNotConnected() async {
        let client = LinkClient(signer: LinkKey(), storage: MemoryLinkPairStorage(), appVersion: "1", macName: "Mac", log: { _ in })
        let result = await client.power(.sleep)
        XCTAssertEqual(result, .notConnected)
        let canControl = await MainActor.run { client.canControlPower }
        XCTAssertFalse(canControl)
    }
}
