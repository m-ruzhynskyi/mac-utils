import Foundation
import Network

/// Адрес power-bot. Токен идёт по HTTP, поэтому принимается только адрес внутри Tailscale (там канал уже шифрован)
/// или этот Mac: на посторонний узел токен не уйдёт.
package struct PowerEndpoint: Equatable, Sendable {
    package var host: String
    package var port: UInt16

    package static let defaultPort: UInt16 = 8787

    /// «100.64.0.10», «pi:8787», «pi.tailnet.ts.net», «[fd7a:115c:a1e0::1]:8787», можно с «http://».
    package static func parse(_ text: String) -> PowerEndpoint? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("http://") { s.removeFirst(7) }
        if s.hasSuffix("/") { s.removeLast() }
        var host = s, port = defaultPort
        if s.hasPrefix("[") {
            guard let close = s.firstIndex(of: "]") else { return nil }
            host = String(s[s.index(after: s.startIndex)..<close])
            let rest = s[s.index(after: close)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":"), let p = UInt16(rest.dropFirst()), p > 0 else { return nil }
                port = p
            }
        } else if s.filter({ $0 == ":" }).count == 1, let colon = s.firstIndex(of: ":") {
            host = String(s[..<colon])
            guard let p = UInt16(s[s.index(after: colon)...]), p > 0 else { return nil }
            port = p
        }
        guard isAllowed(host) else { return nil }
        return PowerEndpoint(host: host, port: port)
    }

    package static func isAllowed(_ host: String) -> Bool {
        let h = host.lowercased()
        if h.isEmpty || h.contains(where: { !($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == ":")) }) { return false }
        if h == "localhost" || h == "127.0.0.1" || h == "::1" || h.hasPrefix("fd7a:115c:a1e0:") { return true }
        if h.contains(":") { return false }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        if parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) {
            let n = parts.compactMap { UInt8($0) }
            return parts.count == 4 && n.count == 4 && n[0] == 100 && (64...127).contains(n[1])
        }
        // MagicDNS: полное имя в tailnet или короткое имя без точки.
        return h.hasSuffix(".ts.net") || (parts.count == 1 && h.contains(where: \.isLetter))
    }

    package var title: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }
}

package struct PowerResponse: Equatable, Sendable {
    package var status: Int
    /// Имена — строчными.
    package var headers: [String: String]
    package var body: Data
    package init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status; self.headers = headers; self.body = body
    }
}

package enum PowerHTTPError: Error, Equatable { case timeout, closed, badResponse, unauthorized }

/// Разбор HTTP/1.1: заголовок ответа, тело по `Content-Length`, кусками (`chunked`) или до закрытия.
package enum PowerHTTPParser {
    package static let limit = 2_000_000

    package static func request(_ path: String, endpoint: PowerEndpoint, token: String, headers: [String: String] = [:], keepOpen: Bool) -> Data {
        var lines = ["GET \(path) HTTP/1.1", "Host: \(endpoint.title)", "Authorization: Bearer \(token)",
                     "Connection: \(keepOpen ? "keep-alive" : "close")"]
        lines += headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    /// Заголовок ответа и то, что пришло после него; nil — заголовок ещё не весь.
    package static func head(_ data: Data) throws -> (status: Int, headers: [String: String], rest: Data)? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            if data.count > 65_536 { throw PowerHTTPError.badResponse }
            return nil
        }
        let lines = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2, first[0].hasPrefix("HTTP/1."), let status = Int(first[1]) else { throw PowerHTTPError.badResponse }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return (status, headers, Data(data[end.upperBound...]))
    }

    /// Тело ответа, если оно уже всё здесь; `closed` — соединение закрыто.
    package static func response(_ data: Data, closed: Bool) throws -> PowerResponse? {
        guard let head = try head(data) else {
            if closed { throw PowerHTTPError.closed }
            return nil
        }
        let done = { (body: Data) in PowerResponse(status: head.status, headers: head.headers, body: body) }
        if head.status == 304 || head.status == 204 { return done(Data()) }
        if head.headers["transfer-encoding"]?.lowercased() == "chunked" {
            var chunks = PowerChunks()
            let body = try chunks.feed(head.rest)
            if chunks.finished { return done(body) }
        } else if let length = head.headers["content-length"].flatMap(Int.init) {
            if head.rest.count >= length { return done(Data(head.rest.prefix(length))) }
        } else if closed {
            return done(head.rest)
        }
        if closed { throw PowerHTTPError.closed }
        return nil
    }
}

/// Разбор `chunked` по мере поступления.
package struct PowerChunks: Sendable {
    private var buffer = Data()
    private var left = 0
    private var skipEnd = 0
    package private(set) var finished = false

    package init() {}

    package mutating func feed(_ data: Data) throws -> Data {
        buffer.append(data)
        var out = Data()
        while !finished {
            if skipEnd > 0 {
                let n = min(skipEnd, buffer.count)
                buffer.removeFirst(n)
                skipEnd -= n
                if skipEnd > 0 { break }
            } else if left > 0 {
                if buffer.isEmpty { break }
                let n = min(left, buffer.count)
                out.append(buffer.prefix(n))
                buffer.removeFirst(n)
                left -= n
                if left == 0 { skipEnd = 2 }
            } else {
                guard let end = buffer.range(of: Data("\r\n".utf8)) else {
                    if buffer.count > 100 { throw PowerHTTPError.badResponse }
                    break
                }
                let line = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
                guard let size = Int(line.split(separator: ";").first.map(String.init) ?? "", radix: 16), size >= 0, size <= PowerHTTPParser.limit
                else { throw PowerHTTPError.badResponse }
                buffer.removeSubrange(buffer.startIndex..<end.upperBound)
                if size == 0 { finished = true } else { left = size }
            }
        }
        return out
    }
}

/// События `text/event-stream`. Комментарии (`: ping`) — только признак жизни.
package struct PowerSSE: Sendable {
    package struct Event: Equatable, Sendable {
        package var id: String?
        package var type: String
        package var data: String
        package init(id: String?, type: String, data: String) { self.id = id; self.type = type; self.data = data }
    }
    private var buffer = Data()
    private var id: String?
    private var type = "message"
    private var data: [String] = []

    package init() {}

    package mutating func feed(_ chunk: Data) throws -> [Event] {
        buffer.append(chunk)
        if buffer.count > PowerHTTPParser.limit { throw PowerHTTPError.badResponse }
        var events: [Event] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...newline)
            if line.hasSuffix("\r") { line.removeLast() }
            if line.isEmpty {
                if !data.isEmpty { events.append(Event(id: id, type: type, data: data.joined(separator: "\n"))) }
                id = nil; type = "message"; data = []
                continue
            }
            if line.hasPrefix(":") { continue }
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            var value = parts.count > 1 ? String(parts[1]) : ""
            if value.hasPrefix(" ") { value.removeFirst() }
            switch parts[0] {
            case "id": id = value
            case "event": type = value
            case "data": data.append(value)
            default: break
            }
        }
        return events
    }
}

/// Транспорт: в приложении — сеть, в тестах — заглушка.
package protocol PowerTransport: Sendable {
    func get(_ path: String, endpoint: PowerEndpoint, token: String, headers: [String: String]) async throws -> PowerResponse
    /// Поток событий; кончается, когда соединение закрылось или молчит дольше трёх пингов.
    func events(endpoint: PowerEndpoint, token: String, lastID: String?) -> AsyncThrowingStream<PowerSSE.Event, Error>
}

/// HTTP поверх `NWConnection`: `URLSession` по `http://` на адрес Tailscale упирается в App Transport Security,
/// а ослаблять её для всего приложения незачем.
package struct PowerNetworkTransport: PowerTransport {
    package var timeout: TimeInterval
    /// Бот шлёт пинг раз в 25 с.
    package var silence: TimeInterval

    package init(timeout: TimeInterval = 8, silence: TimeInterval = 70) { self.timeout = timeout; self.silence = silence }

    private static func connection(_ endpoint: PowerEndpoint) -> NWConnection {
        NWConnection(host: NWEndpoint.Host(endpoint.host), port: NWEndpoint.Port(rawValue: endpoint.port) ?? 8787, using: .tcp)
    }

    package func get(_ path: String, endpoint: PowerEndpoint, token: String, headers: [String: String]) async throws -> PowerResponse {
        let connection = Self.connection(endpoint)
        defer { connection.cancel() }
        let deadline = DispatchWorkItem { connection.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            connection.start(queue: .global(qos: .utility))
            try await send(connection, PowerHTTPParser.request(path, endpoint: endpoint, token: token, headers: headers, keepOpen: false))
            var data = Data()
            while true {
                let (chunk, closed) = try await receive(connection)
                data.append(chunk)
                if data.count > PowerHTTPParser.limit { throw PowerHTTPError.badResponse }
                if let response = try PowerHTTPParser.response(data, closed: closed) { return response }
            }
        } onCancel: { connection.cancel() }
    }

    package func events(endpoint: PowerEndpoint, token: String, lastID: String?) -> AsyncThrowingStream<PowerSSE.Event, Error> {
        AsyncThrowingStream { continuation in
            let connection = Self.connection(endpoint)
            let watchdog = PowerWatchdog(interval: silence) { connection.cancel() }
            let task = Task {
                do {
                    connection.start(queue: .global(qos: .utility))
                    watchdog.kick()
                    var headers = ["Accept": "text/event-stream"]
                    if let lastID { headers["Last-Event-ID"] = lastID }
                    try await send(connection, PowerHTTPParser.request("/v1/events", endpoint: endpoint, token: token, headers: headers, keepOpen: true))
                    var head = Data(), chunks: PowerChunks?, parser = PowerSSE(), opened = false
                    while !Task.isCancelled {
                        let (chunk, closed) = try await receive(connection)
                        watchdog.kick()
                        var body = chunk
                        if !opened {
                            head.append(chunk)
                            guard let parsed = try PowerHTTPParser.head(head) else {
                                if closed { throw PowerHTTPError.closed }
                                continue
                            }
                            if parsed.status == 401 { throw PowerHTTPError.unauthorized }
                            guard parsed.status == 200 else { throw PowerHTTPError.badResponse }
                            if parsed.headers["transfer-encoding"]?.lowercased() == "chunked" { chunks = PowerChunks() }
                            opened = true
                            body = parsed.rest
                        }
                        if chunks != nil { body = try chunks!.feed(body) }
                        for event in try parser.feed(body) { continuation.yield(event) }
                        if closed || chunks?.finished == true { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
                watchdog.stop()
                connection.cancel()
            }
            continuation.onTermination = { _ in
                task.cancel()
                watchdog.stop()
                connection.cancel()
            }
        }
    }

    private func send(_ connection: NWConnection, _ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    private func receive(_ connection: NWConnection) async throws -> (Data, Bool) {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                if let data, !data.isEmpty { continuation.resume(returning: (data, complete)) }
                else if let error { continuation.resume(throwing: error) }
                else if complete { continuation.resume(returning: (Data(), true)) }
                else { continuation.resume(throwing: PowerHTTPError.closed) }
            }
        }
    }
}

/// Сторож тишины: не было `kick()` дольше `interval` — вызвать `fire`.
private final class PowerWatchdog: @unchecked Sendable {
    private let interval: TimeInterval
    private let fire: @Sendable () -> Void
    private let lock = NSLock()
    private var item: DispatchWorkItem?

    init(interval: TimeInterval, fire: @escaping @Sendable () -> Void) {
        self.interval = interval
        self.fire = fire
    }

    func kick() {
        let next = DispatchWorkItem(block: fire)
        lock.lock(); item?.cancel(); item = next; lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + interval, execute: next)
    }

    func stop() {
        lock.lock(); item?.cancel(); item = nil; lock.unlock()
    }
}
