import Network
import XCTest
@testable import MUPower

final class PowerNetworkTests: XCTestCase {
    func testOnlyTailscaleOrLocalAddressesAccepted() {
        XCTAssertEqual(PowerEndpoint.parse("100.64.0.10"), PowerEndpoint(host: "100.64.0.10", port: 8787))
        XCTAssertEqual(PowerEndpoint.parse(" http://pi:9000/ "), PowerEndpoint(host: "pi", port: 9000))
        XCTAssertEqual(PowerEndpoint.parse("pi.tail1234.ts.net")?.port, 8787)
        XCTAssertEqual(PowerEndpoint.parse("[fd7a:115c:a1e0::5]:8787")?.host, "fd7a:115c:a1e0::5")
        XCTAssertNotNil(PowerEndpoint.parse("127.0.0.1:1"))
        // Токен не должен уйти за пределы Tailscale.
        for bad in ["", "192.168.1.5", "100.128.0.1", "100.63.0.1", "8.8.8.8", "example.com", "https://pi", "pi/путь", "pi:0", "pi:99999",
                    "2001:db8::1", "100.64.0", "pi\r\nX: 1", "user@pi"] {
            XCTAssertNil(PowerEndpoint.parse(bad), bad)
        }
    }

    func testRequestCarriesBearerAndHeaders() {
        let text = String(decoding: PowerHTTPParser.request("/v1/status", endpoint: PowerEndpoint(host: "pi", port: 1), token: "abc",
                                                            headers: ["If-None-Match": "\"x\""], keepOpen: false), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("GET /v1/status HTTP/1.1\r\nHost: pi:1\r\nAuthorization: Bearer abc\r\nConnection: close\r\n"))
        XCTAssertTrue(text.hasSuffix("If-None-Match: \"x\"\r\n\r\n"))
    }

    func testResponseByLengthChunksAndNotModified() throws {
        let head = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nETag: \"e\"\r\n\r\n"
        XCTAssertNil(try PowerHTTPParser.response(Data((head + "abc").utf8), closed: false))
        let full = try XCTUnwrap(PowerHTTPParser.response(Data((head + "abcde").utf8), closed: false))
        XCTAssertEqual(full.body, Data("abcde".utf8))
        XCTAssertEqual(full.headers["etag"], "\"e\"")
        XCTAssertThrowsError(try PowerHTTPParser.response(Data((head + "abc").utf8), closed: true), "оборвано")
        let chunked = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n"
        XCTAssertEqual(try PowerHTTPParser.response(Data(chunked.utf8), closed: false)?.body, Data("abcde".utf8))
        XCTAssertEqual(try PowerHTTPParser.response(Data("HTTP/1.1 304 Not Modified\r\n\r\n".utf8), closed: false)?.status, 304)
        XCTAssertThrowsError(try PowerHTTPParser.response(Data("мусор\r\n\r\n".utf8), closed: false))
    }

    func testChunksAndEventsSurviveAnySplit() throws {
        let events = ": hello\n\nid: 1\nevent: power\ndata: {\"a\":\"свет\"}\n\n: ping\n\nid: 2\nevent: schedule\ndata: {}\n\n"
        let body = Data(events.utf8)
        var wire = Data("\(String(body.count, radix: 16))\r\n".utf8)
        wire.append(body)
        wire.append(Data("\r\n0\r\n\r\n".utf8))
        for step in [1, 3, 7, wire.count] {
            var chunks = PowerChunks(), parser = PowerSSE(), out: [PowerSSE.Event] = []
            var i = 0
            while i < wire.count {
                out += try parser.feed(chunks.feed(wire.subdata(in: i..<min(i + step, wire.count))))
                i += step
            }
            XCTAssertEqual(out, [PowerSSE.Event(id: "1", type: "power", data: "{\"a\":\"свет\"}"),
                                 PowerSSE.Event(id: "2", type: "schedule", data: "{}")], "по \(step)")
            XCTAssertTrue(chunks.finished)
        }
    }

    func testBotDatesDecode() throws {
        let json = #"{"v":1,"now":"2026-11-29T15:30:05.120Z","power":"on","reason":null,"since":"2026-11-29T12:18:00Z","source":"lamp","lastCheckAt":"2026-11-29T15:29:40.000Z","pollSec":60,"sensors":[{"kind":"lamp","online":true},{"kind":"router","online":false}],"cloud":"ok","next":{"type":"off","at":"2026-11-29T16:00:00.000Z","until":"2026-11-29T19:00:00.000Z","source":"schedule"},"group":"2.1","lastKnown":{},"confidence":"high"}"#
        let status = try PowerJSON.decoder().decode(PowerStatus.self, from: Data(json.utf8))
        XCTAssertEqual(status.power, .on)
        XCTAssertEqual(status.routerOnline, false)
        XCTAssertEqual(status.next?.at, PowerJSON.date("2026-11-29T16:00:00Z"))
    }

    /// Настоящий TCP на этом Mac: запрос уходит с токеном, ответ и поток событий разбираются.
    func testTransportOverLoopback() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let port = try await server.port()
        let endpoint = PowerEndpoint(host: "127.0.0.1", port: port)
        let transport = PowerNetworkTransport(timeout: 5, silence: 5)

        let response = try await transport.get("/v1/status", endpoint: endpoint, token: "secret", headers: [:])
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.body, Data("{}".utf8))

        var events: [PowerSSE.Event] = []
        for try await event in transport.events(endpoint: endpoint, token: "secret", lastID: "4") { events.append(event) }
        XCTAssertEqual(events, [PowerSSE.Event(id: "5", type: "power", data: "{}")])
        XCTAssertTrue(server.requests.contains { $0.contains("Last-Event-ID: 4") })

        do {
            for try await _ in transport.events(endpoint: endpoint, token: "wrong", lastID: nil) {}
            XCTFail("чужой токен")
        } catch { XCTAssertEqual(error as? PowerHTTPError, .unauthorized) }
    }

    func testSilentServerTimesOut() async throws {
        let server = try LoopbackServer(silent: true)
        defer { server.stop() }
        let endpoint = PowerEndpoint(host: "127.0.0.1", port: try await server.port())
        do {
            _ = try await PowerNetworkTransport(timeout: 0.3).get("/v1/status", endpoint: endpoint, token: "t", headers: [:])
            XCTFail("ответа нет")
        } catch {}
    }
}

private final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var seen: [String] = []
    private var connections: [NWConnection] = []

    var requests: [String] { lock.lock(); defer { lock.unlock() }; return seen }

    init(silent: Bool = false) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.lock.lock(); self.connections.append(connection); self.lock.unlock()
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                self.lock.lock(); self.seen.append(request); self.lock.unlock()
                if silent { return }
                let reply: String
                if !request.contains("Bearer secret") {
                    reply = "HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n"
                } else if request.hasPrefix("GET /v1/events") {
                    let body = "id: 5\nevent: power\ndata: {}\n\n"
                    reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n\(String(body.utf8.count, radix: 16))\r\n\(body)\r\n0\r\n\r\n"
                } else {
                    reply = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}"
                }
                connection.send(content: Data(reply.utf8), isComplete: true, completion: .contentProcessed { _ in })
            }
        }
        listener.start(queue: .global())
    }

    func port() async throws -> UInt16 {
        for _ in 0..<200 {
            if let port = listener.port?.rawValue, port != 0 { return port }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw PowerHTTPError.timeout
    }

    func stop() {
        listener.cancel()
        lock.lock(); connections.forEach { $0.cancel() }; lock.unlock()
    }
}
