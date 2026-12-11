import Foundation

/// Ссылки Mac → ПК (MOON-5, `docs/mu-link-protocol.md` §6.5): разбор и проверка — чистые функции.
/// Только http и https: никаких `file:`, `javascript:`, `data:` и схем запуска программ. ПК проверяет ещё раз сам.
package enum PCLinkRules {
    package static let maxLength = 8192

    package enum Problem: Error, Equatable, Sendable {
        case empty
        case notALink
        /// Схема не http/https — с названием схемы для сообщения.
        case scheme(String)
        case credentials
        case tooLong

        package var text: String {
            switch self {
            case .empty: return L("Нет ссылки — выделите её или вставьте в поле")
            case .notALink: return L("Это не ссылка")
            case .scheme(let s): return L("На ПК открываются только ссылки http и https, а не %@:", s)
            case .credentials: return L("Ссылки с логином и паролем на ПК не открываются")
            case .tooLong: return L("Ссылка длиннее 8192 символов")
            }
        }
    }

    /// Выделенный текст или поле → ссылка для ПК. Голое «github.com/x» становится https://github.com/x.
    package static func parse(_ raw: String) -> Result<String, Problem> {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Ссылку часто выделяют вместе с кавычками или угловыми скобками.
        for (open, close) in [("<", ">"), ("\"", "\""), ("«", "»"), ("(", ")"), ("'", "'")] where s.hasPrefix(open) && s.hasSuffix(close) && s.count > 2 {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        guard !s.isEmpty else { return .failure(.empty) }
        guard s.count <= maxLength else { return .failure(.tooLong) }
        guard !s.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) else {
            return .failure(.notALink)
        }
        if let colon = s.firstIndex(of: ":"), let scheme = Optional(String(s[..<colon]).lowercased()),
           scheme.range(of: "^[a-z][a-z0-9+.-]*$", options: .regularExpression) != nil, !looksLikeHostPort(s) {
            guard scheme == "http" || scheme == "https" else { return .failure(.scheme(scheme)) }
        } else if looksLikeBareHost(s) {
            s = "https://" + s
        } else {
            return .failure(.notALink)
        }
        guard let components = URLComponents(string: s), let url = components.url,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return .failure(.notALink) }
        guard let host = components.host, !host.isEmpty else { return .failure(.notALink) }
        guard components.user == nil, components.password == nil else { return .failure(.credentials) }
        let out = url.absoluteString
        return out.count <= maxLength ? .success(out) : .failure(.tooLong)
    }

    /// «example.com:8080/x» — хост с портом, а не схема «example.com».
    private static func looksLikeHostPort(_ s: String) -> Bool {
        s.range(of: "^[A-Za-z0-9.-]+\\.[A-Za-z]{2,}:[0-9]+(/|$)", options: .regularExpression) != nil
    }

    /// «github.com/x», «www.example.org» — домен с точкой и буквенной зоной; «localhost» и IP — нет.
    private static func looksLikeBareHost(_ s: String) -> Bool {
        let host = s.split(separator: "/", maxSplits: 1).first.map(String.init) ?? s
        return host.range(of: "^[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)*\\.[A-Za-z]{2,}(:[0-9]+)?$", options: .regularExpression) != nil
    }
}

/// «Открыть, когда вернётся»: ссылки ждут ПК на Mac — до 10, не дольше 12 ч (через сутки открытая ссылка удивит).
package struct PCLinkQueue: Equatable, Sendable {
    package static let limit = 10
    package static let maxAge: TimeInterval = 12 * 3600
    package private(set) var items: [(url: String, at: Date)] = []

    package init() {}

    package mutating func add(_ url: String, at now: Date) {
        items.removeAll { $0.url == url }
        items.append((url, now))
        if items.count > Self.limit { items.removeFirst(items.count - Self.limit) }
    }

    /// Забрать всё, что не устарело, по порядку.
    package mutating func drain(now: Date) -> [String] {
        defer { items = [] }
        return items.filter { now.timeIntervalSince($0.at) <= Self.maxAge }.map(\.url)
    }

    package var count: Int { items.count }

    package static func == (a: PCLinkQueue, b: PCLinkQueue) -> Bool {
        a.items.map(\.url) == b.items.map(\.url) && a.items.map(\.at) == b.items.map(\.at)
    }
}
