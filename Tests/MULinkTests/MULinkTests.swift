import CoreGraphics
import XCTest
import MUCore
@testable import MULink

/// MU Link: общие векторы с Windows (`Tests/Fixtures/mu-link/vectors.json`), кадры, подписи, сопряжение и связь
/// с двойником ПК на 127.0.0.1 (только петля — окна брандмауэра нет). Протокол — `docs/mu-link-protocol.md`.
final class MULinkTests: XCTestCase {
    private static let vectors: [String: Any] = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/mu-link/vectors.json")
        let data = (try? Data(contentsOf: url)) ?? Data("{}".utf8)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }()

    private func v(_ key: String) -> String { Self.vectors[key] as? String ?? "" }
    private func frame(_ key: String) throws -> String {
        let frames = try XCTUnwrap(Self.vectors["frames"] as? [String: Any])
        let o = try XCTUnwrap(frames[key])
        return String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self)
    }

    // MARK: - Векторы (совместимость с Windows)

    func testVectorKeysAndCanonicalStrings() throws {
        let mac = try XCTUnwrap(LinkKey(seed: XCTUnwrap(LinkCrypto.data(fromBase64url: v("macSeed")))))
        let pc = try XCTUnwrap(LinkKey(seed: XCTUnwrap(LinkCrypto.data(fromBase64url: v("pcSeed")))))
        XCTAssertEqual(mac.publicKey, v("macPub"))
        XCTAssertEqual(pc.publicKey, v("pcPub"))
        let args = (macPub: v("macPub"), pcPub: v("pcPub"), c: v("clientNonce"), s: v("serverNonce"))
        XCTAssertEqual(LinkCrypto.message(.server, macPub: args.macPub, pcPub: args.pcPub, clientNonce: args.c, serverNonce: args.s), v("serverMessage"))
        XCTAssertEqual(LinkCrypto.message(.client, macPub: args.macPub, pcPub: args.pcPub, clientNonce: args.c, serverNonce: args.s), v("clientMessage"))
        XCTAssertEqual(LinkCrypto.message(.pairMac, macPub: args.macPub, pcPub: args.pcPub, clientNonce: args.c, serverNonce: args.s), v("pairMacMessage"))
        XCTAssertEqual(LinkCrypto.message(.pairPC, macPub: args.macPub, pcPub: args.pcPub, clientNonce: args.c, serverNonce: args.s), v("pairPcMessage"))
    }

    func testVectorSignaturesAndProofsVerify() {
        XCTAssertTrue(LinkCrypto.verify(pub: v("pcPub"), sig: v("serverSig"), message: v("serverMessage")), "подпись Node проходит на Mac")
        XCTAssertTrue(LinkCrypto.verify(pub: v("macPub"), sig: v("clientSig"), message: v("clientMessage")))
        XCTAssertFalse(LinkCrypto.verify(pub: v("macPub"), sig: v("serverSig"), message: v("serverMessage")), "чужой ключ")
        XCTAssertFalse(LinkCrypto.verify(pub: v("pcPub"), sig: v("serverSig"), message: v("clientMessage")), "другая строка")
        XCTAssertEqual(LinkCrypto.proof(code: v("code"), message: v("pairMacMessage")), v("pairMacProof"))
        XCTAssertEqual(LinkCrypto.proof(code: v("code"), message: v("pairPcMessage")), v("pairPcProof"))
        XCTAssertTrue(LinkCrypto.proofMatches(v("pairMacProof"), code: v("code"), message: v("pairMacMessage")))
        XCTAssertFalse(LinkCrypto.proofMatches(v("pairMacProof"), code: "000000", message: v("pairMacMessage")))
        // Подпись Mac (CryptoKit) проверяется тем же ключом.
        let mac = LinkKey(seed: LinkCrypto.data(fromBase64url: v("macSeed"))!)!
        XCTAssertTrue(LinkCrypto.verify(pub: mac.publicKey, sig: mac.sign(link: v("clientMessage")), message: v("clientMessage")))
    }

    func testAllVectorFramesDecodeAndUnknownTypeIsIgnorable() throws {
        let frames = try XCTUnwrap(Self.vectors["frames"] as? [String: Any])
        XCTAssertGreaterThanOrEqual(frames.count, 15)
        for key in frames.keys { XCTAssertNoThrow(try LinkCodec.decode(frame(key)), key) }
        XCTAssertEqual(try LinkCodec.decode(frame("future")).message, .unknown(type: "clipboard"))
        XCTAssertEqual(try LinkCodec.decode(frame("future")).v, 2)
        XCTAssertEqual(try LinkCodec.decode(frame("lock")).message, .lock)
        XCTAssertEqual(try LinkCodec.decode(frame("ack")).message, .ack(ok: true, error: nil))
        XCTAssertEqual(try LinkCodec.decode(frame("ackFailed")).message, .ack(ok: false, error: "unsupported"))
        XCTAssertEqual(try LinkCodec.decode(frame("unpair")).message, .unpair)
        XCTAssertEqual(try LinkCodec.decode(frame("burned")).message, .error(code: "code-burned", message: "Код сгорел — откройте «Связать с Mac» заново", attemptsLeft: 0))
        guard case .hello(let pc) = try LinkCodec.decode(frame("helloPc")).message else { return XCTFail("hello") }
        XCTAssertEqual(pc.caps, LinkPCCore.defaultCaps, "caps ПК: lock, clip-image, files, clip-text, open-url — без shutdown")
        XCTAssertEqual(try LinkCodec.decode(frame("auth")).message, .auth(sig: v("clientSig"), name: "MacBook Air"))
        XCTAssertEqual(try LinkCodec.decode(frame("ready")).message, .ready(name: "Рабочий ПК"))
        guard case .status(let s) = try LinkCodec.decode(frame("status")).message else { return XCTFail("status") }
        XCTAssertEqual(s.uptime, 11520)
        XCTAssertEqual(s.power, LinkPower(source: .unknown))
        XCTAssertEqual(try LinkCodec.decode(frame("shutdown")).message, .shutdown(force: false), "§6.8: shutdown снова команда — по \"power-ctl\"")
        XCTAssertEqual(try LinkCodec.decode(frame("clipSync")).message, .clipSync(on: true, secrets: false))
        XCTAssertEqual(try LinkCodec.decode(frame("clipText")).message, .clipText(text: "SELECT * FROM orders;\nпривет 👋"))
        XCTAssertEqual(try LinkCodec.decode(frame("clipTextBusy")).message, .ack(ok: false, error: "clipboard-busy"))
        XCTAssertEqual(try LinkCodec.decode(frame("openUrl")).message, .openURL(url: "https://example.com/orders/224?tab=files#diff"))
        XCTAssertEqual(try LinkCodec.decode(frame("openUrlBad")).message, .ack(ok: false, error: "bad-url"))
    }

    /// §6.3: поля ДБЖ из вектора; кадр старого вида (три поля) кодируется байт в байт как раньше.
    func testPowerFieldsFromVectorAndOldShapeUnchanged() throws {
        guard case .status(let s) = try LinkCodec.decode(frame("statusPower")).message else { return XCTFail("statusPower") }
        XCTAssertEqual(s.power, LinkPower(source: .battery, via: .nut, onBatterySec: 105))
        let old = LinkCodec.encode(.status(LinkStatus(name: "ПК", os: "W", uptime: 1, app: "A", version: "1")), id: "s")
        XCTAssertTrue(old.contains(#""power":{"minutesLeft":null,"percent":null,"source":"unknown"}"#), old)
        let full = LinkPower(source: .battery, percent: 40, minutesLeft: 6, via: .viewpower, onBatterySec: 30, low: true)
        let text = LinkCodec.encode(.status(LinkStatus(name: "ПК", os: "W", uptime: 1, app: "A", version: "1", power: full)), id: "s")
        guard case .status(let back) = try LinkCodec.decode(text).message else { return XCTFail("round trip") }
        XCTAssertEqual(back.power, full)
        // Незнакомые значения новых полей (будущий Share) — не ошибка, поле просто неизвестно.
        let future = #"{"v":1,"type":"status","id":"s","name":"ПК","power":{"source":"battery","via":"apc","shutdownBy":"bios"}}"#
        guard case .status(let f) = try LinkCodec.decode(future).message else { return XCTFail("future") }
        XCTAssertEqual(f.power, LinkPower(source: .battery))
    }

    /// Старый Share (ранние беты): `shutdown` в caps и поля выключения в `status` — Mac разбирает без ошибки и их не читает;
    /// `shutdown` в caps ранних бет Mac не читает (выключение — только по `"power-ctl"`, §6.8), свой `status` шлёт без полей выключения.
    func testOldShareShutdownFieldsAreIgnored() throws {
        let hello = #"{"v":1,"type":"hello","id":"h","role":"pc","app":"Mac Utils Share","version":"1","caps":["lock","clip-image","shutdown"],"pub":"p","nonce":"n","sig":"s"}"#
        guard case .hello(let h) = try LinkCodec.decode(hello).message else { return XCTFail("hello") }
        XCTAssertEqual(h.caps, ["lock", "clip-image", "shutdown"], "caps как есть; shutdown Mac просто не использует")
        let status = #"{"v":1,"type":"status","id":"s","name":"ПК","os":"W","uptime":5,"app":"Mac Utils Share","version":"1","power":{"source":"battery","percent":62,"minutesLeft":null,"via":"viewpower","onBatterySec":40,"low":false,"shutdownBy":"share","shutdownInSec":75,"shuttingDown":true}}"#
        guard case .status(let s) = try LinkCodec.decode(status).message else { return XCTFail("status") }
        XCTAssertEqual(s.power, LinkPower(source: .battery, percent: 62, via: .viewpower, onBatterySec: 40))
        let back = LinkCodec.encode(.status(s), id: "s")
        XCTAssertFalse(back.contains("shutdown") || back.contains("shuttingDown"), back)
        XCTAssertEqual(try LinkCodec.decode(#"{"v":1,"type":"shutdown","id":"c4"}"#).message, .shutdown(force: false), "без force — мягко")
    }

    func testCodecRoundTripAndMalformed() throws {
        let messages: [LinkMessage] = [
            .hello(LinkHello(role: "mac", app: "Mac Utils", version: "1.0.0", caps: ["x"], pub: "p", nonce: "n")),
            .auth(sig: "s", name: "Mac"), .pair(proof: "p", sig: "s", name: "Mac"), .paired(proof: "p"), .ready(name: "ПК"), .ping(t: 42), .pong(t: 42),
            .status(LinkStatus(name: "ПК", os: "Windows", uptime: 7, app: "Mac Utils Share", version: "1.0.0",
                               power: LinkPower(source: .battery, percent: 80, minutesLeft: 6))),
            .lock, .ack(ok: false, error: "x"), .unpair, .error(code: "bad-code", message: "m", attemptsLeft: 2),
        ]
        for m in messages {
            let decoded = try LinkCodec.decode(LinkCodec.encode(m, id: "i1"))
            XCTAssertEqual(decoded.message, m)
            XCTAssertEqual(decoded.id, "i1")
        }
        for bad in ["", "[]", "{\"v\":1}", "{\"type\":\"ping\"}", "{\"v\":true,\"type\":\"ping\"}", "{\"v\":1,\"type\":\"hello\"}", "не json"] {
            XCTAssertThrowsError(try LinkCodec.decode(bad), bad)
        }
        XCTAssertThrowsError(try LinkCodec.decode(String(repeating: " ", count: LinkWire.maxFrameBytes + 1)))
    }

    func testURLAndSigningDomain() {
        XCTAssertEqual(LinkWire.url(host: " 100.110.229.14 ")?.absoluteString, "ws://100.110.229.14:47130/mu-link")
        XCTAssertEqual(LinkWire.url(host: "fd7a:115c:a1e0::1")?.absoluteString, "ws://[fd7a:115c:a1e0::1]:47130/mu-link")
        XCTAssertEqual(LinkWire.url(host: "pc.tailnet.ts.net", port: 5)?.absoluteString, "ws://pc.tailnet.ts.net:5/mu-link")
        XCTAssertNil(LinkWire.url(host: ""))
        XCTAssertNil(LinkWire.url(host: "a/b"))
        XCTAssertEqual(LinkCrypto.fingerprint(v("macPub"))?.count, 19)
        XCTAssertEqual(LinkCrypto.newCode().count, 6)
    }

    func testPairDisplayNameHasNoDefaultCity() {
        XCTAssertEqual(LinkPair(host: "h", pcKey: "k", pcName: "").displayName, "ПК")
        XCTAssertEqual(LinkPair(host: "h", pcKey: "k", pcName: "Рабочий ПК").displayName, "Рабочий ПК")
        XCTAssertEqual(LinkPair(host: "h", pcKey: "k", pcName: "Рабочий ПК", customName: " Игровой ").displayName, "Игровой")
    }

    // MARK: - Сторона ПК без сети

    func testCodeBurnsAfterFiveWrongAttemptsWithoutTimeBlock() {
        let core = LinkPCCore(key: LinkKey(), name: "ПК", version: "1")
        let code = core.openPairing(code: "123456")
        let message = "mu-link/1\npair-mac\nx"
        let wrong = LinkCrypto.proof(code: "000000", message: message)
        XCTAssertEqual((1...4).map { _ in core.checkPair(proof: wrong, message: message) }, [4, 3, 2, 1].map { .badCode(attemptsLeft: $0) })
        XCTAssertEqual(core.checkPair(proof: wrong, message: message), .burned)
        XCTAssertEqual(core.checkPair(proof: LinkCrypto.proof(code: code, message: message), message: message), .closed, "верный код после сгорания не действует")
        // Новый код — сразу, без ожидания.
        let fresh = core.openPairing(code: "654321")
        XCTAssertEqual(core.checkPair(proof: LinkCrypto.proof(code: fresh, message: message), message: message), .ok)
        // Код живёт 2 минуты.
        _ = core.openPairing(now: Date(timeIntervalSinceNow: -121), code: "111111")
        XCTAssertEqual(core.checkPair(proof: LinkCrypto.proof(code: "111111", message: message), message: message), .closed)
    }

    func testRemoteCommandsOnlyFromPairedMacAfterReady() throws {
        let core = LinkPCCore(key: LinkKey(), name: "ПК", version: "1")
        let mac = LinkKey()
        var session = LinkPCSession(core: core)
        let nonce = LinkCrypto.newNonce()
        let hello = session.handle(LinkCodec.encode(.hello(LinkHello(role: "mac", app: "Mac Utils", version: "1", pub: mac.publicKey, nonce: nonce))))
        // Ответ hello — без имени ПК и без «знаю ли этот ключ» (§4).
        guard case .send(let reply)? = hello.first else { return XCTFail("нет hello") }
        let replyObject = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        XCTAssertNil(replyObject["name"]); XCTAssertNil(replyObject["paired"])
        // До ready — команда не выполняется.
        let early = session.handle(LinkCodec.encode(.lock, id: "c1"))
        XCTAssertEqual(core.lockCount, 0)
        guard case .send(let text)? = early.first, case .error("not-paired", _, _) = try LinkCodec.decode(text).message else {
            return XCTFail("ожидался not-paired: \(early)")
        }
        // Несвязанный Mac с верной подписью — отказ unknown-key.
        let auth = session.handle(LinkCodec.encode(.auth(sig: "x", name: "Mac")))
        XCTAssertTrue(auth.contains(.close(LinkWire.Close.auth)))
        XCTAssertEqual(core.lockCount, 0)
    }

    // MARK: - Клиент против двойника ПК (127.0.0.1)

    private func makeTwin() throws -> LinkTwinServer {
        let twin = LinkTwinServer(core: LinkPCCore(key: LinkKey(), name: "Рабочий ПК", version: "1.3.0"))
        try twin.start()
        addTeardownBlock { twin.stop() }
        return twin
    }

    private func makeClient(_ twin: LinkTwinServer, key: LinkSigner = LinkKey(), storage: LinkPairStorage = MemoryLinkPairStorage(),
                            delays: [TimeInterval] = [0.1, 0.2, 0.3], ping: TimeInterval = 0.2, silence: TimeInterval = 1) -> LinkClient {
        let client = LinkClient(signer: key, storage: storage, appVersion: "1.0.0", macName: "Тестовый Mac", port: twin.port,
                                retryDelays: delays, pingInterval: ping, silenceTimeout: silence, handshakeTimeout: 2,
                                commandTimeout: 0.5, pairingNetwork: nil, log: { _ in })
        addTeardownBlock { client.stop() }
        client.start()
        return client
    }

    /// Ждать условие на главной очереди (там меняются `@Published`).
    @MainActor
    private func wait(_ seconds: TimeInterval = 5, _ what: String, _ condition: @MainActor () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), what)
    }

    private func isOnline(_ c: LinkClient) -> Bool { if case .online = c.state { return true }; return false }

    @MainActor
    func testPairPingStatusLockAndReconnectAfterPCComesBack() async throws {
        let twin = try makeTwin()
        let storage = MemoryLinkPairStorage()
        let client = makeClient(twin, storage: storage)
        XCTAssertEqual(client.state, .notPaired)

        let wrong = await client.pair(host: "127.0.0.1", code: twin.core.openPairing(code: "222222") == "222222" ? "333333" : "222222")
        XCTAssertEqual(wrong, .badCode(attemptsLeft: 4))
        XCTAssertNil(storage.load(), "неверный код ничего не сохраняет")

        let outcome = await client.pair(host: "127.0.0.1", code: "222222")
        XCTAssertEqual(outcome, .paired(pcName: "Рабочий ПК"))
        XCTAssertEqual(storage.load()?.pcKey, twin.core.key.publicKey)
        XCTAssertEqual(storage.load()?.pcName, "Рабочий ПК", "имя ПК — из ready")
        XCTAssertEqual(Array(twin.core.knownMacs.values), ["Тестовый Mac"], "имя Mac — из pair")

        await wait(3, "на связи") { isOnline(client) }
        await wait(3, "status") { client.status?.name == "Рабочий ПК" }
        await wait(3, "пинг измерен") { if case .online(let p?) = client.state { return p >= 0 }; return false }

        let r1 = await client.lock()
        XCTAssertEqual(r1, .done)
        XCTAssertEqual(twin.core.lockCount, 1)
        twin.core.lockError = "access-denied"
        let r2 = await client.lock()
        XCTAssertEqual(r2, .failed("access-denied"))
        twin.core.lockError = nil

        // ПК «выключили» и включили на том же порту — связь поднимается сама.
        let port = twin.port
        let before = twin.readyCount
        twin.stop()
        await wait(5, "обрыв замечен") { if case .offline(.unreachable, _) = client.state { return true }; return false }
        // Имя — из hello.app двойника (он «Mac Utils Share», как ПК до 1.4), не из кода Mac.
        XCTAssertEqual(client.state.text.hasPrefix("Mac Utils Share на ПК не отвечает: брандмауэр или Norton"), true)
        try twin.start(port: port)
        await wait(10, "переподключение") { isOnline(client) && twin.readyCount > before }
        let r3 = await client.lock()
        XCTAssertEqual(r3, .done, "после переподключения команды снова идут")
    }

    /// Ревью #236: Mac Utils перезапустили при открытом стриме — после ready ПК получает «выкл», а не ждёт.
    @MainActor
    func testClipSyncOffIsSentAfterEveryReady() async throws {
        let twin = try makeTwin()
        let client = makeClient(twin)
        _ = twin.core.openPairing(code: "727272")
        _ = await client.pair(host: "127.0.0.1", code: "727272")
        await wait(3, "на связи") { isOnline(client) }
        await wait(3, "clip-sync выкл после ready") { twin.core.clipSync != nil }
        XCTAssertEqual(twin.core.clipSync?.on, false)
    }

    /// Общий буфер (§6.4): clip-sync после ready, текст Mac → ПК, текст и картинка ПК → Mac с ack, выключено — off,
    /// битая картинка — bad-image, старый Share без clip-text — ни clip-sync, ни текста.
    @MainActor
    func testClipboardBothWays() async throws {
        let twin = try makeTwin()
        let client = makeClient(twin)
        final class Got: @unchecked Sendable { var texts: [String] = []; var images: [Data] = [] }
        let got = Got()
        client.setClipSync(on: true, secrets: false)
        _ = twin.core.openPairing(code: "717171")
        _ = await client.pair(host: "127.0.0.1", code: "717171")
        await wait(3, "на связи") { isOnline(client) }
        await wait(3, "clip-sync после ready") { twin.core.clipSync?.on == true }
        XCTAssertTrue(client.canSyncClipboard)
        XCTAssertEqual(twin.core.clipSync?.secrets, false)

        let r1 = await client.sendClipText("с Mac")
        XCTAssertEqual(r1, .done)
        XCTAssertEqual(twin.core.clipTexts, ["с Mac"])
        let big = await client.sendClipText(String(repeating: "a", count: LinkClipImage.maxTextBytes + 1))
        XCTAssertEqual(big, .failed("too-large"), "больше 512 КиБ — не уходит")

        // Обработчика нет (буфер выключен на Mac) — ПК получает off.
        let offID = twin.pushClipText("рано")
        await wait(3, "ack off") { twin.core.macAcks[offID] != nil }
        XCTAssertEqual(twin.core.macAcks[offID], .some("off"))

        client.onClipText = { text, reply in got.texts.append(text); reply(nil) }
        client.onClipImage = { png, reply in got.images.append(png); reply(nil) }
        let textID = twin.pushClipText("с ПК")
        await wait(3, "ack текста") { twin.core.macAcks[textID] != nil }
        XCTAssertEqual(twin.core.macAcks[textID], .some(nil))
        XCTAssertEqual(got.texts, ["с ПК"])

        var png = Data(LinkClipImage.pngSignature)
        png.append(Data(repeating: 7, count: 300 * 1024))
        let imageID = twin.pushClipImage(png)
        await wait(5, "ack картинки") { twin.core.macAcks[imageID] != nil }
        XCTAssertEqual(twin.core.macAcks[imageID], .some(nil))
        XCTAssertEqual(got.images, [png], "две части по 256 КиБ собраны по порядку")
        let badID = twin.pushClipImage(png, sha256: String(repeating: "0", count: 64))
        await wait(5, "ack битой картинки") { twin.core.macAcks[badID] != nil }
        XCTAssertEqual(twin.core.macAcks[badID], .some("bad-image"))

        client.setClipSync(on: false, secrets: false)
        await wait(3, "clip-sync off") { twin.core.clipSync?.on == false }

        // Старый Share: нет clip-text в caps.
        let old = try makeTwin()
        old.core.caps = [LinkWire.Cap.lock, LinkWire.Cap.clipImage, "shutdown"]
        let oldClient = makeClient(old)
        oldClient.setClipSync(on: true, secrets: false)
        _ = old.core.openPairing(code: "818181")
        _ = await oldClient.pair(host: "127.0.0.1", code: "818181")
        await wait(3, "на связи") { isOnline(oldClient) }
        XCTAssertFalse(oldClient.canSyncClipboard)
        let r2 = await oldClient.sendClipText("x")
        XCTAssertEqual(r2, .unsupported)
        XCTAssertNil(old.core.clipSync, "clip-sync старому Share не уходит")
    }

    /// Ссылки (§6.5): open-url с ack; ПК сам отклоняет не http/https; старый Share без cap — «не умеет».
    @MainActor
    func testOpenURL() async throws {
        let twin = try makeTwin()
        let client = makeClient(twin)
        _ = twin.core.openPairing(code: "919191")
        _ = await client.pair(host: "127.0.0.1", code: "919191")
        await wait(3, "на связи") { isOnline(client) }
        XCTAssertTrue(client.canOpenURL)
        let r1 = await client.openURL("https://github.com/x")
        XCTAssertEqual(r1, .done)
        XCTAssertEqual(twin.core.openedURLs, ["https://github.com/x"])
        let r2 = await client.openURL("file:///C:/Windows/System32/cmd.exe")
        XCTAssertEqual(r2, .failed("bad-url"), "ПК проверяет сам, даже если Mac пропустил")
        XCTAssertEqual(twin.core.openedURLs.count, 1)

        let old = try makeTwin()
        old.core.caps = [LinkWire.Cap.lock, LinkWire.Cap.clipImage]
        let oldClient = makeClient(old)
        _ = old.core.openPairing(code: "929292")
        _ = await oldClient.pair(host: "127.0.0.1", code: "929292")
        await wait(3, "на связи") { isOnline(oldClient) }
        XCTAssertFalse(oldClient.canOpenURL)
        let r3 = await oldClient.openURL("https://github.com/x")
        XCTAssertEqual(r3, .unsupported)
    }

    /// ДБЖ (§6.3) — только чтение: `power` из `status` доходит до Mac; старый Share с `shutdown` в caps — на связи как обычно.
    @MainActor
    func testPowerStatusAndOldShareWithShutdownCap() async throws {
        let twin = try makeTwin()
        XCTAssertFalse(twin.core.caps.contains("shutdown"), "двойник — как новый Share")
        twin.core.caps.append("shutdown")
        twin.core.power = LinkPower(source: .battery, percent: 55, via: .viewpower, onBatterySec: 20)
        let client = makeClient(twin)
        _ = twin.core.openPairing(code: "515151")
        let outcome = await client.pair(host: "127.0.0.1", code: "515151")
        XCTAssertEqual(outcome, .paired(pcName: "Рабочий ПК"))
        await wait(3, "на связи") { isOnline(client) }
        await wait(3, "status с ДБЖ") { client.status?.power == LinkPower(source: .battery, percent: 55, via: .viewpower, onBatterySec: 20) }
        XCTAssertTrue(client.capabilities.contains("shutdown"), "caps как прислал ПК — Mac их просто не использует")
        let r = await client.lock()
        XCTAssertEqual(r, .done, "остальные команды работают")
    }

    /// Двойник ПК — как новый Share: на `shutdown` от связанного Mac — `ack` `ok: false` `unsupported`, без связи — `not-paired`.
    func testTwinAnswersShutdownUnsupported() throws {
        let core = LinkPCCore(key: LinkKey(), name: "ПК", version: "1")
        core.speaks = 1
        let mac = LinkKey()
        var session = LinkPCSession(core: core)
        let shutdown = LinkCodec.encode(LinkFrame(id: "c4", message: .unknown(type: "shutdown")))
        XCTAssertEqual(shutdown, #"{"id":"c4","type":"shutdown","v":1}"#)
        let nonce = LinkCrypto.newNonce()
        let hello = session.handle(LinkCodec.encode(.hello(LinkHello(role: "mac", app: "Mac Utils", version: "1", pub: mac.publicKey, nonce: nonce))))
        guard case .send(let reply)? = hello.first, case .hello(let pc) = try LinkCodec.decode(reply).message else { return XCTFail("нет hello") }
        XCTAssertFalse(pc.caps.contains("shutdown"))
        guard case .send(let early)? = session.handle(shutdown).first,
              case .error("not-paired", _, _) = try LinkCodec.decode(early).message else { return XCTFail("до ready — not-paired") }
        let code = core.openPairing()
        let pairMessage = LinkCrypto.message(.pairMac, macPub: mac.publicKey, pcPub: pc.pub, clientNonce: nonce, serverNonce: pc.nonce)
        let clientMessage = LinkCrypto.message(.client, macPub: mac.publicKey, pcPub: pc.pub, clientNonce: nonce, serverNonce: pc.nonce)
        _ = session.handle(LinkCodec.encode(.pair(proof: LinkCrypto.proof(code: code, message: pairMessage), sig: mac.sign(link: clientMessage), name: "Mac")))
        XCTAssertTrue(session.isReady)
        guard case .send(let ack)? = session.handle(shutdown).first else { return XCTFail("нет ответа") }
        let frame = try LinkCodec.decode(ack)
        XCTAssertEqual(frame.id, "c4")
        XCTAssertEqual(frame.message, .ack(ok: false, error: "unsupported"))
    }

    @MainActor
    func testStrangerAndOtherPCAreRefused() async throws {
        let twin = try makeTwin()
        // Чужой Mac с «парой» к этому ПК: ПК его не знает → отказ без повторов.
        let stranger = makeClient(twin, storage: MemoryLinkPairStorage(LinkPair(host: "127.0.0.1", pcKey: twin.core.key.publicKey, pcName: "ПК")))
        await wait(5, "чужой отклонён") { stranger.state == .offline(.forgotten, retryIn: nil) }
        XCTAssertEqual(twin.readyCount, 0)
        let r4 = await stranger.lock()
        XCTAssertEqual(r4, .notConnected)
        XCTAssertEqual(twin.core.lockCount, 0, "команда от несвязанного не выполнена")

        // По адресу отвечает ПК с другим ключом — «другой ПК», повторы продолжаются.
        let other = makeClient(twin, storage: MemoryLinkPairStorage(LinkPair(host: "127.0.0.1", pcKey: LinkKey().publicKey, pcName: "ПК")))
        await wait(5, "другой ПК") { if case .offline(.otherPC, let retry) = other.state { return retry != nil }; return false }
    }

    @MainActor
    func testFiveWrongCodesBurnTheCode() async throws {
        let twin = try makeTwin()
        let client = makeClient(twin)
        twin.core.maxAttemptsPerAddress = .max // адрес у тестов один; предел на адрес — в LinkV2Tests
        let code = twin.core.openPairing(code: "424242")
        var results: [LinkClient.PairOutcome] = []
        for _ in 1...5 { results.append(await client.pair(host: "127.0.0.1", code: "000000")) }
        XCTAssertEqual(results, [4, 3, 2, 1].map { .badCode(attemptsLeft: $0) } + [.codeBurned])
        let r5 = await client.pair(host: "127.0.0.1", code: code)
        XCTAssertEqual(r5, .codeBurned)
        XCTAssertEqual(client.state, .notPaired)
    }

    @MainActor
    func testUnpairFromEitherSide() async throws {
        let twin = try makeTwin()
        let storage = MemoryLinkPairStorage()
        let client = makeClient(twin, storage: storage)
        _ = twin.core.openPairing(code: "135790")
        let r6 = await client.pair(host: "127.0.0.1", code: "135790")
        XCTAssertEqual(r6, .paired(pcName: "Рабочий ПК"))
        await wait(3, "на связи") { isOnline(client) }

        // Mac отвязывает: ПК забывает этот Mac.
        client.forget()
        await wait(3, "ПК забыл Mac") { twin.core.knownMacs.isEmpty }
        XCTAssertNil(storage.load())
        XCTAssertEqual(client.state, .notPaired)

        // Снова связать, затем отвязать на ПК: Mac стирает пару, без повторов.
        _ = twin.core.openPairing(code: "246802")
        let r7 = await client.pair(host: "127.0.0.1", code: "246802")
        XCTAssertEqual(r7, .paired(pcName: "Рабочий ПК"))
        await wait(3, "на связи") { isOnline(client) }
        let mac = try XCTUnwrap(twin.core.knownMacs.keys.first)
        twin.unpair(mac)
        await wait(3, "Mac забыл пару") { client.state == .notPaired && client.pair == nil }
        XCTAssertNil(storage.load())
    }

    @MainActor
    func testSilenceTriggersReconnectAndRenameIsLocal() async throws {
        let twin = try makeTwin()
        let storage = MemoryLinkPairStorage()
        let client = makeClient(twin, storage: storage)
        _ = twin.core.openPairing(code: "112233")
        _ = await client.pair(host: "127.0.0.1", code: "112233")
        await wait(3, "на связи") { isOnline(client) }

        client.rename("Игровой ПК")
        await wait(2, "имя") { client.pair?.displayName == "Игровой ПК" }
        XCTAssertEqual(storage.load()?.pcName, "Рабочий ПК", "имя от ПК не меняется")

        // ПК перестал отвечать на ping: через тишину Mac переподключается.
        twin.answersPing = false
        let before = twin.readyCount
        await wait(6, "переподключение после тишины") { twin.readyCount > before }
        twin.answersPing = true
        await wait(3, "снова на связи") { isOnline(client) }
        XCTAssertEqual(client.pair?.displayName, "Игровой ПК", "своё имя пережило переподключение")
    }

    @MainActor
    func testSelfTestPassesAllSteps() async {
        var lines: [String] = []
        let steps = await LinkSelfTest.run(signer: LinkKey(), appVersion: "1.0.0", macName: "Тестовый Mac",
                                           log: { lines.append($0) }, timeScale: 0.05)
        XCTAssertGreaterThanOrEqual(steps.count, 9)
        for step in steps { XCTAssertTrue(step.ok, "\(step.name): \(step.detail)") }
        XCTAssertTrue(lines.contains { $0.contains("итог — всё в порядке") }, lines.joined(separator: "\n"))
    }

    @MainActor
    func testRepairingKeepsPairUntilNewOneExists() async throws {
        let old = try makeTwin()
        let storage = MemoryLinkPairStorage()
        let client = makeClient(old, storage: storage)
        _ = old.core.openPairing(code: "101010")
        let first = await client.pair(host: "127.0.0.1", code: "101010")
        XCTAssertEqual(first, .paired(pcName: "Рабочий ПК"))
        await wait(3, "на связи") { isOnline(client) }
        XCTAssertEqual(old.core.knownMacs.count, 1)

        // Неверный код: пара и на Mac, и на ПК прежняя, связь возвращается сама.
        let pair = storage.load()
        _ = old.core.openPairing(code: "202020")
        let again = await client.pair(host: "127.0.0.1", code: "000000")
        XCTAssertEqual(again, .badCode(attemptsLeft: 4))
        XCTAssertEqual(storage.load(), pair)
        XCTAssertEqual(old.core.knownMacs.count, 1)
        await wait(3, "снова на связи") { isOnline(client) }

        // Верный код, тот же ПК и тот же ключ Mac: `unpair` по прежней связи стёр бы новую запись.
        let right = await client.pair(host: "127.0.0.1", code: "202020")
        XCTAssertEqual(right, .paired(pcName: "Рабочий ПК"))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(old.core.knownMacs.count, 1)
        XCTAssertTrue(isOnline(client))
    }

    /// Имени ПК и признака «знаю ли этот ключ» в hello нет вовсе (§4): их получит только проверенный Mac.
    func testPCHelloCarriesNoNameOrPairedFlag() throws {
        let pc = try LinkCodec.decode(frame("helloPc"))
        guard case .hello(let h) = pc.message else { return XCTFail("hello") }
        let mirror = Mirror(reflecting: h).children.compactMap(\.label)
        XCTAssertFalse(mirror.contains("name"))
        XCTAssertFalse(mirror.contains("paired"))
    }

    // MARK: - Картинка в буфер ПК (§6.2)

    /// «PNG» для протокола: подпись PNG, метка и нули (двойник проверяет подпись и sha256, не декодирует).
    private func fakePNG(_ size: Int, tag: UInt8 = 0) -> Data {
        var d = Data(count: size)
        d.replaceSubrange(0..<8, with: LinkClipImage.pngSignature)
        if size > 8 { d[8] = tag }
        if size > 9 { d[size - 1] = tag }
        return d
    }

    func testChunkHeaderMatchesVectorsAndRoundTrips() throws {
        let vec = try XCTUnwrap(Self.vectors["chunk"] as? [String: Any])
        let transfer = try XCTUnwrap(UUID(uuidString: vec["transfer"] as? String ?? ""))
        let payload = Data((vec["payloadHex"] as? String ?? "").hexBytes)
        let chunk = LinkChunk(kind: .clipImage, transfer: transfer, offset: UInt64(vec["offset"] as? Int ?? -1), data: payload)
        XCTAssertEqual(chunk.encoded.hex, vec["frameHex"] as? String, "заголовок совпадает с Windows байт в байт")
        XCTAssertEqual(LinkChunk(chunk.encoded), chunk)
        XCTAssertNil(LinkChunk(Data([0x4D, 0x4C, 2, 2])), "короткий")
        XCTAssertNil(LinkChunk(Data([0x00] + chunk.encoded.dropFirst())), "чужая подпись")
        // Нарезка: по 256 КиБ, по порядку.
        let parts = LinkChunk.split(fakePNG(600_000), kind: .clipImage, transfer: transfer)
        XCTAssertEqual(parts.map(\.offset), [0, 262_144, 524_288])
        XCTAssertEqual(parts.map(\.data.count), [262_144, 262_144, 75_712])
        XCTAssertEqual(try LinkCodec.decode(frame("clipImage")).message,
                       .clipImage(transfer: vec["transfer"] as? String ?? "", size: 1234, sha256: String(repeating: "ab", count: 32), width: 1920, height: 1080))
    }

    func testClipImageLimitsAndTexts() {
        XCTAssertNil(LinkClipImage.problem(png: fakePNG(100), width: 1920, height: 1080))
        XCTAssertEqual(LinkClipImage.problem(png: Data([1, 2, 3]), width: 10, height: 10), "bad-image")
        XCTAssertEqual(LinkClipImage.problem(png: fakePNG(100), width: 16_385, height: 10), "too-large")
        XCTAssertEqual(LinkClipImage.problem(png: fakePNG(LinkClipImage.maxBytes + 1), width: 10, height: 10), "too-large")
        XCTAssertNil(LinkClient.CommandResult.done.clipImageProblem)
        XCTAssertEqual(LinkClient.CommandResult.notConnected.clipImageProblem, "Нет связи с ПК — снимок только в буфере Mac")
        XCTAssertTrue(LinkClient.CommandResult.failed("clipboard-busy").clipImageProblem?.contains("Буфер ПК занят") == true)
        // Настоящий снимок кодируется в PNG.
        let ctx = CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let png = LinkClipImage.png(from: ctx.makeImage()!)
        XCTAssertTrue(png.map(LinkClipImage.isPNG) == true)
    }

    @MainActor
    private func pairedClient(_ twin: LinkTwinServer, clipAck: TimeInterval = 1, clipWindow: TimeInterval = 5) async -> LinkClient {
        let client = LinkClient(signer: LinkKey(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Тестовый Mac",
                                port: twin.port, retryDelays: [0.1, 0.2], pingInterval: 0.2, silenceTimeout: 1, handshakeTimeout: 2,
                                commandTimeout: 0.5, clipAckTimeout: clipAck, clipRetryWindow: clipWindow, pairingNetwork: nil, log: { _ in })
        addTeardownBlock { client.stop() }
        client.start()
        _ = twin.core.openPairing(code: "777777")
        _ = await client.pair(host: "127.0.0.1", code: "777777")
        await wait(3, "на связи") { isOnline(client) }
        return client
    }

    /// Имя приложения на ПК для текстов Mac — из hello.app, только после проверки подписи (ready); до связи — «MU Station».
    @MainActor
    func testPCAppNameComesFromHelloAfterReady() async throws {
        PCAppName.reset()
        defer { PCAppName.reset() }
        XCTAssertEqual(PCAppName.current, "MU Station", "до связи — запасное имя")
        PCAppName.update("   ")
        PCAppName.update(String(repeating: "x", count: 41))
        PCAppName.update("MU\u{0007}Station")
        XCTAssertEqual(PCAppName.current, "MU Station", "пустое, длинное, с управляющими символами — не берём")
        let twin = try makeTwin()
        _ = await pairedClient(twin)
        XCTAssertEqual(PCAppName.current, "Mac Utils Share", "двойник называет себя как ПК до 1.4")
    }

    @MainActor
    func testClipImageDeliveredInChunksWithAck() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        XCTAssertTrue(client.canSendClipImage)
        let png = fakePNG(700_000)
        let r1 = await client.sendClipImage(png: png, width: 2560, height: 1664)
        XCTAssertEqual(r1, .done)
        XCTAssertEqual(twin.core.clipboardImage, png, "собрано байт в байт")
        // Ошибка записи в буфер на ПК — ack ok:false с причиной.
        twin.core.clipError = "clipboard-busy"
        let r2 = await client.sendClipImage(png: fakePNG(1000), width: 10, height: 10)
        XCTAssertEqual(r2, .failed("clipboard-busy"))
        // Слишком большая — отказ на Mac, на ПК ничего не уходит.
        twin.core.clipError = nil
        let r3 = await client.sendClipImage(png: fakePNG(100), width: 20_000, height: 10)
        XCTAssertEqual(r3, .failed("too-large"))
        XCTAssertEqual(twin.core.clipCount, 1)
    }

    @MainActor
    func testClipImageNoAnswerAndOldPC() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin, clipAck: 0.4)
        twin.core.ignoresClip = true
        let r1 = await client.sendClipImage(png: fakePNG(5000), width: 10, height: 10)
        XCTAssertEqual(r1, .noAnswer, "нет ack за отведённое время")

        // ПК без clip-image (старый Share): Mac не шлёт и говорит честно.
        let old = try makeTwin()
        old.core.caps = [LinkWire.Cap.lock]
        let oldClient = await pairedClient(old)
        XCTAssertFalse(oldClient.canSendClipImage)
        let r2 = await oldClient.sendClipImage(png: fakePNG(100), width: 10, height: 10)
        XCTAssertEqual(r2, .unsupported)
    }

    @MainActor
    func testClipImageRetriedOnceAfterReconnect() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        let port = twin.port
        twin.stop()
        await wait(5, "обрыв") { if case .offline = client.state { return true }; return false }
        XCTAssertFalse(client.canSendClipImage)
        let png = fakePNG(300_000)
        let pending = Task { @MainActor in await client.sendClipImage(png: png, width: 100, height: 100) }
        try await Task.sleep(nanoseconds: 300_000_000)
        try twin.start(port: port)
        let r = await pending.value
        XCTAssertEqual(r, .done, "после переподключения снимок доставлен")
        XCTAssertEqual(twin.core.clipboardImage, png)
    }

    /// Ответы на картинки: каждый вызов — ровно один ответ (иначе висит `Task` с PNG в памяти).
    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String: [LinkClient.CommandResult]] = [:]
        func add(_ key: String, _ r: LinkClient.CommandResult) { lock.withLock { items[key, default: []].append(r) } }
        subscript(key: String) -> [LinkClient.CommandResult] { lock.withLock { items[key] ?? [] } }
    }

    @MainActor
    func testClipImageRetriedOnceAfterDropMidTransfer() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        // Обрыв на втором куске из четырёх — повтор после переподключения, картинка целиком.
        twin.dropAtChunk = 2
        let png = fakePNG(1_000_000, tag: 7)
        let r = await client.sendClipImage(png: png, width: 100, height: 100)
        XCTAssertEqual(r, .done)
        XCTAssertEqual(twin.core.clipboardImage, png)
        XCTAssertEqual(twin.core.clipStarts, 2, "первая попытка и один повтор")
        XCTAssertEqual(twin.core.clipCount, 1)
    }

    @MainActor
    func testClipImageNoSecondRetry() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        // Рвётся и первая попытка, и повтор: второго повтора нет.
        twin.dropAtChunk = 2
        twin.dropsLeft = 2
        let r = await client.sendClipImage(png: fakePNG(1_000_000), width: 100, height: 100)
        XCTAssertEqual(r, .notConnected)
        XCTAssertEqual(twin.core.clipStarts, 2)
        await wait(3, "снова на связи") { isOnline(client) }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(twin.core.clipStarts, 2, "после ответа больше не шлёт")
        XCTAssertNil(twin.core.clipboardImage)
    }

    @MainActor
    func testClipImageGivesUpAfterRetryWindow() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin, clipWindow: 0.6)
        let port = twin.port
        twin.stop()
        await wait(5, "обрыв") { if case .offline = client.state { return true }; return false }
        let started = Date()
        let r = await client.sendClipImage(png: fakePNG(1000), width: 10, height: 10)
        XCTAssertEqual(r, .notConnected)
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.4, "ждал окна повтора")
        // ПК вернулся после окна — старый снимок не уходит.
        try twin.start(port: port)
        await wait(5, "снова на связи") { isOnline(client) }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(twin.core.clipStarts, 0)
    }

    @MainActor
    func testNewerShotSupersedesInFlightOneAndLatestArrivesAfterDrop() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin, clipAck: 3)
        let answers = Answers()
        let now = Date()
        let old = fakePNG(600_000, tag: 1), new = fakePNG(600_000, tag: 2), older = fakePNG(1000, tag: 3)
        // ПК молчит: первая картинка отправлена и ждёт ack, когда приходит вторая.
        twin.core.ignoresClip = true
        client.sendClipImage(png: old, width: 10, height: 10, takenAt: now.addingTimeInterval(-1)) { answers.add("old", $0) }
        await wait(3, "первая ушла") { twin.core.clipStarts == 1 }
        client.sendClipImage(png: new, width: 10, height: 10, takenAt: now) { answers.add("new", $0) }
        await wait(3, "первая вытеснена") { answers["old"] == [.superseded] }
        // Снятая раньше, но пришедшая позже (кодирование PNG медленнее) — сразу вытеснена.
        client.sendClipImage(png: older, width: 10, height: 10, takenAt: now.addingTimeInterval(-0.5)) { answers.add("older", $0) }
        await wait(3, "запоздавшая вытеснена") { answers["older"] == [.superseded] }
        await wait(3, "вторая ушла") { twin.core.clipStarts == 2 }
        // Обрыв, ПК снова отвечает: доставлена последняя.
        twin.core.ignoresClip = false
        twin.dropConnections()
        await wait(5, "последняя доставлена") { answers["new"] == [.done] }
        XCTAssertEqual(twin.core.clipboardImage, new)
        XCTAssertEqual(twin.core.clipCount, 1)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(answers["old"], [.superseded], "ровно один ответ")
        XCTAssertEqual(answers["older"], [.superseded])
        XCTAssertEqual(answers["new"], [.done])
        XCTAssertNil(LinkClient.CommandResult.superseded.clipImageProblem, "вытеснение — без тоста")
    }

    @MainActor
    func testWaitingShotDoesNotGoToAnotherPCAfterForgetOrRepair() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        let answers = Answers()
        twin.stop()
        await wait(5, "обрыв") { if case .offline = client.state { return true }; return false }
        // Ждёт переподключения — и пару забыли.
        client.sendClipImage(png: fakePNG(1000, tag: 1), width: 10, height: 10) { answers.add("forget", $0) }
        try await Task.sleep(nanoseconds: 200_000_000)
        client.forget()
        await wait(2, "ответ сразу после отвязки") { answers["forget"] == [.notConnected] }

        // Связали снова, ПК пропал, снимок ждёт — и Mac связывают с другим ПК (тот же адрес).
        let port = twin.port
        try twin.start(port: port)
        _ = twin.core.openPairing(code: "777777")
        let again = await client.pair(host: "127.0.0.1", code: "777777")
        XCTAssertEqual(again, .paired(pcName: "Рабочий ПК"))
        twin.stop()
        await wait(5, "обрыв") { if case .offline = client.state { return true }; return false }
        client.sendClipImage(png: fakePNG(1000, tag: 2), width: 10, height: 10) { answers.add("repair", $0) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let other = LinkTwinServer(core: LinkPCCore(key: LinkKey(), name: "Другой ПК", version: "1.3.0"))
        try other.start(port: port)
        addTeardownBlock { other.stop() }
        _ = other.core.openPairing(code: "888888")
        let paired = await client.pair(host: "127.0.0.1", code: "888888")
        XCTAssertEqual(paired, .paired(pcName: "Другой ПК"))
        XCTAssertEqual(answers["repair"], [.notConnected], "ответ — при новом связывании")
        await wait(3, "на связи с другим ПК") { isOnline(client) }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(other.core.clipStarts, 0, "снимок прежнему ПК новому не ушёл")
        XCTAssertEqual(answers["forget"], [.notConnected])
        XCTAssertEqual(answers["repair"], [.notConnected])
    }
}


// MARK: - Файлы Mac → ПК (§7)

extension MULinkTests {
    func testFileFramesMatchVectors() throws {
        let vec = try XCTUnwrap(Self.vectorsForFiles["chunkFile"] as? [String: Any])
        let transfer = try XCTUnwrap(UUID(uuidString: vec["transfer"] as? String ?? ""))
        let payload = Data((vec["payloadHex"] as? String ?? "").hexBytes)
        let chunk = LinkChunk(kind: .file, transfer: transfer, offset: 0, data: payload)
        XCTAssertEqual(chunk.encoded.hex, vec["frameHex"] as? String, "кусок файла — вид 1, как на Windows")
        XCTAssertEqual(LinkClipImage.sha256Hex(payload), vec["sha256"] as? String)
        let frames = try XCTUnwrap(Self.vectorsForFiles["frames"] as? [String: Any])
        func decode(_ key: String) throws -> LinkMessage {
            try LinkCodec.decode(String(decoding: try JSONSerialization.data(withJSONObject: XCTUnwrap(frames[key])), as: UTF8.self)).message
        }
        let file = "6ba7b810-9dad-11d1-80b4-00c04fd430c8"
        XCTAssertEqual(try decode("fileOffer"), .fileOffer(file: file, name: "Отчёты/март.xlsx", size: 19, sha256: vec["sha256"] as? String ?? "",
                                                          mime: nil, batch: "6ba7b811-9dad-11d1-80b4-00c04fd430c8", batchSize: 19))
        XCTAssertEqual(try decode("fileAccept"), .fileAccept(file: file, offset: 0, name: "Отчёты/март.xlsx"))
        XCTAssertEqual(try decode("fileAck"), .fileAck(file: file, offset: 19))
        XCTAssertEqual(try decode("fileDone"), .fileDone(file: file, name: "Отчёты/март (2).xlsx"))
        XCTAssertEqual(try decode("fileCancel"), .fileCancel(file: file, reason: "no-space"))
        XCTAssertEqual(try decode("fileCancelKey"), .fileCancel(file: file, reason: "cancelled", sha256: vec["sha256"] as? String, size: 19))
        for m in [LinkMessage.fileOffer(file: file, name: "a/b.txt", size: 5_000_000_000, sha256: "ab", mime: "text/plain", batch: "x", batchSize: 6_000_000_000),
                  .fileAccept(file: file, offset: 4_294_967_296, name: nil), .fileAck(file: file, offset: 1), .fileDone(file: file, name: nil),
                  .fileCancel(file: file, reason: "cancelled")] {
            XCTAssertEqual(try LinkCodec.decode(LinkCodec.encode(m)).message, m, "больше 4 ГБ — без потерь")
        }
    }

    private static var vectorsForFiles: [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/mu-link/vectors.json")
        return ((try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any]) ?? [:]
    }

    /// Временная папка с файлами (удаляется после теста).
    private func makeFiles(_ files: [String: Data]) throws -> [LinkFileSender.Item] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mu-link-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return try files.keys.sorted().map { name in
            let url = dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "_"))
            try XCTUnwrap(files[name]).write(to: url)
            return LinkFileSender.Item(url: url, name: name, size: files[name]!.count)
        }
    }

    /// Данные «файла»: метка и повторяющийся узор (без побайтового random — быстро).
    private func blob(_ size: Int, tag: UInt8) -> Data {
        var bytes = [UInt8](repeating: 0, count: size)
        for i in stride(from: 0, to: size, by: 4096) { bytes[i] = UInt8(truncatingIfNeeded: i / 4096) &+ tag }
        return Data(bytes)
    }

    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [LinkFileSender.Event] = []
        func add(_ e: LinkFileSender.Event) { lock.withLock { list.append(e) } }
        var all: [LinkFileSender.Event] { lock.withLock { list } }
        var result: LinkFileSender.Result? {
            for case .finished(let r) in all { return r }
            return nil
        }
    }

    @MainActor
    func testFilesDeliveredWithFolderNamesAndCollision() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        let files = ["Отчёты/март.xlsx": blob(700_000, tag: 1), "заметки.txt": Data("привет".utf8), "пусто.txt": Data()]
        let items = try makeFiles(files)
        let events = Events()
        XCTAssertTrue(client.files.send(items) { events.add($0) })
        XCTAssertFalse(client.files.send(items) { _ in }, "один пакет за раз")
        await wait(10, "пакет доставлен") { events.result != nil }
        guard case .done(let names, let skipped)? = events.result else { return XCTFail("\(String(describing: events.result))") }
        XCTAssertEqual(Set(names), Set(files.keys))
        XCTAssertEqual(skipped, [])
        for (name, data) in files { XCTAssertEqual(twin.core.receivedFiles[name], data, name) }
        // Прогресс растёт и доходит до конца.
        let progress = events.all.compactMap { e -> Int? in if case .progress(let b, _, _) = e { return b }; return nil }
        XCTAssertEqual(progress, progress.sorted())
        XCTAssertEqual(progress.last, files.values.reduce(0) { $0 + $1.count })
        // То же имя ещё раз — на ПК «март (2).xlsx».
        let again = Events()
        XCTAssertTrue(client.files.send([items.first { $0.name == "Отчёты/март.xlsx" }!]) { again.add($0) })
        await wait(10, "второй пакет") { again.result != nil }
        XCTAssertEqual(again.result, .done(names: ["Отчёты/март (2).xlsx"], skipped: []))
    }

    @MainActor
    func testFileResumesFromBreakAfterReconnect() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        let data = blob(3_000_000, tag: 7)
        let items = try makeFiles(["большой.bin": data])
        twin.dropAtChunk = 5
        let events = Events()
        XCTAssertTrue(client.files.send(items) { events.add($0) })
        await wait(20, "докачан") { events.result != nil }
        XCTAssertEqual(events.result, .done(names: ["большой.bin"], skipped: []))
        XCTAssertEqual(twin.core.receivedFiles["большой.bin"], data, "байт в байт")
        XCTAssertEqual(twin.core.fileOffers, 2, "после обрыва — то же предложение ещё раз")
        XCTAssertEqual(twin.core.lastAcceptOffset, 4 * LinkChunk.maxData, "докачка с места обрыва, а не с начала")
        XCTAssertTrue(events.all.contains(.waiting), "пока связи нет — «ждём ПК»")
        XCTAssertTrue(twin.core.partialFiles.isEmpty)
    }

    @MainActor
    func testFileCancelNoSpaceAndOldPC() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        // Мало места — отказ до начала, ни одного куска.
        twin.core.freeSpace = 1000
        let tooBig = Events()
        XCTAssertTrue(client.files.send(try makeFiles(["a.bin": blob(5000, tag: 1)])) { tooBig.add($0) })
        await wait(5, "отказ") { tooBig.result != nil }
        XCTAssertEqual(tooBig.result, .failed("no-space"))
        XCTAssertTrue(twin.core.partialFiles.isEmpty && twin.core.receivedFiles.isEmpty)
        twin.core.freeSpace = .max
        // Плохое имя — этот файл пропущен, остальные дошли.
        let bad = Events()
        let items = try makeFiles(["../x.txt": Data("x".utf8), "y.txt": Data("y".utf8)])
        XCTAssertTrue(client.files.send(items) { bad.add($0) })
        await wait(5, "пакет") { bad.result != nil }
        XCTAssertEqual(bad.result, .done(names: ["y.txt"], skipped: ["../x.txt"]))
        // Отмена посреди передачи — недокачанное на ПК удаляется.
        twin.dropAtChunk = nil
        twin.core.holdFileAcks = true
        let cancelled = Events()
        XCTAssertTrue(client.files.send(try makeFiles(["c.bin": blob(20_000_000, tag: 3)])) { e in
            cancelled.add(e)
        })
        // Без file-ack Mac встаёт на окне 16 МиБ.
        await wait(10, "окно 16 МиБ отправлено") { twin.core.partialFiles.values.contains { $0.count == LinkFile.window } }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(twin.core.partialFiles.values.first?.count, LinkFile.window, "больше окна без подтверждения не шлёт")
        client.files.cancel()
        await wait(5, "отменено") { cancelled.result != nil }
        XCTAssertEqual(cancelled.result, .cancelled)
        await wait(3, "недокачанное удалено") { twin.core.partialFiles.isEmpty }
        XCTAssertNil(twin.core.receivedFiles["c.bin"])
        twin.core.holdFileAcks = false
        // Старый Share без files — Mac не шлёт.
        let old = try makeTwin()
        old.core.caps = [LinkWire.Cap.lock, LinkWire.Cap.clipImage]
        let oldClient = await pairedClient(old)
        let unsupported = Events()
        XCTAssertTrue(oldClient.files.send(try makeFiles(["d.txt": Data("d".utf8)])) { unsupported.add($0) })
        await wait(5, "старый ПК") { unsupported.result != nil }
        XCTAssertEqual(unsupported.result, .unsupported)
    }

    /// Файл вырос после броска: уходит ровно `size` байт, пакет не обрывается.
    @MainActor
    func testGrownFileSendsExactlyOfferedSize() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        let items = try makeFiles(["журнал.log": blob(600_000, tag: 4), "после.txt": Data("ещё".utf8)])
        let grownURL = items.first { $0.name == "журнал.log" }!.url
        // Пакет собран, когда файл был 600 000 байт; потом в него дописали.
        let handle = try FileHandle(forWritingTo: grownURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: blob(300_000, tag: 9))
        try handle.close()
        let events = Events()
        XCTAssertTrue(client.files.send(items) { events.add($0) })
        await wait(10, "пакет") { events.result != nil }
        XCTAssertEqual(events.result, .done(names: ["журнал.log", "после.txt"], skipped: []))
        XCTAssertEqual(twin.core.receivedFiles["журнал.log"], blob(600_000, tag: 4), "ровно предложенные байты")
        XCTAssertEqual(twin.core.receivedFiles["после.txt"], Data("ещё".utf8), "остальные файлы пакета дошли")
        // Файл стал меньше заявленного — понятный отказ «read», а не «io» от ПК.
        let shrunk = try makeFiles(["мал.bin": blob(1000, tag: 1)])
        try Data(count: 10).write(to: shrunk[0].url)
        let small = Events()
        XCTAssertTrue(client.files.send(shrunk) { small.add($0) })
        await wait(5, "отказ") { small.result != nil }
        XCTAssertEqual(small.result, .failed("read"))
    }

    /// «Отменить» без связи: после переподключения ПК убирает недокачанное (`file-cancel` с sha256 и size).
    @MainActor
    func testCancelWithoutLinkRemovesPartialAfterReconnect() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        let port = twin.port
        twin.core.holdFileAcks = true
        let events = Events()
        XCTAssertTrue(client.files.send(try makeFiles(["большой.bin": blob(20_000_000, tag: 2)])) { events.add($0) })
        await wait(10, "окно 16 МиБ на ПК") { twin.core.partialFiles.values.contains { $0.count == LinkFile.window } }
        twin.stop()
        await wait(5, "ждём ПК") { events.all.contains(.waiting) }
        client.files.cancel()
        await wait(3, "отменено") { events.result != nil }
        XCTAssertEqual(events.result, .cancelled)
        XCTAssertEqual(twin.core.partialFiles.count, 1, "без связи ПК ещё не знает")
        try twin.start(port: port)
        await wait(10, "недокачанное убрано после переподключения") { twin.core.partialFiles.isEmpty }
        twin.core.holdFileAcks = false
    }

    /// Прогресс — не на каждый кусок: не чаще 10 раз в секунду, последнее значение — всегда.
    @MainActor
    func testProgressIsThrottled() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        let events = Events()
        let size = 8_000_000
        XCTAssertTrue(client.files.send(try makeFiles(["восемь.bin": blob(size, tag: 5)])) { events.add($0) })
        await wait(10, "доставлен") { events.result != nil }
        let progress = events.all.compactMap { e -> Int? in if case .progress(let b, _, _) = e { return b }; return nil }
        XCTAssertLessThan(progress.count, 20, "было 33 на 8 МБ — по событию на кусок")
        XCTAssertEqual(progress.last, size)
    }

    @MainActor
    func testFilesWaitForPCAndForgetAborts() async throws {
        let twin = try makeTwin()
        let client = await pairedClient(twin)
        let port = twin.port
        twin.stop()
        await wait(5, "обрыв") { if case .offline = client.state { return true }; return false }
        let events = Events()
        XCTAssertTrue(client.files.send(try makeFiles(["e.txt": Data("e".utf8)])) { events.add($0) })
        await wait(3, "ждём ПК") { events.all.contains(.waiting) }
        // ПК вернулся — файл ушёл сам.
        try twin.start(port: port)
        await wait(10, "доставлен после возврата ПК") { events.result != nil }
        XCTAssertEqual(events.result, .done(names: ["e.txt"], skipped: []))
        // Пары больше нет — пакет не ждёт.
        twin.stop()
        await wait(5, "обрыв 2") { if case .offline = client.state { return true }; return false }
        let forgotten = Events()
        XCTAssertTrue(client.files.send(try makeFiles(["f.txt": Data("f".utf8)])) { forgotten.add($0) })
        client.forget()
        await wait(3, "пакет снят") { forgotten.result != nil }
        XCTAssertEqual(forgotten.result, .failed("not-paired"))
    }
}

private extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

private extension String {
    var hexBytes: [UInt8] {
        var out: [UInt8] = []
        var i = startIndex
        while i < endIndex, let j = index(i, offsetBy: 2, limitedBy: endIndex), let b = UInt8(self[i..<j], radix: 16) { out.append(b); i = j }
        return out
    }
}
