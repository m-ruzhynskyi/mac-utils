import XCTest
@testable import MUPower

private final class FakeTransport: PowerTransport, @unchecked Sendable {
    private let lock = NSLock()
    var replies: [String: PowerResponse] = [:]
    var fail = false
    private(set) var calls: [(path: String, token: String, headers: [String: String])] = []

    func get(_ path: String, endpoint: PowerEndpoint, token: String, headers: [String: String]) async throws -> PowerResponse {
        lock.lock(); defer { lock.unlock() }
        calls.append((path, token, headers))
        if fail { throw PowerHTTPError.closed }
        guard let reply = replies[path] else { return PowerResponse(status: 404) }
        if let tag = headers["If-None-Match"], tag == reply.headers["etag"] { return PowerResponse(status: 304) }
        return reply
    }
    func events(endpoint: PowerEndpoint, token: String, lastID: String?) -> AsyncThrowingStream<PowerSSE.Event, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

private final class MemoryToken: PowerTokenStore, @unchecked Sendable {
    var token: String?
    init(_ token: String?) { self.token = token }
    func load() -> String? { token }
    func save(_ value: String) throws { token = value.isEmpty ? nil : value }
}

@MainActor
final class PowerServiceTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var now = PowerJSON.date("2026-11-10T12:00:00Z")!

    override func setUp() async throws {
        suiteName = "power-service-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suiteName) }

    private func service(_ transport: FakeTransport, token: String? = "t") -> PowerService {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3600)!
        return PowerService(transport: transport, tokens: MemoryToken(token), defaults: defaults, calendar: calendar,
                            clock: { [unowned self] in MainActor.assumeIsolated { self.now } })
    }

    private func replies(power: String = "on") -> [String: PowerResponse] {
        let status = #"{"now":"2026-11-10T12:00:00Z","power":"\#(power)","since":"2026-11-10T11:00:00Z","lastCheckAt":"2026-11-10T12:00:00Z","pollSec":60,"sensors":[]}"#
        let schedule = #"{"group":"1.1","days":[],"outages":[{"start":"2026-11-10T16:00:00Z","end":"2026-11-10T18:00:00Z"}]}"#
        let history = #"{"from":"2026-11-01T00:00:00Z","trackingSince":"2026-11-01T00:00:00Z","outages":[],"gaps":[]}"#
        return ["/v1/status": PowerResponse(status: 200, body: Data(status.utf8)),
                "/v1/schedule": PowerResponse(status: 200, headers: ["etag": "\"s\""], body: Data(schedule.utf8)),
                "/v1/history?days=8": PowerResponse(status: 200, headers: ["etag": "\"h\""], body: Data(history.utf8))]
    }

    private func configure(_ service: PowerService) {
        service.setAddress("100.64.0.10")
        service.setEnabled(true)
    }

    func testNothingSentUntilEnabledWithAddressAndToken() async {
        let transport = FakeTransport()
        let off = service(transport)
        await off.refresh()
        off.setAddress("100.64.0.10")
        await off.refresh()
        let noToken = service(transport, token: nil)
        noToken.setEnabled(true)
        await noToken.refresh()
        XCTAssertEqual(transport.calls.count, 0)
        XCTAssertEqual(noToken.phase, .unconfigured)
        XCTAssertFalse(off.setAddress("example.com"), "посторонний адрес не принимается")
        XCTAssertEqual(off.addressText, "100.64.0.10")
    }

    func testStatusScheduleHistoryAndETag() async {
        let transport = FakeTransport()
        transport.replies = replies()
        let s = service(transport)
        configure(s)
        await s.refresh()
        XCTAssertEqual(s.phase, .on(since: PowerJSON.date("2026-11-10T11:00:00Z")!))
        XCTAssertEqual(s.schedule?.group, "1.1")
        XCTAssertNotNil(s.history)
        XCTAssertEqual(transport.calls.map(\.token), ["t", "t", "t"])
        // До 10 минут — только состояние; потом график с ETag, и 304 оставляет прежний.
        await s.refresh()
        XCTAssertEqual(transport.calls.count, 4)
        now = now.addingTimeInterval(601)
        await s.refresh()
        XCTAssertEqual(transport.calls.suffix(2).compactMap { $0.headers["If-None-Match"] }, ["\"s\"", "\"h\""])
        XCTAssertNil(transport.calls[transport.calls.count - 3].headers["If-None-Match"], "состояние всегда целиком")
        XCTAssertEqual(s.schedule?.group, "1.1")
    }

    func testSilentPiIsUnknownAndCachedScheduleSurvivesRelaunch() async {
        let transport = FakeTransport()
        transport.replies = replies()
        let s = service(transport)
        configure(s)
        await s.refresh()
        transport.fail = true
        now = now.addingTimeInterval(200)
        await s.refresh()
        XCTAssertEqual(s.phase, .unknown(.piSilent))
        let again = service(transport)
        XCTAssertEqual(again.schedule?.outages.count, 1)
        await again.refresh()
        XCTAssertEqual(again.phase, .unknown(.piSilent))
    }

    func testUnauthorizedAndOtherPiForgets() async {
        let transport = FakeTransport()
        transport.replies = replies()
        let s = service(transport)
        configure(s)
        await s.refresh()
        transport.replies["/v1/status"] = PowerResponse(status: 401)
        await s.refresh()
        XCTAssertEqual(s.phase, .unknown(.unauthorized))
        s.setAddress("100.64.0.11")
        XCTAssertNil(s.reading)
        XCTAssertNil(s.schedule)
        XCTAssertNil(defaults.data(forKey: PowerPrefs.cachedSchedule))
    }

    func testTransitionNotifies() async {
        defaults.set(false, forKey: PowerPrefs.quiet)
        let transport = FakeTransport()
        transport.replies = replies()
        let s = service(transport)
        var notices: [String] = []
        s.notify = { notices.append($0.title) }
        configure(s)
        await s.refresh()
        transport.replies = replies(power: "off")
        await s.refresh()
        await s.refresh()
        XCTAssertEqual(notices.filter { $0 == "Свет пропал" }.count, 1)
    }

    func testTokenFileIsPrivateAndRejectsSpaces() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("power-token-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PowerTokenFile(url: folder.appendingPathComponent("token"))
        XCTAssertNil(store.load())
        try store.save(" abc-123\n")
        XCTAssertEqual(store.load(), "abc-123")
        let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertThrowsError(try store.save("a b"))
        XCTAssertThrowsError(try store.save("a\r\nX: 1"))
        try store.save("")
        XCTAssertNil(store.load())
    }
}
