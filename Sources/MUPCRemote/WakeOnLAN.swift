import Darwin
import Foundation

/// «Разбудить ПК» (MU Link §6.7): magic packet — 6 × FF и 16 × MAC-адрес — широковещательно в UDP-порт 9.
/// Только из той же сети: широковещание за маршрутизатор и через Tailscale не проходит, поэтому Mac сначала ищет
/// у себя адаптер в сети ПК (адрес и префикс ПК пришли в `status.wol`).
package enum WakeOnLAN {
    package static let port: UInt16 = 9

    /// 102 байта: шесть 0xFF и шестнадцать раз MAC-адрес.
    package static func packet(mac: [UInt8]) -> Data? {
        guard mac.count == 6 else { return nil }
        return Data([UInt8](repeating: 0xFF, count: 6) + Array([[UInt8]](repeating: mac, count: 16).joined()))
    }

    /// Адрес IPv4 числом (сетевой порядок байт как у записи «a.b.c.d» слева направо).
    package static func ipv4(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard part.count <= 3, let byte = UInt8(part) else { return nil }
            value = value << 8 | UInt32(byte)
        }
        return value
    }

    package static func text(_ v: UInt32) -> String { "\(v >> 24).\(v >> 16 & 0xFF).\(v >> 8 & 0xFF).\(v & 0xFF)" }

    package static func mask(_ prefix: Int) -> UInt32 { prefix <= 0 ? 0 : prefix >= 32 ? .max : ~UInt32(0) << UInt32(32 - prefix) }

    /// Адаптер Mac: адрес и префикс.
    package struct Interface: Equatable, Sendable {
        package var address: String
        package var prefix: Int
        package init(address: String, prefix: Int) { self.address = address; self.prefix = prefix }
    }

    /// Куда слать пакет: широковещательный адрес сети ПК, если у Mac есть адаптер в этой же сети. nil — не та сеть.
    /// Сеть считается общей, только если совпали и сеть по префиксу ПК, и по префиксу Mac.
    package static func broadcast(pcIP: String, pcPrefix: Int, mac interfaces: [Interface]) -> String? {
        guard let pc = ipv4(pcIP), (8...30).contains(pcPrefix) else { return nil }
        for i in interfaces {
            guard let own = ipv4(i.address), (8...30).contains(i.prefix), own != pc else { continue }
            let pm = mask(pcPrefix), om = mask(i.prefix)
            if own & pm == pc & pm, own & om == pc & om { return text(pc & pm | ~pm) }
        }
        return nil
    }

    /// Адаптеры IPv4 этого Mac (кроме петли и Tailscale 100.64.0.0/10). Только чтение `getifaddrs`.
    package static func interfaces() -> [Interface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var out: [Interface] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            guard let addr = i.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET), let netmask = i.ifa_netmask,
                  i.ifa_flags & UInt32(IFF_LOOPBACK) == 0, i.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let a = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let m = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if a >> 22 == (100 << 2 | 1) { continue } // 100.64.0.0/10 — Tailscale
            out.append(Interface(address: text(a), prefix: m.nonzeroBitCount))
        }
        return out
    }
}

/// Отправка пакета; в тестах — подмена.
package protocol WakeSending: Sendable {
    /// true — ушёл хотя бы один пакет.
    func send(_ packet: Data, to address: String, port: UInt16) -> Bool
}

/// UDP с SO_BROADCAST. Вызывается только по нажатию «Разбудить».
package struct UDPBroadcastSender: WakeSending {
    package init() {}
    package func send(_ packet: Data, to address: String, port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var on: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return false }
        var sa = sockaddr_in()
        sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sa.sin_family = sa_family_t(AF_INET)
        sa.sin_port = port.bigEndian
        guard inet_pton(AF_INET, address, &sa.sin_addr) == 1 else { return false }
        let sent = packet.withUnsafeBytes { buf in
            withUnsafePointer(to: &sa) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sent == packet.count
    }
}
