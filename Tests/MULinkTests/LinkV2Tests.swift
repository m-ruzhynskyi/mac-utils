import CryptoKit
import Foundation
import Network
import XCTest
@testable import MULink
import MULinkCrypto

/// Протокол v2 в клиенте Mac: сопряжение CPace, защищённый сеанс, откат, старые и новые стороны, отдельный ключ.
/// Сеть — только петля; посредник — `Proxy` ниже, тоже на 127.0.0.1.
final class LinkV2Tests: XCTestCase {
    private func makeTwin(speaks: Int = 2) throws -> LinkTwinServer {
        let core = LinkPCCore(key: LinkKey(), name: "Рабочий ПК", version: "1.7.0")
        core.speaks = speaks
        let twin = LinkTwinServer(core: core)
        try twin.start()
        addTeardownBlock { twin.stop() }
        return twin
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ s: String) { lock.withLock { list.append(s) } }
        var all: [String] { lock.withLock { list } }
    }

    private func makeClient(port: UInt16, key: LinkSigner = LinkKey(), identity: LinkIdentity? = nil, storage: LinkPairStorage = MemoryLinkPairStorage(),
                            delays: [TimeInterval] = [0.05, 0.1], log: @escaping (String) -> Void = { _ in }) -> LinkClient {
        let client = LinkClient(signer: key, identity: identity, storage: storage, appVersion: "1.0.0", macName: "Тестовый Mac", port: port,
                                retryDelays: delays, pingInterval: 0.2, silenceTimeout: 1, handshakeTimeout: 2, commandTimeout: 0.5,
                                pairingNetwork: nil, log: log)
        addTeardownBlock { client.stop() }
        client.start()
        return client
    }

    @MainActor
    private func eventually(_ what: String, seconds: TimeInterval = 5, _ condition: @MainActor () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), what)
    }

    private func isOnline(_ c: LinkClient) -> Bool { if case .online = c.state { return true }; return false }
    private func isDowngraded(_ c: LinkClient, tampered: Bool) -> Bool {
        if case .offline(.downgraded(let t), _) = c.state { return t == tampered }
        return false
    }
    /// Пара, связанная до v2 (без `proto` и отдельного ключа).
    private func oldPair(_ twin: LinkTwinServer, _ key: LinkSigner) -> MemoryLinkPairStorage {
        twin.core.remember(key.publicKey)
        return MemoryLinkPairStorage(LinkPair(host: "127.0.0.1", pcKey: twin.core.key.publicKey, pcName: ""))
    }

    // MARK: - Новые ↔ новые

    @MainActor
    func testPairingAndSessionAreProtected() async throws {
        let twin = try makeTwin(), key = LinkKey(), identity = LinkIdentity.memory(), storage = MemoryLinkPairStorage()
        let client = makeClient(port: twin.port, key: key, identity: identity, storage: storage)
        let outcome = await client.pair(host: "127.0.0.1", code: twin.core.openPairing(code: "042917"))
        XCTAssertEqual(outcome, .paired(pcName: "Рабочий ПК"))
        await eventually("status под защитой") { client.status?.name == "Рабочий ПК" && client.isProtected == true }
        XCTAssertEqual(storage.load()?.proto, 2)
        XCTAssertEqual(storage.load()?.macKey, .link, "новая пара — сразу на отдельном ключе")
        XCTAssertTrue(twin.core.isKnown(try XCTUnwrap(identity.signer).publicKey))
        XCTAssertFalse(twin.core.isKnown(key.publicKey), "ключ трансляции ПК не показан")
        XCTAssertFalse(twin.core.pairingOpen, "код использован")
        let lock = await client.lock()
        XCTAssertEqual(lock, .done)
        // Куски (вид 2) — тоже внутри записей.
        let png = Data(LinkClipImage.pngSignature) + Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0) })
        let clip = await client.sendClipImage(png: png, width: 10, height: 10)
        XCTAssertEqual(clip, .done); XCTAssertEqual(twin.core.clipboardImage, png)
        twin.dropConnections()
        await eventually("переподключение по v2") { twin.readyCount == 2 && self.isOnline(client) && client.isProtected == true }
        XCTAssertEqual(twin.badRecords, 0)
    }

    @MainActor
    func testWrongCodeSpendsAttemptAndAddressIsLimited() async throws {
        let twin = try makeTwin(), client = makeClient(port: twin.port)
        _ = twin.core.openPairing(code: "111111")
        let results = [await client.pair(host: "127.0.0.1", code: "222222"), await client.pair(host: "127.0.0.1", code: "333333"),
                       await client.pair(host: "127.0.0.1", code: "111111")]
        XCTAssertEqual(results, [.badCode(attemptsLeft: 4), .badCode(attemptsLeft: 3), .rateLimited])
        XCTAssertNil(client.pair)
        let again = await client.pair(host: "127.0.0.1", code: twin.core.openPairing(code: "111111"))
        XCTAssertEqual(again, .paired(pcName: "Рабочий ПК"))
    }

    // MARK: - F1

    /// Подставной ПК, не знающий кода: получает одну догадку, а из всего, что прислал Mac, проверить другие коды не может:
    /// ни имени, ни подписи, ни тега Mac не шлёт, старого `proof` (HMAC кода) в обмене нет.
    @MainActor
    func testF1FakePCGetsOneGuessAndNoCodeCheck() async throws {
        let twin = try makeTwin()
        let proxy = try Proxy(to: twin.port); addTeardownBlock { proxy.stop() }
        let client = makeClient(port: proxy.port)
        _ = twin.core.openPairing(code: "654321") // «догадка» подставного ПК, человек ввёл другой код
        let outcome = await client.pair(host: "127.0.0.1", code: "123456")
        XCTAssertEqual(outcome, .badCode(attemptsLeft: 4))
        let sent = proxy.fromMac
        // hello открыто, дальше записи: pake-a и error. `mac-auth` (подпись, имя, тег) не ушёл.
        XCTAssertEqual(sent.filter(\.isText).count, 1)
        XCTAssertEqual(sent.filter { !$0.isText }.count, 2)
        for frame in sent {
            let text = String(decoding: frame.data, as: UTF8.self)
            XCTAssertFalse(text.contains("proof") || text.contains("Тестовый Mac"), text)
        }
    }

    /// Точка Ya зависит от случайного скаляра: один и тот же код даёт разные точки, а верному и любому другому коду
    /// подходит одинаково — офлайн-проверки нет.
    func testF1RecordedPointIsIndependentOfCode() throws {
        let sid = Data(repeating: 1, count: 32), a = try XCTUnwrap(CPace.Share(prs: Data("123456".utf8), ci: Data(), sid: sid))
        let b = try XCTUnwrap(CPace.Share(prs: Data("123456".utf8), ci: Data(), sid: sid))
        XCTAssertNotEqual(a.point, b.point)
    }

    // MARK: - F2

    private enum Attack: String, CaseIterable { case openText, forged, replay, swap, reflect, flipBit }

    /// Прокси из аудита: после входа вмешивается в поток к ПК. На v1 вставленная `open-url` выполнялась.
    @MainActor
    func testF2ProxyCannotInjectReplayReorderOrReflect() async throws {
        for attack in Attack.allCases {
            let twin = try makeTwin(), key = LinkKey()
            let proxy = try Proxy(to: twin.port)
            let client = makeClient(port: proxy.port, key: key, storage: oldPair(twin, key), delays: [30])
            await eventually("\(attack): на связи") { self.isOnline(client) && client.isProtected == true }
            switch attack {
            case .openText: proxy.injectToPC(.init(isText: true, data: Data(LinkCodec.encode(.openURL(url: "https://evil.example")).utf8)))
            case .forged: proxy.injectToPC(.init(isText: false, data: Data([0x4D, 0x4C, 2, 1]) + Data(count: 60)))
            case .replay: proxy.injectToPC(try XCTUnwrap(proxy.fromMac.last { !$0.isText }))
            case .reflect: proxy.injectToPC(try XCTUnwrap(proxy.fromPC.last { !$0.isText }))
            case .swap: proxy.mode = .swapNextTwo
            case .flipBit: proxy.mode = .flipNext
            }
            await eventually("\(attack): ПК не принял запись") { twin.badRecords > 0 }
            await eventually("\(attack): связь порвана") { !self.isOnline(client) }
            XCTAssertEqual(twin.badRecords, 1, "\(attack): первая же ошибка окончательна")
            XCTAssertEqual(twin.core.openedURLs, [], "\(attack)")
            client.stop(); proxy.stop(); twin.stop()
        }
    }

    /// То же к Mac: подменённый кадр с ПК рвёт связь, данные не используются, дальше Mac подключается заново.
    @MainActor
    func testF2InjectedFrameToMacIsRejected() async throws {
        let twin = try makeTwin(), key = LinkKey(), lines = Lines()
        let proxy = try Proxy(to: twin.port); addTeardownBlock { proxy.stop() }
        let client = makeClient(port: proxy.port, key: key, storage: oldPair(twin, key), log: { lines.add($0) })
        let texts = Lines()
        client.onClipText = { text, done in texts.add(text); done(nil) }
        await eventually("на связи") { self.isOnline(client) }
        proxy.injectToMac(.init(isText: true, data: Data(LinkCodec.encode(.clipText(text: "чужое")).utf8)))
        await eventually("bad-record и новое подключение") { twin.readyCount == 2 && self.isOnline(client) }
        XCTAssertTrue(lines.all.contains { $0.contains("bad-record") })
        XCTAssertEqual(texts.all, [])
    }

    /// Посредник с собственным рукопожатием к каждой стороне: подпись ПК из другого канала не проходит.
    @MainActor
    func testF2ManInTheMiddleWithOwnKeysIsRejected() async throws {
        let twin = try makeTwin(), key = LinkKey()
        let proxy = try Proxy(to: twin.port); addTeardownBlock { proxy.stop() }
        let evil = LinkCrypto.base64url(Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation)
        proxy.rewritePCHello = { $0["kx"] = evil }
        let client = makeClient(port: proxy.port, key: key, storage: oldPair(twin, key))
        await eventually("отказ") { if case .offline(.protocolError, _) = client.state { return true }; return false }
        XCTAssertEqual(twin.readyCount, 0)
    }

    // MARK: - Откат

    /// Посредник переписал `v: 2 → 1`: ПК отвечает по v1 с меткой, Mac рвёт связь — даже у пары, ещё не говорившей по v2.
    @MainActor
    func testDowngradeByProxyIsDetectedByMarker() async throws {
        let twin = try makeTwin(), key = LinkKey()
        let proxy = try Proxy(to: twin.port); addTeardownBlock { proxy.stop() }
        proxy.rewriteMacHello = { $0["v"] = 1; $0["kx"] = nil }
        let client = makeClient(port: proxy.port, key: key, storage: oldPair(twin, key), delays: [0.05, 30])
        await eventually("метка замечена") { self.isDowngraded(client, tampered: true) }
        XCTAssertEqual(client.state, .offline(.downgraded(tampered: true), retryIn: 30), "без быстрых повторов")
        XCTAssertEqual(twin.readyCount, 0)
        let pairing = await client.pair(host: "127.0.0.1", code: twin.core.openPairing(code: "123456"))
        XCTAssertEqual(pairing, .failed(.downgraded(tampered: true)))
    }

    /// Пара уже говорила по v2, а ПК отвечает по v1 без метки (старая MU Station или чужое вмешательство).
    @MainActor
    func testPairWithV2RefusesV1() async throws {
        let twin = try makeTwin(speaks: 1), key = LinkKey(), storage = oldPair(twin, key)
        var pair = try XCTUnwrap(storage.load()); pair.proto = 2; try storage.save(pair)
        let client = makeClient(port: twin.port, key: key, storage: storage)
        await eventually("отказ") { self.isDowngraded(client, tampered: false) }
        XCTAssertEqual(twin.readyCount, 0)
        XCTAssertEqual(storage.load()?.proto, 2)
    }

    /// Открытый `error unknown-key` до проверки ПК не должен навсегда остановить повторы.
    @MainActor
    func testUnverifiedUnknownKeyDoesNotStopRetries() async throws {
        let twin = try makeTwin(), key = LinkKey()
        let proxy = try Proxy(to: twin.port); addTeardownBlock { proxy.stop() }
        proxy.answerHello = LinkCodec.encode(.error(code: "unknown-key", message: "", attemptsLeft: nil))
        let client = makeClient(port: proxy.port, key: key, storage: oldPair(twin, key))
        await eventually("оборвано") { if case .offline = client.state { return true }; return false }
        proxy.answerHello = nil
        await eventually("вернулся сам") { self.isOnline(client) }
    }

    /// То же, но запечатан ключом hs до `pc-auth`: ключи есть у любого узла, подписи ПК ещё не было. Ни «забыт», ни прежний
    /// ключ не включаются.
    @MainActor
    func testSealedUnknownKeyBeforePCAuthIsNotTrusted() async throws {
        let twin = try makeTwin(), key = LinkKey(), storage = oldPair(twin, key), identity = LinkIdentity.memory()
        var pair = try XCTUnwrap(storage.load()); pair.proto = 2; pair.macKey = .pending; try storage.save(pair)
        twin.core.remember(try XCTUnwrap(identity.signer).publicKey) // ПК успел записать новый ключ
        twin.core.errorBeforeAuth = "unknown-key"
        let lines = Lines()
        let client = makeClient(port: twin.port, key: key, identity: identity, storage: storage, log: { lines.add($0) })
        await eventually("отказ с повтором") { if case .offline(let r, let retry) = client.state { return r != .forgotten && retry != nil }; return false }
        twin.core.errorBeforeAuth = nil
        await eventually("вернулся сам") { self.isOnline(client) }
        XCTAssertFalse(lines.all.contains { $0.contains("подключаюсь прежним") })
        XCTAssertEqual(storage.load()?.macKey, .link)
    }

    func testDeviceKeySignsOnlyThreeFormats() throws {
        let key = LinkKey(), th = Data(repeating: 3, count: 32)
        func input(_ label: String, _ count: Int) -> Data { Data(label.utf8) + [0] + Data(count: count) }
        XCTAssertNotNil(key.sign(linkV2: LinkV2.authInput(LinkV2.pcAuthLabel, th: th)))
        XCTAssertNotNil(key.sign(linkV2: LinkV2.authInput(LinkV2.macAuthLabel, th: th)))
        XCTAssertNotNil(key.sign(linkV2: LinkV2.keyUpdateInput(thM: th, oldPub: th, newPub: th)))
        for bad in [input(LinkV2.macAuthLabel, 33), input(LinkV2.pcAuthLabel, 31), input(LinkV2.keyUpdateLabel, 95), input(LinkV2.keyUpdateLabel, 32),
                    input("mu-link/2 other", 32), Data("mu-link/2 ".utf8), Data()] { XCTAssertNil(key.sign(linkV2: bad)) }
    }

    // MARK: - Старые ↔ новые

    /// Новый Mac и старая MU Station: старая пара работает по v1 с предупреждением, новая — только после обновления.
    @MainActor
    func testNewMacWithOldPC() async throws {
        let twin = try makeTwin(speaks: 1), key = LinkKey(), storage = oldPair(twin, key), identity = LinkIdentity.memory()
        let client = makeClient(port: twin.port, key: key, identity: identity, storage: storage)
        await eventually("на связи по v1") { self.isOnline(client) && client.isProtected == false }
        XCTAssertNil(storage.load()?.proto); XCTAssertNil(storage.load()?.macKey)
        XCTAssertEqual(LinkSettingsView.protection(false)?.tone, .warning)
        let lock = await client.lock()
        XCTAssertEqual(lock, .done)

        let other = makeClient(port: twin.port)
        let outcome = await other.pair(host: "127.0.0.1", code: twin.core.openPairing(code: "123456"))
        XCTAssertEqual(outcome, .updatePC)
        XCTAssertTrue(twin.core.pairingOpen, "код не потрачен")
        // ПК обновился — та же пара без пересвязывания переходит на v2 и на отдельный ключ.
        twin.core.speaks = 2
        twin.dropConnections()
        await eventually("v2") { client.isProtected == true && storage.load()?.macKey == .link }
        XCTAssertEqual(storage.load()?.proto, 2)
    }

    /// Связать заново, а MU Station старая: отказ «обновите», рабочая пара цела с обеих сторон (ревью Б, п. 2).
    @MainActor
    func testPairingWithOldPCKeepsWorkingPair() async throws {
        let twin = try makeTwin(speaks: 1), key = LinkKey(), storage = oldPair(twin, key)
        let client = makeClient(port: twin.port, key: key, storage: storage)
        await eventually("на связи по v1") { self.isOnline(client) }
        let pair = storage.load()
        let outcome = await client.pair(host: "127.0.0.1", code: twin.core.openPairing(code: "123456"))
        XCTAssertEqual(outcome, .updatePC)
        XCTAssertNotNil(pair); XCTAssertEqual(storage.load(), pair)
        XCTAssertTrue(twin.core.isKnown(key.publicKey), "ПК не получил unpair")
        await eventually("снова на связи") { self.isOnline(client) && client.pair == pair }
    }

    /// Новая пара создана — прежний ПК забывает Mac; тот же ПК забывает прежний ключ Mac.
    @MainActor
    func testNewPairUnpairsPreviousPC() async throws {
        let first = try makeTwin(), second = try makeTwin(), key = LinkKey(), identity = LinkIdentity.memory()
        first.core.keyUpdateError = "save-failed" // пара остаётся на прежнем ключе
        let proxy = try Proxy(to: first.port); addTeardownBlock { proxy.stop() }
        let storage = oldPair(first, key), client = makeClient(port: proxy.port, key: key, identity: identity, storage: storage)
        await eventually("на связи") { self.isOnline(client) }
        let linkKey = try XCTUnwrap(identity.signer).publicKey

        let same = await client.pair(host: "127.0.0.1", code: first.core.openPairing(code: "111111"))
        XCTAssertEqual(same, .paired(pcName: "Рабочий ПК"))
        await eventually("прежний ключ забыт") { !first.core.isKnown(key.publicKey) }
        XCTAssertTrue(first.core.isKnown(linkKey))
        await eventually("на связи с тем же ПК") { self.isOnline(client) }

        proxy.target = second.port
        let other = await client.pair(host: "127.0.0.1", code: second.core.openPairing(code: "222222"))
        XCTAssertEqual(other, .paired(pcName: "Рабочий ПК"))
        XCTAssertEqual(storage.load()?.pcKey, second.core.key.publicKey)
        await eventually("прежний ПК забыл Mac") { first.core.knownMacs.isEmpty }
        XCTAssertTrue(second.core.isKnown(linkKey))
    }

    /// `update-required` от ПК — просьба обновить Mac, а не код ошибки (ревью Б, п. 4).
    @MainActor
    func testUpdateRequiredAsksToUpdateMac() async throws {
        let twin = try makeTwin(), proxy = try Proxy(to: twin.port); addTeardownBlock { proxy.stop() }
        proxy.answerHello = LinkCodec.encode(.error(code: "update-required", message: "чужой текст", attemptsLeft: nil))
        let outcome = await makeClient(port: proxy.port).pair(host: "127.0.0.1", code: "123456")
        XCTAssertEqual(outcome, .updateMac)
        XCTAssertFalse(outcome.text.contains("update-required")); XCTAssertFalse(outcome.text.contains("чужой"))
    }

    /// То же на входе уже связанного Mac: просьба обновить, а не «брандмауэр или Norton». Повторы не прекращаются: отказ пришёл
    /// до подписи ПК, верить ему навсегда нельзя.
    @MainActor
    func testUpdateRequiredOnLoginAsksToUpdateMacAndKeepsRetrying() async throws {
        let twin = try makeTwin(), key = LinkKey()
        let proxy = try Proxy(to: twin.port); addTeardownBlock { proxy.stop() }
        proxy.answerHello = LinkCodec.encode(.error(code: "update-required", message: "чужой текст", attemptsLeft: nil))
        let client = makeClient(port: proxy.port, key: key, storage: oldPair(twin, key))
        await eventually("просит обновить Mac") { if case .offline(.updateMac, let retry) = client.state { return retry != nil }; return false }
        XCTAssertEqual(LinkClient.Reason.updateMac.text, "ПК не пускает эту версию — обновите Mac Utils")
        proxy.answerHello = nil
        await eventually("ПК снова пускает — вернулся сам") { self.isOnline(client) }
    }

    /// Старый Mac и новый ПК (логика ПК — двойник): ответ v1 с меткой; пара работает, сопряжение и пара с v2 — нет.
    func testOldMacWithNewPC() throws {
        let core = LinkPCCore(key: LinkKey(), name: "ПК", version: "1"), mac = LinkKey()
        func login(_ last: (LinkHello, String) -> LinkMessage) throws -> [LinkPCSession.Output] {
            var s = LinkPCSession(core: core)
            let nonce = LinkCrypto.newNonce()
            let out = s.handle(LinkCodec.encode(.hello(LinkHello(role: "mac", app: "", version: "", pub: mac.publicKey, nonce: nonce))))
            guard case .send(let text)? = out.first, case .hello(let pc) = try LinkCodec.decode(text).message else { return [] }
            XCTAssertEqual(try LinkCodec.decode(text).v, 1)
            XCTAssertTrue(LinkV2.hasDowngradeMarker(try XCTUnwrap(LinkCrypto.key(pc.nonce))))
            XCTAssertTrue(LinkCrypto.verify(pub: pc.pub, sig: pc.sig ?? "", message: LinkCrypto.message(.server, macPub: mac.publicKey, pcPub: pc.pub, clientNonce: nonce, serverNonce: pc.nonce)))
            return s.handle(LinkCodec.encode(last(pc, nonce)))
        }
        func auth(_ pc: LinkHello, _ nonce: String) -> LinkMessage {
            .auth(sig: mac.sign(link: LinkCrypto.message(.client, macPub: mac.publicKey, pcPub: pc.pub, clientNonce: nonce, serverNonce: pc.nonce)), name: "Mac")
        }
        core.remember(mac.publicKey)
        XCTAssertTrue(try login(auth).contains { if case .ready = $0 { return true }; return false })
        core.noteV2(mac.publicKey)
        XCTAssertEqual(try login(auth).last, .close(4426))
        _ = core.openPairing(code: "123456")
        XCTAssertEqual(try login { _, _ in .pair(proof: "x", sig: "x", name: "") }.last, .close(4426))
        XCTAssertTrue(core.pairingOpen)
    }

    // MARK: - Отдельный ключ

    @MainActor
    func testExistingPairMovesToOwnKeyWithoutPairingAgain() async throws {
        let twin = try makeTwin(), key = LinkKey(), identity = LinkIdentity.memory(), storage = oldPair(twin, key)
        let client = makeClient(port: twin.port, key: key, identity: identity, storage: storage)
        await eventually("ключ сменён") { storage.load()?.macKey == .link }
        let new = try XCTUnwrap(identity.signer).publicKey
        XCTAssertTrue(twin.core.isKnown(new)); XCTAssertFalse(twin.core.isKnown(key.publicKey))
        let lock = await client.lock()
        XCTAssertEqual(lock, .done, "тот же сеанс продолжает работать")
        twin.dropConnections()
        await eventually("дальше — новым ключом") { twin.readyCount == 2 && self.isOnline(client) }
        XCTAssertEqual(twin.core.keyUpdates, 1)
    }

    /// Ответ потерялся: ПК успел записать новый ключ (первый случай) или не успел (второй).
    @MainActor
    func testLostKeyUpdateAckIsResolvedOnReconnect() async throws {
        for recorded in [true, false] {
            let twin = try makeTwin(), key = LinkKey(), identity = LinkIdentity.memory(), storage = oldPair(twin, key)
            if recorded {
                twin.core.dropsKeyUpdateAck = true
            } else {
                var pair = try XCTUnwrap(storage.load()); pair.proto = 2; pair.macKey = .pending; try storage.save(pair)
            }
            let client = makeClient(port: twin.port, key: key, identity: identity, storage: storage)
            await eventually("разобрались, recorded=\(recorded)") { storage.load()?.macKey == .link && self.isOnline(client) }
            XCTAssertTrue(twin.core.isKnown(try XCTUnwrap(identity.signer).publicKey))
            XCTAssertEqual(twin.core.keyUpdates, 1)
            client.stop()
        }
    }

    @MainActor
    func testRefusedKeyUpdateKeepsOldKey() async throws {
        let twin = try makeTwin(), key = LinkKey(), storage = oldPair(twin, key)
        twin.core.keyUpdateError = "save-failed"
        let client = makeClient(port: twin.port, key: key, identity: .memory(), storage: storage)
        await eventually("ответ пришёл") { twin.core.keyUpdates == 1 && storage.load()?.proto == 2 && storage.load()?.macKey == nil }
        twin.dropConnections()
        await eventually("прежним ключом") { twin.readyCount == 2 && self.isOnline(client) }
    }

    /// ПК забыл Mac: и новый ключ, и прежний неизвестны — «свяжите заново», без бесконечных попыток.
    @MainActor
    func testForgottenWithPendingKey() async throws {
        let twin = try makeTwin(), key = LinkKey(), storage = oldPair(twin, key)
        var pair = try XCTUnwrap(storage.load()); pair.proto = 2; pair.macKey = .pending; try storage.save(pair)
        twin.core.forgetAll()
        let client = makeClient(port: twin.port, key: key, identity: .memory(), storage: storage)
        await eventually("забыт") { client.state == .offline(.forgotten, retryIn: nil) }
    }

    func testIdentityKeepsKeyAndNeverReplacesBrokenFile() {
        final class Box: @unchecked Sendable { var data: Data?; var saves = 0 }
        let box = Box()
        func identity() -> LinkIdentity { LinkIdentity(load: { box.data }, save: { box.data = $0; box.saves += 1 }) }
        let first = identity().signer?.publicKey
        XCTAssertNotNil(first); XCTAssertEqual(identity().signer?.publicKey, first); XCTAssertEqual(box.saves, 1)
        box.data = Data([1, 2])
        XCTAssertNil(identity().signer); XCTAssertEqual(box.saves, 1)
        XCTAssertNil(LinkIdentity(load: { nil }, save: { _ in throw CocoaError(.fileWriteNoPermission) }).signer)
    }

    /// Файл пары старой версии читается, а новые поля не мешают.
    func testOldPairFileDecodes() throws {
        let json = #"{"host":"100.64.0.1","pcKey":"k","pcName":"ПК","pairedAt":"2026-01-01T00:00:00Z"}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let pair = try d.decode(LinkPair.self, from: Data(json.utf8))
        XCTAssertFalse(pair.requiresV2); XCTAssertNil(pair.macKey)
    }
}

/// Посредник на петле: принимает Mac, подключается к двойнику ПК и передаёт кадры WebSocket как есть, записывая их.
private final class Proxy: @unchecked Sendable {
    struct Frame { var isText: Bool; var data: Data }
    enum Mode { case pass, swapNextTwo, flipNext }

    private let queue = DispatchQueue(label: "link.v2.proxy")
    private let listener: NWListener
    private var targetPort: UInt16
    var target: UInt16 { get { queue.sync { targetPort } } set { queue.sync { targetPort = newValue } } }
    private var pairs: [(mac: LinkConnection, pc: LinkConnection)] = []
    private var fromMacLog: [Frame] = [], fromPCLog: [Frame] = [], held: Frame?
    private var modeValue = Mode.pass
    private var macRewrite: ((inout [String: Any]) -> Void)?, pcRewrite: ((inout [String: Any]) -> Void)?, answer: String?

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var fromMac: [Frame] { queue.sync { fromMacLog } }
    var fromPC: [Frame] { queue.sync { fromPCLog } }
    var mode: Mode { get { queue.sync { modeValue } } set { queue.sync { modeValue = newValue } } }
    var rewriteMacHello: ((inout [String: Any]) -> Void)? { get { queue.sync { macRewrite } } set { queue.sync { macRewrite = newValue } } }
    var rewritePCHello: ((inout [String: Any]) -> Void)? { get { queue.sync { pcRewrite } } set { queue.sync { pcRewrite = newValue } } }
    /// Ответить Mac на `hello` этим и закрыть.
    var answerHello: String? { get { queue.sync { answer } } set { queue.sync { answer = newValue } } }

    init(to target: UInt16) throws {
        targetPort = target
        let p = LinkConnection.websocketParameters()
        p.requiredInterfaceType = .loopback
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw NWError.posix(.ETIMEDOUT) }
    }

    func stop() { queue.sync { listener.cancel(); pairs.forEach { $0.mac.cancel(); $0.pc.cancel() }; pairs = [] } }
    func injectToPC(_ f: Frame) { queue.sync { if let c = pairs.last?.pc { send(f, c) } } }
    func injectToMac(_ f: Frame) { queue.sync { if let c = pairs.last?.mac { send(f, c) } } }

    private func send(_ f: Frame, _ c: LinkConnection) {
        if f.isText { c.send(String(decoding: f.data, as: UTF8.self)) } else { c.sendBinary(f.data) }
    }

    private func rewritten(_ text: String, _ change: ((inout [String: Any]) -> Void)?) -> String {
        guard let change, var o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return text }
        change(&o)
        return (try? JSONSerialization.data(withJSONObject: o)).map { String(decoding: $0, as: UTF8.self) } ?? text
    }

    private func accept(_ nw: NWConnection) {
        guard let url = LinkWire.url(host: "127.0.0.1", port: targetPort) else { return }
        // Замыкания держат соединения до конца теста; при закрытии LinkConnection отпускает их сам.
        let mac = LinkConnection(nw, queue: queue), pc = LinkConnection(url: url, queue: queue)
        var waiting: [Frame] = [], open = false
        pairs.append((mac, pc))
        let toPC: (Frame) -> Void = { [weak self] f in
            guard let self else { return }
            guard open else { waiting.append(f); return }
            switch self.modeValue {
            case .pass: self.send(f, pc)
            case .flipNext:
                var x = f; x.data[x.data.count - 1] ^= 1
                self.modeValue = .pass; self.send(x, pc)
            case .swapNextTwo:
                if let first = self.held { self.held = nil; self.modeValue = .pass; self.send(f, pc); self.send(first, pc) } else { self.held = f }
            }
        }
        mac.onText = { [weak self] text in
            guard let self else { return }
            self.fromMacLog.append(Frame(isText: true, data: Data(text.utf8)))
            if let answer = self.answer { mac.send(answer); mac.close(code: 4401); return }
            toPC(Frame(isText: true, data: Data(self.rewritten(text, self.macRewrite).utf8)))
        }
        mac.onBinary = { [weak self] d in self?.fromMacLog.append(Frame(isText: false, data: d)); toPC(Frame(isText: false, data: d)) }
        pc.onReady = { [weak self] in open = true; waiting.forEach { self?.send($0, pc) }; waiting = [] }
        pc.onText = { [weak self] text in
            guard let self else { return }
            self.fromPCLog.append(Frame(isText: true, data: Data(text.utf8)))
            mac.send(self.rewritten(text, self.pcRewrite))
        }
        pc.onBinary = { [weak self] d in self?.fromPCLog.append(Frame(isText: false, data: d)); mac.sendBinary(d) }
        mac.onClose = { code, _ in pc.close(code: code ?? 1000) }
        pc.onClose = { code, _ in mac.close(code: code ?? 1000) }
        mac.start(); pc.start()
    }
}
