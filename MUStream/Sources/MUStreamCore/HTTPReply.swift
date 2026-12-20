import Foundation

/// Сира відповідь HTTP/1.x → код і тіло.
public struct HTTPReply: Equatable, Sendable {
    public let status: Int
    public let body: Data

    public enum Failure: Error, Equatable { case malformed, truncated }

    public init(raw: Data) throws {
        let raw = Data(raw)
        guard let split = raw.range(of: Data("\r\n\r\n".utf8)) else { throw Failure.malformed }
        let lines = String(decoding: raw[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ", maxSplits: 2)
        guard start.count >= 2, start[0].hasPrefix("HTTP/1."), let code = Int(start[1]) else { throw Failure.malformed }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        status = code
        let rest = Data(raw[split.upperBound...])
        if headers["transfer-encoding"]?.lowercased() == "chunked" {
            body = try Self.dechunk(rest)
        } else if let text = headers["content-length"] {
            guard let length = Int(text), length >= 0 else { throw Failure.malformed }
            guard rest.count >= length else { throw Failure.truncated }
            body = Data(rest.prefix(length))
        } else {
            body = rest
        }
    }

    private static func dechunk(_ data: Data) throws -> Data {
        var out = Data(), rest = data[...]
        while true {
            guard let eol = rest.range(of: Data("\r\n".utf8)) else { throw Failure.truncated }
            let size = String(decoding: rest[..<eol.lowerBound], as: UTF8.self).split(separator: ";").first.flatMap { Int($0, radix: 16) }
            guard let size, size >= 0 else { throw Failure.malformed }
            if size == 0 { return out }
            rest = rest[eol.upperBound...]
            guard rest.count >= size, rest.count - size >= 2 else { throw Failure.truncated }
            out += rest.prefix(size)
            rest = rest.dropFirst(size + 2)
        }
    }
}
