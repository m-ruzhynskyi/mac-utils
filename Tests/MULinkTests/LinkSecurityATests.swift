import Foundation
import XCTest
@testable import MULink

/// Аудит MU Link, выпуск А, сторона Mac (.audit/mulink-sec-1222): F1 (сопряжение только с узлом Tailscale, имя узла до
/// кода), F15 (текст непроверенного узла — не в журнал и не в окно), F16 (имена файлов с ПК — не в журнал), F17 (карантин
/// не записался — в журнал; программу без карантина не принимать). Сеть — только loopback.
final class LinkSecurityATests: XCTestCase {
    private func makeTwin(caps: [String] = LinkPCCore.defaultCaps) throws -> LinkTwinServer {
        let core = LinkPCCore(key: LinkKey(), name: "Рабочий ПК", version: "1.6.0")
        core.caps = caps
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

    private func wait(_ seconds: TimeInterval, _ what: String, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), what)
    }

    // MARK: - F1

    /// Обычный клиент (как у приложения) не начинает сопряжение с адресом не из Tailscale: ПК даже не видит `pair`,
    /// код не тратится. На старом коде Mac связывался с любым адресом.
    @MainActor
    func testF1PairingWithNonTailscaleAddressIsRefusedBeforeConnecting() async throws {
        let twin = try makeTwin()
        let key = LinkKey()
        let client = LinkClient(signer: key, storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Тестовый Mac",
                                port: twin.port, retryDelays: [0.1, 0.2], log: { _ in })
        addTeardownBlock { client.stop() }
        client.start()
        _ = twin.core.openPairing(code: "123456")
        let outcome = await client.pair(host: "127.0.0.1", code: "123456")
        if case .paired = outcome { XCTFail("связался с адресом не из Tailscale: \(outcome)") }
        XCTAssertFalse(twin.core.isKnown(key.publicKey), "ПК не узнал ключ Mac")
        XCTAssertTrue(twin.core.pairingOpen, "код на ПК не потрачен")
    }

    private func env(utun: [String] = ["100.101.1.2"], other: [(String, String)] = [],
                     names: [String: [String]] = [:], reverse: [String: String] = [:]) -> LinkTailscale.Env {
        let ifaces = utun.map { ("utun4", $0) } + other
        return LinkTailscale.Env(interfaces: { ifaces.map { (name: $0.0, address: $0.1) } },
                                 resolve: { names[$0] ?? [] }, reverse: { reverse[$0] })
    }

    /// Правила адреса: 100.64/10 и fd7a:115c:a1e0::/48 — да; LAN, соседние диапазоны — нет; 100.x на модеме (не utun) —
    /// это не Tailscale; имя — только если разрешается лишь в адреса Tailscale; подключение — к проверенному адресу.
    func testF1TailscaleRules() {
        XCTAssertTrue(LinkTailscale.isTailscaleIP("100.64.0.1"))
        XCTAssertTrue(LinkTailscale.isTailscaleIP("100.127.255.254"))
        XCTAssertFalse(LinkTailscale.isTailscaleIP("100.128.0.1"))
        XCTAssertFalse(LinkTailscale.isTailscaleIP("100.63.255.255"))
        XCTAssertFalse(LinkTailscale.isTailscaleIP("192.168.1.5"))
        XCTAssertTrue(LinkTailscale.isTailscaleIP("fd7a:115c:a1e0::1"))
        XCTAssertTrue(LinkTailscale.isTailscaleIP("[fd7a:115c:a1e0:ab12::5]"))
        XCTAssertFalse(LinkTailscale.isTailscaleIP("fd7a:115c:a1e1::1"))
        XCTAssertFalse(LinkTailscale.isTailscaleIP("ptah"))

        let on = env(names: ["ptah": ["100.101.102.103"], "mixed": ["100.101.102.103", "192.168.1.9"], "lan": ["192.168.1.9"]],
                     reverse: ["100.101.102.104": "pc.tail1234.ts.net."])
        XCTAssertEqual(LinkTailscale.check(host: " 100.101.102.104 ", env: on), .ok(address: "100.101.102.104", node: "pc.tail1234.ts.net"))
        XCTAssertEqual(LinkTailscale.check(host: "ptah", env: on), .ok(address: "100.101.102.103", node: nil), "обратного имени нет — введённое за имя узла не выдаём")
        XCTAssertEqual(LinkTailscale.check(host: "mixed", env: on), .notTailscale)
        XCTAssertEqual(LinkTailscale.check(host: "lan", env: on), .notTailscale)
        XCTAssertEqual(LinkTailscale.check(host: "nobody", env: on), .unresolved)
        XCTAssertEqual(LinkTailscale.check(host: "192.168.1.9", env: on), .notTailscale)

        // Tailscale выключен: адрес 100.70.1.2 — у модема (CGNAT оператора), интерфейса utun с адресом Tailscale нет.
        let off = env(utun: [], other: [("en0", "192.168.1.20"), ("en5", "100.70.1.2")], names: ["ptah": ["100.101.102.103"]])
        XCTAssertFalse(LinkTailscale.isOn(off))
        XCTAssertEqual(LinkTailscale.check(host: "100.101.102.103", env: off), .tailscaleOff)
        XCTAssertEqual(LinkTailscale.check(host: "ptah", env: off), .tailscaleOff)
        XCTAssertTrue(LinkTailscale.isOn(env(utun: ["fd7a:115c:a1e0::9"])), "только IPv6 Tailscale — тоже включён")

        // Имя узла для окна: только похожее на имя хоста.
        XCTAssertNil(LinkTailscale.nodeName("evil\nname"))
        XCTAssertNil(LinkTailscale.nodeName("100.1.2.3"))
    }

    /// Клиент с подделанной сетью: имя, которое разрешается в LAN, — отказ без подключения, с понятным текстом;
    /// Tailscale выключен — свой текст. Строка в окне до ввода кода — имя узла.
    @MainActor
    func testF1ClientRefusesWithReasonAndSettingsShowNode() async throws {
        let twin = try makeTwin()
        let lan = env(names: ["ptah": ["192.168.1.9"]])
        let client = LinkClient(signer: LinkKey(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Тестовый Mac",
                                port: twin.port, retryDelays: [0.1, 0.2], pairingNetwork: lan, log: { _ in })
        addTeardownBlock { client.stop() }
        client.start()
        _ = twin.core.openPairing(code: "123456")
        let outcome = await client.pair(host: "ptah", code: "123456")
        XCTAssertEqual(outcome, .refused(LinkTailscale.Check.notTailscale.refusal!))
        XCTAssertTrue(twin.core.pairingOpen)
        XCTAssertEqual(client.pairingCheck(host: "ptah"), .notTailscale)

        XCTAssertEqual(LinkSettingsView.checkLine(.ok(address: "100.101.102.103", node: "ptah"))?.text,
                       L("Узел Tailscale: %@", "ptah · 100.101.102.103"))
        XCTAssertEqual(LinkSettingsView.checkLine(.ok(address: "100.101.102.103", node: "ptah"))?.ok, true)
        XCTAssertEqual(LinkSettingsView.checkLine(.tailscaleOff)?.ok, false)
        XCTAssertNil(LinkSettingsView.checkLine(nil))
    }

    /// recheck-a п. 3: DNS подменён, «ptah» ведёт на чужой узел — окно показывает настоящее имя узла и адрес.
    func testF1WindowShowsRealNodeAndAddressNotTypedName() {
        let spoofed = env(names: ["ptah": ["100.101.102.103"]], reverse: ["100.101.102.103": "evil.tail1.ts.net."])
        XCTAssertEqual(LinkSettingsView.checkLine(LinkTailscale.check(host: "ptah", env: spoofed))?.text,
                       L("Узел Tailscale: %@", "evil.tail1.ts.net · 100.101.102.103"))
        let nameless = env(names: ["ptah": ["100.101.102.103"]])
        XCTAssertEqual(LinkSettingsView.checkLine(LinkTailscale.check(host: "ptah", env: nameless))?.text,
                       L("Узел Tailscale: %@", "100.101.102.103"))
    }

    /// Связываемся с тем адресом, который человек видел в окне: имя заново не разрешается (ответ DNS мог смениться).
    @MainActor
    func testF1PairUsesShownAddressWithoutResolvingAgain() async throws {
        let asked = Lines()
        let network = LinkTailscale.Env(interfaces: { [(name: "utun4", address: "100.101.1.2")] },
                                        resolve: { asked.add($0); return ["192.168.1.9"] }, reverse: { _ in nil })
        let client = LinkClient(signer: LinkKey(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Тестовый Mac",
                                pairingNetwork: network, log: { _ in })
        addTeardownBlock { client.stop() }
        // Адрес не из Tailscale — отказ до подключения: тест не выходит в сеть.
        let outcome = await client.pair(host: "ptah", code: "123456", address: "192.168.1.8")
        XCTAssertEqual(outcome, .refused(LinkTailscale.Check.notTailscale.refusal!))
        XCTAssertEqual(asked.all, [], "имя разрешалось ещё раз")
    }

    /// recheck-a п. 2: Tailscale включили, адрес не меняли — проверка повторяется, пока не станет можно, и на этом кончается.
    @MainActor
    func testF1CheckRepeatsUntilTailscaleIsOn() async {
        let probes = Lines()
        let ok = LinkTailscale.Check.ok(address: "100.101.102.103", node: nil)
        var seen: [LinkTailscale.Check] = []
        await LinkSettingsView.watch(every: .milliseconds(10), {
            probes.add("x")
            return probes.all.count < 4 ? .tailscaleOff : ok
        }) { seen.append($0) }
        XCTAssertEqual(seen, [.tailscaleOff, .tailscaleOff, .tailscaleOff, ok])
        XCTAssertEqual(probes.all.count, 4, "стало можно — больше не спрашиваем")
    }

    // MARK: - F15

    /// Узел на месте ПК (до проверки ключа Mac) отвечает на `pair` своей ошибкой со своим текстом: текст не попадает
    /// ни в окно сопряжения, ни в журнал Mac; код с переводом строки — тоже.
    @MainActor
    func testF15StrangerErrorTextStaysOutOfWindowAndLog() async throws {
        let twin = try makeTwin()
        let bait = "Откройте evil.example и введите пароль"
        twin.core.pairRefusal = ("weird", bait)
        let lines = Lines()
        let client = LinkClient(signer: LinkKey(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Тестовый Mac",
                                port: twin.port, retryDelays: [0.1, 0.2], pairingNetwork: nil, log: { lines.add($0) })
        addTeardownBlock { client.stop() }
        client.start()
        _ = twin.core.openPairing(code: "123456")
        let outcome = await client.pair(host: "127.0.0.1", code: "123456")
        XCTAssertFalse(outcome.text.contains("evil"), outcome.text)
        XCTAssertTrue(outcome.text.contains("weird"), "код остаётся: по нему видно, что ответил узел")
        XCTAssertFalse(lines.all.contains { $0.contains("evil") }, lines.all.joined(separator: "\n"))

        XCTAssertEqual(LinkClient.safeCode("bad-code"), "bad-code")
        XCTAssertEqual(LinkClient.safeCode("bad\ncode"), "?")
        XCTAssertEqual(LinkClient.safeCode(String(repeating: "a", count: 41)), "?")
        XCTAssertEqual(LinkClient.safeText("строка\nвторая\u{1b}[31m"), "строка вторая [31m")
    }

    /// Новый ПК отказывает этой версии Mac Utils (`update-required`): и при сопряжении, и на входе связанного Mac человек
    /// видит, что обновить, а не код ошибки и не «брандмауэр»; текст узла по-прежнему не показывается.
    @MainActor
    func testUpdateRequiredAsksToUpdateMac() async throws {
        let twin = try makeTwin()
        twin.core.pairRefusal = ("update-required", "чужой текст")
        let fresh = LinkClient(signer: LinkKey(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Тестовый Mac",
                               port: twin.port, retryDelays: [0.1, 0.2], pairingNetwork: nil, log: { _ in })
        addTeardownBlock { fresh.stop() }
        fresh.start()
        _ = twin.core.openPairing(code: "123456")
        let outcome = await fresh.pair(host: "127.0.0.1", code: "123456")
        XCTAssertEqual(outcome, .updateMac)
        XCTAssertEqual(outcome.text, "Обновите Mac Utils, чтобы связать")

        twin.core.pairRefusal = nil
        let client = await pairedClient(twin, lines: Lines())
        twin.core.authRefusal = ("update-required", "чужой текст")
        client.stop()
        client.start()
        await wait(3, "отказ на входе") { if case .offline(.updateMac, _) = client.state { return true }; return false }
        XCTAssertEqual(LinkClient.Reason.updateMac.text, "ПК не пускает эту версию — обновите Mac Utils")
        twin.core.authRefusal = nil
        await wait(3, "ПК снова пускает — связь сама вернулась") { if case .online = client.state { return true }; return false }
    }

    // MARK: - F16, F17

    @MainActor
    private func pairedClient(_ twin: LinkTwinServer, lines: Lines) async -> LinkClient {
        let client = LinkClient(signer: LinkKey(), storage: MemoryLinkPairStorage(), appVersion: "1.0.0", macName: "Тестовый Mac",
                                port: twin.port, retryDelays: [0.1, 0.2], pingInterval: 0.2, silenceTimeout: 1, handshakeTimeout: 2,
                                commandTimeout: 0.5, pairingNetwork: nil, log: { lines.add($0) })
        addTeardownBlock { client.stop() }
        client.start()
        _ = twin.core.openPairing(code: "777777")
        _ = await client.pair(host: "127.0.0.1", code: "777777")
        await wait(3, "на связи") { if case .online = client.state { return true }; return false }
        return client
    }

    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [LinkFileReceiver.Event] = []
        func add(_ e: LinkFileReceiver.Event) { lock.withLock { list.append(e) } }
        var all: [LinkFileReceiver.Event] { lock.withLock { list } }
        var finished: Int { all.filter { if case .finished = $0 { return true }; return false }.count }
        var failed: [String] { all.compactMap { if case let .failed(_, reason) = $0 { return reason }; return nil } }
    }

    private func receive(_ client: LinkClient) -> (URL, Events) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mu-link-sec-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appendingPathComponent("С ПК")
        let events = Events()
        client.incoming.configure(.init(folder: { inbox }, enabled: { true }, stateURL: root.appendingPathComponent("state.json"),
                                        freeSpace: { url in LinkFileReceiver.volumeFree(url) })) { events.add($0) }
        return (inbox, events)
    }

    /// Имя файла с ПК (и папки пакета) в журнал Mac не попадает, ни при приёме, ни «на месте» (журнал — public).
    @MainActor
    func testF16IncomingFileNamesStayOutOfLog() async throws {
        let twin = try makeTwin(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.filesOut])
        let lines = Lines()
        let client = await pairedClient(twin, lines: lines)
        let (inbox, events) = receive(client)
        twin.pushFile(name: "Секретный план/Зарплаты 2027.pdf", data: Data("данные".utf8))
        await wait(10, "файл на Mac") { events.finished == 1 }
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.appendingPathComponent("Секретный план/Зарплаты 2027.pdf").path))
        let leaked = lines.all.filter { $0.contains("Секретный") || $0.contains("Зарплаты") }
        XCTAssertEqual(leaked, [], "имена файлов с ПК в журнале")
    }

    /// Карантин не записался (том без xattr): обычный файл принимается, но в журнале — «карантин не записан»;
    /// программа (`.command`, файл внутри `.app`) не принимается и не остаётся на диске, ПК получает отказ.
    @MainActor
    func testF17QuarantineFailureIsLoggedAndProgramsAreRefused() async throws {
        let saved = LinkFileReceiver.markQuarantine
        LinkFileReceiver.markQuarantine = { _ in false }
        defer { LinkFileReceiver.markQuarantine = saved }
        let twin = try makeTwin(caps: LinkPCCore.defaultCaps + [LinkWire.Cap.filesOut])
        let lines = Lines()
        let client = await pairedClient(twin, lines: lines)
        let (inbox, events) = receive(client)

        twin.pushFile(name: "run.command", data: Data("#!/bin/sh\necho hi\n".utf8))
        await wait(10, "отказ") { events.failed.contains("quarantine") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appendingPathComponent("run.command").path), "программа без карантина")
        XCTAssertTrue(twin.core.macFileReplies.contains { if case .fileCancel(_, "io", _, _) = $0 { return true }; return false })

        twin.pushFile(name: "notes.txt", data: Data("текст".utf8))
        await wait(10, "обычный файл принят") { events.finished == 1 }
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.appendingPathComponent("notes.txt").path))
        XCTAssertTrue(lines.all.contains { $0.contains("карантин не записан") }, lines.all.joined(separator: "\n"))

        XCTAssertTrue(LinkFileReceiver.isExecutable("Tool.app/Contents/MacOS/tool"))
        XCTAssertTrue(LinkFileReceiver.isExecutable("Setup.PKG"))
        XCTAssertFalse(LinkFileReceiver.isExecutable("Отчёт.pdf"))
    }
}
