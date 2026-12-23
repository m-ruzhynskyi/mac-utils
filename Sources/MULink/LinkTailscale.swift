import Darwin
import Foundation

/// Сопряжение — только с узлом Tailscale (аудит MU Link F1, выпуск А). HMAC кода — 6 цифр: узел, к которому Mac подключился
/// по ошибке (LAN-адрес из Moonlight, подмена DNS, чужая сеть при выключенном Tailscale), подбирает код у себя за секунды.
/// Поэтому Mac начинает сопряжение, только если Tailscale на Mac включён, а адрес — Tailscale: `100.64.0.0/10`,
/// `fd7a:115c:a1e0::/48` или имя, которое разрешается только в такие адреса (MagicDNS). Подключается Mac к проверенному
/// адресу, а не к имени заново (имя между проверкой и подключением могло бы разрешиться иначе).
/// Уже связанные пары не трогаются: протокол тот же, ключ ПК закреплён.
package enum LinkTailscale {
    /// Откуда брать сеть: системные вызовы (getifaddrs/getaddrinfo/getnameinfo) или подделка в тестах.
    package struct Env: Sendable {
        /// Адреса интерфейсов Mac: имя интерфейса и адрес.
        package var interfaces: @Sendable () -> [(name: String, address: String)]
        /// Адреса имени (IPv4 и IPv6), пусто — не разрешилось.
        package var resolve: @Sendable (String) -> [String]
        /// Имя узла по адресу (обратный запрос; MagicDNS отвечает за адреса tailnet), nil — нет.
        package var reverse: @Sendable (String) -> String?

        package init(interfaces: @escaping @Sendable () -> [(name: String, address: String)],
                     resolve: @escaping @Sendable (String) -> [String], reverse: @escaping @Sendable (String) -> String?) {
            self.interfaces = interfaces; self.resolve = resolve; self.reverse = reverse
        }

        package static let system = Env(interfaces: systemInterfaces, resolve: systemResolve, reverse: systemReverse)
    }

    /// Можно ли начинать сопряжение с этим адресом.
    package enum Check: Equatable, Sendable {
        /// Да: подключаться к `address`; `node` — имя узла Tailscale из обратного запроса, чтобы человек увидел его до ввода
        /// кода. Введённое имя сюда не попадает: при подмене DNS оно ведёт на чужой узел.
        case ok(address: String, node: String?)
        /// Tailscale на Mac выключен (нет интерфейса utun с адресом Tailscale).
        case tailscaleOff
        /// Адрес не Tailscale (LAN, интернет, имя разрешилось не только в адреса Tailscale).
        case notTailscale
        /// Имя не разрешилось.
        case unresolved

        package var isOK: Bool { if case .ok = self { return true } else { return false } }

        /// Что сказать человеку; nil — можно.
        package var refusal: String? {
            switch self {
            case .ok: return nil
            case .tailscaleOff: return L("Включите Tailscale на этом Mac: связать с ПК можно только через Tailscale")
            case .notTailscale: return L("Это не адрес Tailscale. Нужен адрес 100.x.y.z или имя ПК в Tailscale")
            case .unresolved: return L("Имя не найдено. Проверьте, что Tailscale включён, или введите адрес 100.x.y.z")
            }
        }
    }

    /// Адрес Tailscale: IPv4 `100.64.0.0/10` или IPv6 `fd7a:115c:a1e0::/48`.
    package static func isTailscaleIP(_ raw: String) -> Bool {
        let s = strip(raw)
        var v4 = in_addr()
        if inet_pton(AF_INET, s, &v4) == 1 {
            let a = UInt32(bigEndian: v4.s_addr)
            return a & 0xFFC0_0000 == 0x6440_0000
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, s, &v6) == 1 {
            let b = withUnsafeBytes(of: v6) { Array($0) }
            return b.count == 16 && b[0] == 0xfd && b[1] == 0x7a && b[2] == 0x11 && b[3] == 0x5c && b[4] == 0xa1 && b[5] == 0xe0
        }
        return false
    }

    /// Строка — IP-адрес (а не имя).
    package static func isIP(_ raw: String) -> Bool {
        let s = strip(raw)
        var v4 = in_addr(), v6 = in6_addr()
        return inet_pton(AF_INET, s, &v4) == 1 || inet_pton(AF_INET6, s, &v6) == 1
    }

    /// Tailscale на Mac включён: у интерфейса utun есть адрес Tailscale. Адрес 100.64/10 на другом интерфейсе — это CGNAT
    /// оператора (модем, точка доступа), а не Tailscale.
    package static func isOn(_ env: Env) -> Bool {
        env.interfaces().contains { $0.name.hasPrefix("utun") && isTailscaleIP($0.address) }
    }

    /// Проверка адреса перед сопряжением.
    package static func check(host raw: String, env: Env) -> Check {
        let host = strip(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !host.isEmpty else { return .notTailscale }
        if isIP(host) {
            guard isTailscaleIP(host) else { return .notTailscale }
            guard isOn(env) else { return .tailscaleOff }
            return .ok(address: host, node: env.reverse(host).flatMap(nodeName))
        }
        guard isOn(env) else { return .tailscaleOff }
        let addresses = env.resolve(host)
        guard !addresses.isEmpty else { return .unresolved }
        guard addresses.allSatisfy(isTailscaleIP) else { return .notTailscale }
        // IPv4 первым: так же подключается и Moonlight; адрес — проверенный, а не имя заново.
        let address = addresses.first { !$0.contains(":") } ?? addresses[0]
        return .ok(address: address, node: env.reverse(address).flatMap(nodeName))
    }

    /// Имя узла для показа: без точки в конце; только похожее на имя хоста (буквы, цифры, «-», «.»), не длиннее 253.
    package static func nodeName(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix(".") { s.removeLast() }
        guard !s.isEmpty, s.count <= 253, !isIP(s),
              s.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "." || $0 == "_") }) else { return nil }
        return s.lowercased()
    }

    private static func strip(_ s: String) -> String {
        var h = s
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        if let zone = h.firstIndex(of: "%") { h = String(h[..<zone]) }
        return h
    }

    // MARK: - Система

    private static let systemInterfaces: @Sendable () -> [(name: String, address: String)] = {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var out: [(String, String)] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, let text = numeric(sa) else { continue }
            out.append((String(cString: p.pointee.ifa_name), text))
        }
        return out
    }

    private static let systemResolve: @Sendable (String) -> [String] = { host in
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return [] }
        defer { freeaddrinfo(res) }
        var out: [String] = []
        for p in sequence(first: first, next: { $0.pointee.ai_next }) {
            if let sa = p.pointee.ai_addr, let text = numeric(sa), !out.contains(text) { out.append(text) }
        }
        return out
    }

    private static let systemReverse: @Sendable (String) -> String? = { address in
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(address, nil, &hints, &res) == 0, let first = res, let sa = first.pointee.ai_addr else { return nil }
        defer { freeaddrinfo(res) }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(sa, first.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NAMEREQD) == 0 else { return nil }
        return String(cString: name)
    }

    private static func numeric(_ sa: UnsafePointer<sockaddr>) -> String? {
        let family = Int32(sa.pointee.sa_family)
        guard family == AF_INET || family == AF_INET6 else { return nil }
        let len = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(sa, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return strip(String(cString: host))
    }
}
