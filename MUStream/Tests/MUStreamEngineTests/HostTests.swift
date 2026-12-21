import CFakeHost
import Foundation
import MUStreamCore
import XCTest
@testable import MUStreamEngine

/// Розмова з несправжнім Sunshine на 127.0.0.1. Справжніх ПК і файлів користувача тести не торкаються.
final class HostTests: XCTestCase {
    private var host: OpaquePointer!
    private var folder: URL!

    override func setUpWithError() throws {
        host = try XCTUnwrap(fake_host_start("1234"))
        folder = FileManager.default.temporaryDirectory.appending(path: "mustream-\(UUID().uuidString)")
    }

    override func tearDown() {
        fake_host_stop(host)
        try? FileManager.default.removeItem(at: folder)
    }

    private static let identity = ClientIdentity.generate()!
    private var address: HostAddress { HostAddress("127.0.0.1:\(fake_host_http_port(host))")! }
    private var client: HostClient { HostClient(address: address, identity: Self.identity) }

    private func lastRequest(_ prefix: String) -> String? {
        guard let text = fake_host_last_request(host, prefix) else { return nil }
        defer { free(text) }
        return String(cString: text)
    }

    private func failure(_ work: () async throws -> Void) async -> StreamFailure? {
        do { try await work(); return nil } catch { return error as? StreamFailure }
    }

    func testPairThenLaunch() async throws {
        var info = try await client.serverInfo(pinned: nil)
        XCTAssertEqual(info.name, "Тестовий ПК")
        XCTAssertFalse(info.paired)
        let certificate = try await client.pair(pin: "1234", deviceName: "MU-Stream", httpsPort: info.httpsPort)
        XCTAssertTrue(fake_host_paired(host))
        XCTAssertTrue(certificate.contains("BEGIN CERTIFICATE"))

        info = try await client.serverInfo(pinned: certificate)
        XCTAssertTrue(info.paired)
        XCTAssertTrue(StreamConnection.supports(.hevc, server: info.codecModes))
        let apps = try await client.apps(info, pinned: certificate)
        let desktop = try XCTUnwrap(HostApp.find("", in: apps))
        XCTAssertEqual(desktop.title, "Desktop")

        let key = Data((0..<16).map { UInt8($0) }), iv = Data(count: 16)
        let url = try await client.launch(desktop, info: info, settings: StreamSettings(), key: key, iv: iv, pinned: certificate)
        XCTAssertEqual(url, "rtspenc://127.0.0.1:48010")
        XCTAssertTrue(lastRequest("/launch")?.contains("mode=1920x1080x60") ?? false)

        // Робочий стіл уже відкрито — під’єднуємося, а не запускаємо вдруге.
        fake_host_set_running(host, Int32(desktop.id))
        info = try await client.serverInfo(pinned: certificate)
        _ = try await client.launch(desktop, info: info, settings: StreamSettings(), key: key, iv: iv, pinned: certificate)
        XCTAssertNotNil(lastRequest("/resume"))
        XCTAssertNil(lastRequest("/cancel"), "чужий сеанс не закриваємо")
    }

    func testWrongPIN() async throws {
        let port = fake_host_https_port(host), client = client
        let error = await failure { _ = try await client.pair(pin: "9999", deviceName: "MU-Stream", httpsPort: port) }
        XCTAssertEqual(error, .wrongPIN)
        XCTAssertFalse(fake_host_paired(host))
    }

    func testReplacedCertificateIsRefusedBeforeTheRequest() async throws {
        let client = client
        let certificate = try await client.pair(pin: "1234", deviceName: "MU-Stream", httpsPort: fake_host_https_port(host))
        let info = try await client.serverInfo(pinned: certificate)
        fake_host_replace_certificate(host)
        let error = await failure { _ = try await client.apps(info, pinned: certificate) }
        XCTAssertEqual(error, .certificateChanged)
        XCTAssertNil(lastRequest("/applist"), "чужому серверу запит не надіслано")
    }

    func testUnknownClientIsNotPaired() async throws {
        let certificate = try await client.pair(pin: "1234", deviceName: "MU-Stream", httpsPort: fake_host_https_port(host))
        let stranger = HostClient(address: address, identity: try XCTUnwrap(ClientIdentity.generate()))
        let info = try await stranger.serverInfo(pinned: certificate)
        XCTAssertFalse(info.paired)
        let error = await failure { _ = try await stranger.apps(info, pinned: certificate) }
        XCTAssertEqual(error, .hostError(401, "not allowed"))
    }

    /// Людина закрила вікно, поки ПК чекав на код.
    func testCancelWhileWaitingForPIN() async throws {
        fake_host_hold_pairing(host, true)
        let client = client, port = fake_host_https_port(host), started = Date()
        let task = Task { try await client.pair(pin: "1234", deviceName: "MU-Stream", httpsPort: port) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testClosedPort() async {
        let client = HostClient(address: HostAddress("127.0.0.1:1")!, identity: Self.identity)
        let error = await failure { _ = try await client.serverInfo(pinned: nil) }
        XCTAssertEqual(error?.code, "unreachable")
    }

    /// Відповіді, яких справжній Sunshine не шле: помилка, а не падіння чи зависання.
    func testHostileReplies() async {
        let client = client
        let root = #"<root status_code="200"><appversion>7.1.431.-1</appversion></root>"#
        for raw in ["", "\r\n\r\n", "HTTP/1.1\r\n\r\n", "HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\n\(root)", "HTTP/1.1 200 OK\r\nContent-Length: 99999999999999999999999\r\n\r\n\(root)",
                    "HTTP/1.1 200 OK\r\nContent-Length: 16000000\r\n\r\n\(root)", "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n\(root)",
                    "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nffffffffffffffff\r\n\(root)", "HTTP/1.1 200 OK\r\n\r\n<root status_code=\"200\">"] {
            fake_host_set_raw_reply(host, raw)
            let error = await failure { _ = try await client.serverInfo(pinned: nil) }
            XCTAssertNotNil(error, raw)
        }
        fake_host_set_raw_reply(host, "HTTP/1.1 200 OK\r\n\r\n" + root)
        let error = await failure { _ = try await client.serverInfo(pinned: nil) }
        XCTAssertNil(error, "без Content-Length — до кінця з’єднання")
    }

    /// Заголовки без кінця: обрив на межі, а не 16 МБ, які щоразу перечитуються з початку.
    func testEndlessHeadersAreCutShort() async {
        fake_host_start_flood(host)
        let client = client, started = Date()
        let error = await failure { _ = try await client.serverInfo(pinned: nil) }
        XCTAssertEqual(error, .unreachable("завелика відповідь"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertLessThan(fake_host_flooded(host), 8 << 20)
    }

    func testStoreClosesAnOpenFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        _ = try HostStore(folder: folder).identity()
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["pairing.json", "pairing.lock"], "без тимчасових файлів")
        for name in ["pairing.json", "pairing.lock"] {
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder.appending(path: name).path)[.posixPermissions] as? Int, 0o600, name)
        }
    }

    func testLog() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = StreamLog(limit: 2000)
        log.start(folder: folder)
        log.hide(["pc", "host.example"])
        log.write("pc каже\r\n00:00 підроблено; upcase host.example")
        for _ in 0..<500 { log.write("кадр не розкодовано: -1") }
        log.write("далі")
        for n in 0..<500 { log.write("рядок \(n)") }
        log.flush()
        let text = try String(contentsOf: folder.appending(path: "last.log"), encoding: .utf8), lines = text.split(separator: "\n")
        XCTAssertTrue(lines[0].hasSuffix("<ПК> каже  00:00 підроблено; upcase <ПК>"), String(lines[0]))
        XCTAssertTrue(lines[2].hasSuffix("(повторилося ще 499)"), String(lines[2]))
        XCTAssertEqual(lines.last, "журнал заповнено, далі не пишу")
        XCTAssertLessThan(text.utf8.count, 2300)
    }

    /// Sunshine міняє режим дисплея ПК лише на `/launch`. Інший режим чи невідомо з чим запущено — закрити й запустити знову.
    @MainActor func testRestartWhenTheModeChanged() async throws {
        let link = FakeLink(), session = try await streaming(link), host = host!, http = "127.0.0.1:\(fake_host_http_port(host))"
        func connect(_ settings: StreamSettings) async throws {
            session.stop()
            for _ in 0..<100 where session.state.isActive { try await Task.sleep(for: .milliseconds(10)) }
            let live = expectation(description: "картинка")
            session.onState = { if $0 == .streaming { live.fulfill() } }
            session.start(host: http, settings: settings)
            await fulfillment(of: [live], timeout: 10)
            session.onState = nil
        }
        XCTAssertNotNil(lastRequest("/launch"))
        let store = try HostStore(folder: folder)
        XCTAssertEqual(store.host(address)?.launched?.text, "1920×1080@60")

        fake_host_clear_log(host)
        try await connect(StreamSettings())
        XCTAssertNotNil(lastRequest("/resume"), "той самий режим — під’єднатися")
        XCTAssertNil(lastRequest("/cancel"))

        fake_host_clear_log(host)
        var other = StreamSettings()
        (other.width, other.height) = (2560, 1664)
        try await connect(other)
        XCTAssertNotNil(lastRequest("/cancel"))
        XCTAssertTrue(lastRequest("/launch")?.contains("mode=2560x1664x60") ?? false)
        XCTAssertNil(lastRequest("/resume"))
        XCTAssertEqual(try HostStore(folder: folder).host(address)?.launched?.text, "2560×1664@60")

        // Запустив хтось інший: режим невідомий — питаємо, а не закриваємо мовчки.
        session.stop()
        for answer in [false, true] {
            try HostStore(folder: folder).setLaunched(address, nil)
            fake_host_clear_log(host)
            let fresh = StreamSession(store: try HostStore(folder: folder), link: FakeLink())
            let asked = expectation(description: "питання"), live = expectation(description: "картинка")
            fresh.onAskRestart = { app in
                XCTAssertEqual(app, "Desktop")
                XCTAssertNil(self.lastRequest("/cancel"), "до відповіді нічого не закриваємо")
                asked.fulfill()
                fresh.answerRestart(answer)
            }
            fresh.onState = { if $0 == .streaming { live.fulfill() } }
            fresh.start(host: http, settings: other)
            await fulfillment(of: [asked, live], timeout: 10)
            XCTAssertEqual(lastRequest("/cancel") != nil, answer)
            XCTAssertNotNil(lastRequest(answer ? "/launch" : "/resume"))
            XCTAssertEqual(try HostStore(folder: folder).host(address)?.launched?.text, answer ? "2560×1664@60" : nil, "як є — режим невідомий")
            fresh.stop()
        }

        // Поки питаємо, сеанс скасували: ні /cancel, ні запуску.
        try HostStore(folder: folder).setLaunched(address, nil)
        fake_host_clear_log(host)
        let cancelled = StreamSession(store: try HostStore(folder: folder), link: FakeLink())
        let asked = expectation(description: "питання")
        cancelled.onAskRestart = { _ in asked.fulfill() }
        cancelled.start(host: http, settings: other)
        await fulfillment(of: [asked], timeout: 10)
        cancelled.stop()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(lastRequest("/cancel"))
        XCTAssertNil(lastRequest("/launch"))
        XCTAssertNil(lastRequest("/resume"))
        cancelled.answerRestart(true)  // запізніла відповідь нічого не робить
    }

    /// Запам’ятований режим стосується лише нашої програми, поки вона відкрита: на ПК інша програма або нічого — забути.
    @MainActor func testLaunchedModeIsForgottenWhenThePCMovedOn() async throws {
        let session = try await streaming(FakeLink()), host = host!, http = "127.0.0.1:\(fake_host_http_port(host))"
        session.stop()
        for running in [7, 0] {
            try HostStore(folder: folder).setLaunched(address, LaunchedMode(appID: 881448767, settings: StreamSettings()))
            fake_host_set_running(host, Int32(running))
            fake_host_clear_log(host)
            let fresh = StreamSession(store: try HostStore(folder: folder), link: FakeLink())
            let live = expectation(description: "картинка")
            var atLaunch: LaunchedMode?? = .none
            fresh.onState = { state in
                if state == .launching { atLaunch = .some(try? HostStore(folder: self.folder).host(self.address)?.launched) }
                if state == .streaming { live.fulfill() }
            }
            fresh.start(host: http, settings: StreamSettings())
            await fulfillment(of: [live], timeout: 10)
            fresh.onState = nil
            XCTAssertEqual(atLaunch, .some(nil), "на ПК \(running == 0 ? "нічого" : "інша програма") — режим забуто")
            XCTAssertNotNil(lastRequest("/launch"))
            XCTAssertNil(lastRequest("/resume"))
            XCTAssertNil(lastRequest("/cancel"), "чужу програму не закриваємо")
            XCTAssertEqual(try HostStore(folder: folder).host(address)?.launched?.text, "1920×1080@60")
            fresh.stop()
        }
    }

    /// ПК відмовив (`<cancel>0</cancel>`) або не звільнився вчасно: «Завершити» каже про це людині й пише в журнал.
    @MainActor func testQuitWhenThePCDoesNotLetGo() async throws {
        let session = try await streaming(FakeLink()), host = host!, http = "127.0.0.1:\(fake_host_http_port(host))"
        session.stop()
        let saved = StreamSession.releaseTimeout
        StreamSession.releaseTimeout = 0.5
        defer { StreamSession.releaseTimeout = saved; fake_host_set_cancel(host, 0) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        StreamLog.shared.start(folder: folder)
        for mode in [1, 2] {
            fake_host_set_cancel(host, Int32(mode))
            fake_host_set_running(host, 881448767)
            try HostStore(folder: folder).setLaunched(address, LaunchedMode(appID: 881448767, settings: StreamSettings()))
            // Свій сеанс на кожен раз: HostStore тримає файл у пам’яті.
            let fresh = StreamSession(store: try HostStore(folder: folder), link: FakeLink())
            let quit = expectation(description: "завершення")
            var problem: String?
            fresh.quitOnHost(http) {
                problem = $0
                quit.fulfill()
            }
            await fulfillment(of: [quit], timeout: 10)
            XCTAssertEqual(problem, "ПК не закрив сеанс за 1 с. Спробуйте ще раз або закрийте його на ПК", "cancel=\(mode)")
            XCTAssertNil(try HostStore(folder: folder).host(address)?.launched, "режим після /cancel невідомий")
        }
        StreamLog.shared.flush()
        let text = try String(contentsOf: folder.appending(path: "last.log"), encoding: .utf8)
        XCTAssertTrue(text.contains("ПК відповів, що програму не закрив"), text)
        XCTAssertEqual(text.components(separatedBy: "сеанс на ПК не завершено: ПК не звільнився").count - 1, 2, text)
        XCTAssertFalse(text.contains("сеанс на ПК завершено"), text)
    }

    /// «Завершити сеанс на ПК»: /cancel лише після зупинки з’єднання; нове підключення чекає на нього.
    @MainActor func testQuitWaitsForTheStop() async throws {
        let link = FakeLink(holdStop: true)
        let session = try await streaming(link)
        let http = "127.0.0.1:\(fake_host_http_port(host))"
        session.onWillStop = { link.note("release") }
        fake_host_clear_log(host)
        let quit = expectation(description: "завершено")
        var result: String?? = .none
        var launchedAfterQuit: LaunchedMode?? = .none
        session.quitOnHost(http) { problem in
            result = .some(problem)
            launchedAfterQuit = .some(try? HostStore(folder: self.folder).host(self.address)?.launched)
            quit.fulfill()
        }
        session.start(host: http, settings: StreamSettings())
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(lastRequest("/cancel"), "з’єднання ще зупиняється")
        XCTAssertEqual(link.log, ["start", "release", "stop"])
        link.finishStop()
        await fulfillment(of: [quit], timeout: 10)
        XCTAssertEqual(result, .some(nil), "ПК вільний")
        XCTAssertEqual(launchedAfterQuit, .some(nil), "після «Завершити» режим забуто")
        XCTAssertNotNil(lastRequest("/cancel"))
        var waited = 0
        while session.state != .streaming, waited < 200 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        XCTAssertEqual(session.state, .streaming, "нове підключення — після /cancel")
        XCTAssertNotNil(lastRequest("/launch"), "ПК уже вільний: запуск, а не під’єднання")
        let launched = try HostStore(folder: folder).host(address)?.launched
        XCTAssertEqual(launched?.text, "1920×1080@60")
        session.stop()
        link.finishStop()
    }

    /// Нове підключення чекає на зупинку попереднього, але не після скасування.
    @MainActor func testRestartAndCancelWhileStopping() async throws {
        let link = FakeLink(holdStop: true), session = try await streaming(link)
        session.stop()
        session.start(host: "127.0.0.1:\(fake_host_http_port(host))", settings: StreamSettings())
        XCTAssertEqual(session.state, .ended(.user), "ще зупиняється")
        session.stop()
        link.finishStop()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(session.state, .ended(.user), "скасоване не починається само")
    }

    /// Відпускання клавіш має потрапити в чергу до зупинки з’єднання, а перед сном — ще й дійти.
    @MainActor func testInputIsReleasedBeforeEveryStop() async throws {
        for (name, end) in [("stop", { $0.stop() }), ("sleep", { $0.stopBeforeSleep() }), ("host", { _ in })] as [(String, (StreamSession) -> Void)] {
            let link = FakeLink(), session = try await streaming(link)
            session.onWillStop = { link.note("release") }
            end(session)
            if name == "host" {
                link.emit(.ended(.host))
                for _ in 0..<100 where session.state.isActive { try await Task.sleep(for: .milliseconds(10)) }
            }
            XCTAssertEqual(link.log, ["start", "release", "stop"] + (name == "sleep" ? ["wait"] : []), name)
            XCTAssertFalse(session.state.isActive)
        }
    }

    /// Сеанс до стану «іде картинка» з підставним з’єднанням.
    @MainActor private func streaming(_ link: FakeLink) async throws -> StreamSession {
        let host = host!, session = StreamSession(store: try HostStore(folder: folder), link: link)
        let live = expectation(description: "картинка")
        session.onState = { state in
            if case let .pairing(pin) = state { fake_host_set_pin(host, pin); fake_host_hold_pairing(host, false) }
            if state == .streaming { live.fulfill() }
        }
        fake_host_hold_pairing(host, true)
        session.start(host: "127.0.0.1:\(fake_host_http_port(host))", settings: StreamSettings())
        await fulfillment(of: [live], timeout: 10)
        session.onState = nil  // інакше наступна картинка того ж сеансу виконала б очікування вдруге
        return session
    }

    func testStore() throws {
        let store = try HostStore(folder: folder)
        let identity = try store.identity()
        try store.remember(address, certificate: "cert", name: "ПК")
        let again = try HostStore(folder: folder)
        XCTAssertEqual(try again.identity(), identity)
        XCTAssertEqual(again.host(address)?.certificate, "cert")
        try again.forget(address)
        XCTAssertNil(try HostStore(folder: folder).host(address))
        let file = folder.appending(path: "pairing.json")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        try Data("{".utf8).write(to: file)
        XCTAssertThrowsError(try HostStore(folder: folder), "зіпсований файл не стираємо мовчки")
        XCTAssertEqual(try Data(contentsOf: file), Data("{".utf8))
    }

    /// Увесь шлях сеансу до кнопки «ПК введіть код» і скасування.
    @MainActor func testSessionShowsPINAndStops() async throws {
        fake_host_hold_pairing(host, true)
        let session = StreamSession(store: try HostStore(folder: folder))
        var seen: [String] = []
        let pairing = expectation(description: "код показано")
        session.onState = { state in
            seen.append(state.name)
            if case let .pairing(pin) = state { XCTAssertEqual(pin.count, 4); pairing.fulfill() }
        }
        session.start(host: "127.0.0.1:\(fake_host_http_port(host))", settings: StreamSettings())
        await fulfillment(of: [pairing], timeout: 10)
        session.stop()
        XCTAssertEqual(session.state, .ended(.user))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(seen, ["checking", "pairing", "ended"])
    }

    /// Від адреси до moonlight-common-c: код, запуск робочого столу, і зрозуміла причина, коли порти відео закриті.
    @MainActor func testSessionRunsUntilTheStreamPorts() async throws {
        fake_host_hold_pairing(host, true)
        let session = StreamSession(store: try HostStore(folder: folder)), host = host!
        var seen: [String] = []
        let ended = expectation(description: "завершено")
        session.onState = { state in
            if seen.last != state.name { seen.append(state.name) }
            if case let .pairing(pin) = state {
                fake_host_set_pin(host, pin)
                fake_host_hold_pairing(host, false)
            }
            if case .ended = state { ended.fulfill() }
        }
        var settings = StreamSettings()
        settings.sound = false
        session.start(host: "127.0.0.1:\(fake_host_http_port(host))", settings: settings)
        await fulfillment(of: [ended], timeout: 40)
        XCTAssertEqual(seen, ["checking", "pairing", "checking", "launching", "connecting", "ended"])
        guard case let .ended(.failed(failure)) = session.state else { return XCTFail("\(session.state)") }
        XCTAssertEqual(failure.code, "stage-failed", failure.message)
        let stopped = expectation(description: "бібліотеку зупинено")
        session.whenStopped { stopped.fulfill() }
        await fulfillment(of: [stopped], timeout: 20)
    }

    /// Скасовано ще в черзі: повторне підключення не чекає на тайм-аут мережі.
    @MainActor func testStopRightAfterStart() async throws {
        let done = expectation(description: "зупинено")
        let connection = StreamConnection.shared
        let info = try ServerInfo(HostReply(Data(#"<root status_code="200"><appversion>7.1.431.-1</appversion></root>"#.utf8)))
        connection.start(host: try XCTUnwrap(HostAddress("127.0.0.1")), info: info, rtsp: nil, settings: StreamSettings(), key: Data(count: 16), iv: Data(count: 16),
                         onFrame: { _ in XCTFail("кадр") }, onEvent: { _ in })
        connection.stop { done.fulfill() }
        await fulfillment(of: [done], timeout: 5)
    }

    @MainActor func testSessionBadAddress() throws {
        let session = StreamSession(store: try HostStore(folder: folder))
        session.start(host: "не адреса/", settings: StreamSettings())
        XCTAssertEqual(session.state, .ended(.failed(.badAddress)))
    }
}
