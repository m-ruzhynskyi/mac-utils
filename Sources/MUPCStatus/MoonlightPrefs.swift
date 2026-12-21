import Foundation

/// Настройки Moonlight-qt (`com.moonlight-stream.Moonlight`), только чтение и только разрешённые ключи:
/// `hosts.N.manualaddress`, `remoteaddress`, `localaddress`, `customname`, `width`, `height`, `fps`, `bitrate`.
/// Сертификаты и ключи пары (`certificate`, `key`, `srvcert`) не читаются никогда.
package enum MoonlightPrefs {
    package static let domain = "com.moonlight-stream.Moonlight"
    /// Ключи, которые разрешено читать (тесты сверяют, что чтение не выходит за них).
    package static let hostKeys = ["manualaddress", "remoteaddress", "localaddress", "customname"]
    package static let streamKeys = ["width", "height", "fps", "bitrate"]

    /// Чтение одного ключа. По умолчанию — CFPreferences домена Moonlight; в тестах — словарь.
    package typealias Reader = (String) -> Any?
    package static let system: Reader = { key in CFPreferencesCopyAppValue(key as CFString, domain as CFString) }

    package struct Host: Equatable, Sendable {
        package var address: String
        package var name: String?
    }

    /// Хосты по порядку (до 16). Адрес — `manualaddress`, иначе `remoteaddress`/`localaddress`; порт отрезается.
    package static func hosts(read: Reader = system) -> [Host] {
        let count = min((read("hosts.size") as? NSNumber)?.intValue ?? 0, 16)
        guard count > 0 else { return [] }
        return (1...count).compactMap { i in
            var addresses: [String] = []
            for key in ["manualaddress", "remoteaddress", "localaddress"] {
                if let raw = read("hosts.\(i).\(key)") as? String { let a = stripPort(raw); if !a.isEmpty { addresses.append(a) } }
            }
            guard let address = addresses.first(where: isTailscale) ?? addresses.first else { return nil }
            let name = (read("hosts.\(i).customname") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Host(address: address, name: name?.isEmpty == false ? name : nil)
        }
    }

    /// Все адреса каждого хоста Moonlight (`manualaddress`, `remoteaddress`, `localaddress`), без портов.
    package static func addresses(read: Reader = system) -> [[String]] {
        let count = min((read("hosts.size") as? NSNumber)?.intValue ?? 0, 16)
        guard count > 0 else { return [] }
        return (1...count).map { i in
            ["manualaddress", "remoteaddress", "localaddress"].compactMap { key in
                (read("hosts.\(i).\(key)") as? String).map(stripPort).flatMap { $0.isEmpty ? nil : $0 }
            }
        }
    }

    /// Адрес и другие адреса того же ПК в Moonlight (имя Tailscale и IP одного хоста — один ПК). Moonlight его не
    /// знает — только сам адрес. Так строка ПК с IP из MU Link узнаёт ПК, который в Moonlight записан по имени.
    package static func aliases(of host: String, read: Reader = system) -> [String] {
        let entry = addresses(read: read).first { PCTarget.matches(host, any: $0) } ?? []
        return [host] + entry.filter { !PCTarget.sameHost($0, host) }
    }

    /// Moonlight знает ПК с этим адресом (любым из его адресов). Связан ли он, отсюда не видно: ключи пары не читаем.
    package static func knows(_ host: String, read: Reader = system) -> Bool {
        addresses(read: read).contains { PCTarget.matches(host, any: $0) }
    }

    /// Адрес по умолчанию: первый адрес Tailscale (100.64.0.0/10) среди хостов, иначе первый хост.
    package static func defaultHost(read: Reader = system) -> Host? {
        let all = hosts(read: read)
        return all.first { isTailscale($0.address) } ?? all.first
    }

    /// Параметры стрима из Moonlight (пресет «Работа»); нет ключа — nil.
    package static func stream(read: Reader = system) -> (width: Int, height: Int, fps: Int, bitrate: Int)? {
        let values = streamKeys.map { (read($0) as? NSNumber)?.intValue ?? Int(read($0) as? String ?? "") }
        guard let w = values[0], let h = values[1], let fps = values[2], let kbps = values[3], w > 0, h > 0, fps > 0, kbps > 0 else { return nil }
        return (w, h, fps, kbps)
    }

    /// `100.110.229.14:47989` → `100.110.229.14`; `[fd7a::1]:47989` → `fd7a::1`.
    package static func stripPort(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("["), let end = s.firstIndex(of: "]") { return String(s[s.index(after: s.startIndex)..<end]) }
        if s.filter({ $0 == ":" }).count == 1, let colon = s.firstIndex(of: ":") { return String(s[..<colon]) }
        return s
    }

    /// 100.64.0.0/10 или fd7a:115c:a1e0::/48.
    package static func isTailscale(_ address: String) -> Bool {
        if address.lowercased().hasPrefix("fd7a:115c:a1e0:") { return true }
        let parts = address.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }
}
